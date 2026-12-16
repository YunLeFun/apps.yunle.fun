"""Local, read-only CLS triage. Neither the credentials nor dSYMs enter the report."""
import argparse
import datetime as dt
from functools import lru_cache
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile
import urllib.request

HOME = Path.home() / "Library/Application Support/YunleDiagnostics"
SYMBOLS = HOME / "Symbols"
ARCHIVES = Path.home() / "Library/Developer/Xcode/Archives"
APPS = {"www": "YunleFun", "todo": "YunTodo", "life": "Life", "cook": "Cook"}
KINDS = {"www": ("crash", "hang", "launch", "runtime"), "todo": ("crash", "hang", "sync"), "life": ("crash", "hang"), "cook": ("crash", "hang")}
TZ = dt.timezone(dt.timedelta(hours=8))
LINE = re.compile(
    r"ylfios([a-z]+) product=(www|todo|life|cook) kind=([a-z]+) version=([0-9]{1,4}(?:\.[0-9]{1,4}){0,2}) build=([0-9]{1,9})"
    r"(?: fp=([0-9a-f]{16})(?: image=([0-9A-F-]{36}) offsets=([0-9]{1,9}(?:,[0-9]{1,9}){0,2}))?)?"
)


def output(*args):
    return sp.check_output(args, text=True, timeout=60).strip()


@lru_cache(maxsize=1024)
def image_id(path):
    result = output("xcrun", "dwarfdump", "--uuid", path)
    match = re.search(r"UUID: ([\da-fA-F-]{36}) \(arm64\)", result)
    return match[1].upper() if match else None


def import_ci(file):
    # Only import an artifact downloaded from a trusted release workflow.
    match = re.fullmatch(r"(YunTodo|YunleFun|Life|Cook)-([A-F0-9-]{36})\.dwarf\.gz\.cms", file.name)
    if not match:
        raise ValueError("Unexpected symbol artifact name")
    name, image = match.groups()
    target = SYMBOLS / image / (name + ".app.dSYM") / "Contents/Resources/DWARF" / name
    ssl = Path(output("brew", "--prefix", "openssl@3")) / "bin/openssl"
    SYMBOLS.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=SYMBOLS) as tmp:
        compressed = Path(tmp) / "symbols.gz"
        sp.run([ssl, "cms", "-decrypt", "-binary", "-inform", "DER", "-inkey", HOME / "symbols-key.pem",
                "-in", file, "-out", compressed], check=True)
        dwarf = Path(tmp) / name
        with gzip.open(compressed, "rb") as src, dwarf.open("xb") as dest:
            while chunk := src.read(1048576):
                if dest.tell() + len(chunk) > 512 * 1024 * 1024:
                    raise ValueError("dSYM exceeds import budget")
                dest.write(chunk)
        if image_id(dwarf) != image:
            raise ValueError("dSYM UUID mismatch")
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.exists():
            os.link(dwarf, target)
        if image_id(target) != image:
            raise ValueError("Existing file UUID mismatch")
        print("Verified", name, image)


@lru_cache(maxsize=1024)
def binary_header(path):
    return output("xcrun", "otool", "-l", path)


def symbols(product, image, offsets):
    if not image:
        return []
    name = APPS[product]
    inside = Path(name + ".app.dSYM") / "Contents/Resources/DWARF" / name
    candidates = [SYMBOLS / image / inside]
    candidates.extend(ARCHIVES.glob("**/*.xcarchive/dSYMs/" + str(inside)))
    for path in candidates:
        if not path.is_file() or image_id(path) != image:
            continue
        header = binary_header(path)
        segment = re.search(r"segname __TEXT\s+vmaddr (0x\w+)\s+vmsize (0x\w+)", header)
        if not segment:
            continue
        base, size = (int(n, 16) for n in segment.groups())
        if not all(0 < n < size for n in offsets):
            return []
        lines = output("xcrun", "atos", "-arch", "arm64", "-o", path, "-l", hex(base),
                       *(hex(base + n) for n in offsets)).splitlines()
        return [line for line in lines if not line.startswith("0x")]
    return []


def query(start, end):
    config = json.loads((HOME / "cls.json").read_text())
    topic, service = config["topicId"], config["service"]
    if not re.fullmatch(r"[a-fA-F0-9-]{36}", topic) or not re.fullmatch(r"[a-zA-Z0-9./_-]{1,128}", service):
        raise ValueError("Invalid CLS binding")
    filters = " OR ".join(f"content:ylfios{p}{k}" for p in KINDS for k in KINDS[p])
    day = "((__TIMESTAMP__ + 28800000) / 86400000)"
    sql = (f'service:"{service}" AND ({filters}) | '
           f'select {day} as daykey,content,count(*) as n group by {day},content limit 10000')
    raw = json.loads(output("tccli", "cls", "SearchLog", "--region", "ap-guangzhou", "--TopicId", topic,
                            "--From", str(start), "--To", str(end), "--Query", sql, "--SyntaxRule", "1"))
    rows = raw["AnalysisResults"]
    if raw.get("ListOver") is False or len(rows) >= 10000:
        if end - start < 60000:
            raise RuntimeError("Incomplete CLS result")
        mid = (start + end) // 2
        return query(start, mid) + query(mid + 1, end)
    return [{v["Key"]: v["Value"] for v in row["Data"]} for row in rows]


def parse(row):
    match = LINE.fullmatch(row["content"])
    if not match:
        return
    marker, product, kind, version, build, fp, image, raw = match.groups()
    if marker != product + kind or kind not in KINDS[product]:
        return
    offsets = [int(v) for v in raw.split(",")] if raw else []
    trace = f" image={image} offsets={raw}" if image else ""
    if image and (kind not in ("crash", "hang") or not all(0 < n < 0x10000000 for n in offsets)):
        return
    digest = hashlib.sha256((product + "/" + kind + trace).encode()).hexdigest()[:16]
    if fp and digest != fp:
        return
    date = dt.date(1970, 1, 1) + dt.timedelta(days=int(row["daykey"]))
    return dict(product=product, kind=kind, version=version, build=build, fingerprint=digest, image=image,
                offsets=offsets, day=str(date), count=int(row["n"]), synthetic=build == "0" and version == "0.0.0")


def analyze(rows, resolve=symbols):
    groups = {}
    for row in rows:
        item = parse(row)
        if item is None:
            continue
        day, count = item.pop("day"), item.pop("count")
        key = tuple(item[k] for k in ("product", "version", "build", "fingerprint"))
        group = groups.setdefault(key, dict(item, days={}))
        group["days"][day] = group["days"].get(day, 0) + count
    seen, previous = {}, {}
    result = []
    def release(g):
        return (g["product"], tuple(map(int, g["version"].split("."))), int(g["build"]))
    for item in sorted(groups.values(), key=release):
        product, kind = item["product"], item["kind"]
        frames = resolve(product, item["image"], item["offsets"])
        item["frames"] = frames
        item["total"] = sum(item["days"].values())
        # Raw offsets change across builds. Compare only symbol names for crash and hang.
        signature = (kind, frames[0].split(" (in ")[0]) if frames else (kind, None)
        if item["synthetic"]:
            state = "验证样本"
        elif not frames and kind in ("crash", "hang"):
            state = "待符号化" if item["image"] else "无应用帧"
        else:
            first = seen.get((product, signature))
            if first and first != release(item):
                state = "再次出现"
            elif previous.get(product, release(item)) != release(item):
                state = "版本首次观察"
            else:
                state = "基线"
            seen.setdefault((product, signature), release(item))
        if not item["synthetic"]:
            previous.setdefault(product, release(item))
        item["state"] = state
        if state == "验证样本":
            action = "仅验证链路，不作为故障处理"
        elif state == "待符号化":
            action = "导入匹配 UUID 的发布符号后重新生成报告"
        elif state == "无应用帧":
            action = "核对系统崩溃报告与版本，避免按类别推断同一根因"
        elif state == "版本首次观察":
            action = "优先对比上一个已观察版本的相关代码与依赖变更"
        elif kind == "sync":
            action = "按时间核对同步服务错误量及部署记录"
        else:
            action = "检查同一类异常的版本分布与最近一次修复记录"
        item["action"] = action
        result.append(item)
    return result[::-1]


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--import-ci", type=Path)
    parser.add_argument("--fingerprint", help="Output a single grouped repair context locally")
    parser.add_argument("--open", action="store_true")
    parser.add_argument("--output", type=Path, default=HOME / "incidents.html")
    args = parser.parse_args()
    if args.import_ci:
        import_ci(args.import_ci)
        return
    now = dt.datetime.now(TZ)
    start = (now - dt.timedelta(days=13)).replace(hour=0, minute=0, second=0, microsecond=0)
    rows = query(int(start.timestamp()*1000), int(now.timestamp()*1000))
    groups = analyze(rows)
    if args.fingerprint:
        matches = [g for g in groups if g["fingerprint"] == args.fingerprint]
        if not matches:
            raise SystemExit("No matching fingerprint in this window")
        print(json.dumps(matches, ensure_ascii=False, indent=2))
        return
    with urllib.request.urlopen("https://api.yunle.fun/v1/diagnostics/incidents/policy", timeout=10) as response:
        rates = json.load(response)
    data = dict(groups=groups, rates={k:int(rates[k]) if k in rates else None for k in APPS}, updated=now.strftime("%Y-%m-%d %H:%M"),
                dates=[str((start + dt.timedelta(days=i)).date()) for i in range(14)])
    template = Path(__file__).with_name("incidents.html").read_text()
    report = template.replace("__REPORT_DATA__", json.dumps(data, ensure_ascii=False).replace("<", r"\u003c"))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        dest = Path(tmp) / "report.html"
        dest.write_text(report)
        dest.replace(args.output)
    print(args.output, len(groups), "groups,", sum(i["total"] for i in groups if i["synthetic"]), "synthetic events")
    if args.open:
        sp.run(["open", args.output.resolve()], check=True)


if __name__ == "__main__":
    main()
