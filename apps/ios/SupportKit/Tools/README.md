# iOS 异常监控与排障

在 apps.yunle.fun 仓库根目录运行以下命令。首次使用时将广州 CLS 的 topicId 与主 API 的 service 写入本机 `~/Library/Application Support/YunleDiagnostics/cls.json`，文件权限 0600，使用 JSON 对象且不保存密钥。需要运营机已有的只读 CLS 查询权限、tccli、Python 3、Xcode 和网络。报告在本机生成，浏览器离线打开，不加载第三方脚本。

```sh
python3 apps/ios/SupportKit/Tools/incidents.py --open
python3 apps/ios/SupportKit/Tools/incidents.py --fingerprint <指纹>
```

报告覆盖北京时间最近 14 个自然日。按产品和构建筛选，再展开指纹查看代码位置与排障建议。验证样本使用版本 0.0.0 和构建号 0，默认隐藏。每次重新执行命令才刷新本地 HTML，云端告警独立运行。快照位于 ~/Library/Application Support/YunleDiagnostics/incidents.html，每次覆盖，手动删除不影响线上告警。

1. 告警后核对接收时间、采样比例和发布版本。用户主动开启、限频、离线延迟、共享出口都可能影响计数。公开入口的摘要只作线索。
2. 崩溃与卡顿按产品、类别、构建 UUID、代码偏移归组。只有 arm64 UUID 匹配才调用 atos。在相同产品内用已解析首个符号名跨版本比较；普通业务错误仅比较类别。基线取窗口内最早出现的版本，首次观察只表示未在窗口内更早的版本看到，无法证明回归。
3. 缺失符号时先查对应 Release 归档。工具自动查找本机 Xcode Archives 和 Symbols 目录。没有应用帧时保留类别，结合系统报告核对。不要为定位而上传完整调用栈。
4. 明确发起修复时传入单个指纹获取本地 JSON，包含版本、趋势、符号与排查建议。仅有匿名摘要时不能关联用户。有工单时通过原有 Support repair-context 按工单授权查请求编号。脚本不会读取私密工单、调用模型、改动线上数据或自动提交修复。
5. 远程采样与紧急关停见 api 仓库 deploy/observability/ios-sampling.py。调整采样比例后注意趋势不可直接比较。

## 符号管理

本地 Xcode Archive 后动作验证主程序与 dSYM 的 UUID，保存到 ~/Library/Application Support/YunleDiagnostics/Symbols。只保存发布符号，不保存 IPA。保留到该构建不再受支持且相关事件已过期。已有 Xcode 归档可直接匹配。

云待办公开 CI 只上传 AES-256-GCM 加密的 DWARF，90 天内从可信发布运行下载并解压，使用以下命令导入。加密保护内容，不能替代发布来源验证。OpenSSL 3 的私钥文件 ~/Library/Application Support/YunleDiagnostics/symbols-key.pem 需由维护者单独加密备份，禁止提交或发送给其他服务。仓库只含公钥证书。导入后再刷新看板。

```sh
python3 apps/ios/SupportKit/Tools/incidents.py --import-ci /path/to/YunTodo-UUID.dwarf.gz.cms
python3 -B apps/ios/SupportKit/Tools/test_incidents.py
```

## 宿主接入注意事项

每个可信主机和登录会话使用独立的记录器。请求发出前捕获当前记录器和会话标识，退出登录或清除日志时替换记录器，避免迟到的响应写入新会话。

```swift
import Foundation
import YunleDiagnostics

let failures = FeedbackFailures(host: "api.example.org")

func observe(_ response: HTTPURLResponse, session: String) {
    failures.record(response, scope: session)
}

func review(session: String, version: String, build: String) -> FeedbackDiagnostics? {
    FeedbackDiagnostics(version: version, build: build,
        events: failures.events(scope: session), allowed: ["network.request.failed"])
}
```

记录器只在内存保留最近 4 个符合条件的响应。它不拦截请求，宿主在收到响应后调用 observe。仅保存 HTTPS 指定主机的 400–599 状态码、UUID 请求编号、时间与固定事件名。会话标识仅用于本地筛选。未收到 HTTP 响应的错误需要宿主自行映射为受支持的固定事件。

快照保留最近 15 分钟内最多 64 条白名单事件。相邻同名普通事件在 10 秒内合并。使用固定白名单，切勿从错误详情、URL 或用户输入生成事件名。快照创建不会触发网络请求、写盘或 AI 调用。用户确认后由反馈层负责发送已预览的快照。

## 可选 iOS 异常摘要

在主应用启动时调用 `IncidentMonitor.shared.start(.www)`、`start(.todo)`、`start(.life)` 或 `start(.cook)`。只在用户主动选择后调用 `setEnabled(true)`，并始终提供关闭入口。使用 YunleFeedback 的宿主可用 `AutomaticIncidents.shared` 和 `IncidentConsentSection()`。不要在分享扩展、组件或测试宿主中注册。新产品须同时登记客户端枚举、服务端事件白名单、告警规则和隐私声明。

默认关闭。授权按本设备上的应用生效，跨账号保留；撤回会取消进行中的任务，解除 MetricKit 订阅并重置同步失败计数。已收到的摘要随 CLS 保留策略过期。MetricKit 由系统决定交付时间，忽略开始时间早于本次授权的载荷，按原始版本与构建号归类，每个载荷只取每类首个诊断。无法据此计算精确崩溃率、定位具体用户或还原堆栈。

- 云乐坊记录游戏启动失败和运行时故障。云待办在 15 分钟内累计 3 次有效同步失败时报告，成功、切换会话或关闭会清空计数。
- 每类每小时最多一次，滚动 24 小时最多 8 次，第 7、8 次只供崩溃使用。按摘要入队扣额。最多 8 条，24 小时内有效，客户端运行时或下次启动清理过期项。网络失败、408 和 5xx 分别在 1、5、30 分钟后补传，最多 4 次尝试。其他响应（包括 429）结束该条。关闭时清空队列。
- 请求为无 Cookie 的独立 HTTPS POST，禁止跳转。JSON 含 product、kind、version、build 和每条事件随机生成的 id；崩溃、卡顿可带主程序构建 UUID 和最多三个代码偏移。不会附带诊断快照、工单、账号、设备 ID、完整堆栈、错误文本或截图。与用户手动上传的开关无关联。
- 发布前在真机用 Xcode 的模拟 MetricKit 载荷核验回调，分别验证未授权、已授权、撤回三个状态。使用测试环境接收器或本地拦截，禁止在生产批量制造故障。更新隐私政策和 App Store 隐私问卷。


本版沿用每个产品一个开关，升级授权键到 v2。不会复用旧版仅允许四个字段的授权。采样策略读自 /v1/diagnostics/incidents/policy，最多缓存五分钟，按事件随机号稳定采样，读取失败时不发送。服务端独立执行采样。
