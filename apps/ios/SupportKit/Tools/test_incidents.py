import hashlib
import unittest
from incidents import analyze, parse


def row(build, offset=256, product="todo"):
    trace = f" image=11111111-1111-1111-1111-111111111111 offsets={offset}"
    fp = hashlib.sha256((product + "/crash" + trace).encode()).hexdigest()[:16]
    return dict(content=f"ylfios{product}crash product={product} kind=crash version=1.0 build={build} fp={fp}{trace}",
                n="1", daykey="20803")


class TestReport(unittest.TestCase):
    def test_other_apple_products_remain_separate(self):
        for product in ("life", "cook"):
            self.assertEqual(parse(row(8, product=product))["product"], product)
            item = row(8, product=product)
            item["content"] = item["content"].replace("ylfios" + product, "ylfiostodo")
            self.assertIsNone(parse(item))

    def test_different_builds_use_symbols_not_raw_offsets(self):
        def resolve(_product, _image, offsets):
            symbol = "first" if offsets[0] < 300 else "other"
            return [f"{symbol} (in App) (File.swift:{offsets[0]})"]
        groups = analyze([row(1), row(2, 260), row(2, 260), row(3, 310), row(4, 310, "www")], resolve)
        self.assertEqual([g["state"] for g in groups], ["基线", "版本首次观察", "再次出现", "基线"])
        self.assertEqual(groups[2]["total"], 2)

    def test_unresolved_frames_and_synthetic_samples(self):
        groups = analyze([row(1), row(2)], lambda *_: [])
        self.assertEqual({g["state"] for g in groups}, {"待符号化"})
        item = row(0)
        item["content"] = item["content"].replace("version=1.0", "version=0.0.0")
        self.assertTrue(parse(item)["synthetic"])

    def test_reject_unexpected_fields_and_fingerprint_drift(self):
        item = row(1)
        item["content"] += " query=secret"
        self.assertIsNone(parse(item))
        item = row(1)
        item["content"] = item["content"].replace("offsets=256", "offsets=300")
        self.assertIsNone(parse(item))


if __name__ == "__main__":
    unittest.main()
