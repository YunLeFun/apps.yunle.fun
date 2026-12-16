# YunleFeedback

面向 iOS 16+、macOS 13+ 的本地 Swift 包，无第三方依赖。提供访客会话、私密工单、截图压缩、可预览的诊断开关和独立补传。数据发送到云乐坊 Support，包内没有模型调用、后台扫描或自动重试。

## 接入另一个 App

在 Xcode 添加本地包 `apps/ios/SupportKit`，链接 `YunleFeedback`。云乐坊宿主和分享扩展已通过 XcodeGen 引入同一份源文件，不要重复链接。此包尚未独立发布。

先核对 Support 的 `apps/web/shared/support-products.ts` 和产品成员权限。云生用 `life`，云食册用 `cook`，云乐坊账号与服务用 `www`。云待办使用已登记的 `todo`，上线前配置后台成员。客户端只验证标识格式，服务端决定是否接受。

### 1. 绑定表单

将以下内容放在宿主的 SwiftUI 表单中。事件由宿主提供，只允许固定事件名和毫秒时间，不要从业务文本拼接事件名。切换账号或产品、清除日志、改为功能建议时清空快照，放弃在途结果和待重试数据。

```swift
import SwiftUI
import YunleFeedback

struct ProblemOptions: View {
    let events: [FeedbackDiagnostics.Event]
    @Binding var snapshot: FeedbackDiagnostics?

    var body: some View {
        FeedbackDiagnosticsSection(appName: "云生", snapshot: $snapshot) {
            FeedbackDiagnostics(
                version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
                events: events, allowed: ["app.launched", "sync.failed"])
        }
    }
}
```

### 2. 提交后附加快照

保留同一草稿的会话与幂等键，内容变化后更换键。访客首次提交前调用一次 `connectGuest()`。登录用户由宿主完成 Support 会话交换，用 `SupportFeedbackAccess(csrfToken:cookies:)` 传入 Support Cookie，禁止传入宿主访问令牌。

```swift
let client = SupportFeedbackClient()
let access = try await client.connectGuest()
let key = UUID().uuidString
let draft = SupportFeedbackSubmission(product: "life", category: "problem",
    description: "保存后没有显示新记录", context: .init(source: "life-ios", version: "1.2.0"))
// 用户确认冻结的描述、截图和可选快照后才发送。
let receipt = try await client.submit(draft, key: key, access: access)
let privateLink = SupportFeedbackClient.ticketURL(receipt, requiringGuestAccess: true)
// 先展示提交回执。补传如失败，只重试下面的 attach，沿用原会话和同一快照。
if let snapshot, let id = receipt.ticketId {
    try await client.attach(snapshot, ticketID: id, access: access)
}
```

支持用 `FeedbackScreenshot.prepare(_:)` 在后台重编码用户选取的图片，传入 `screenshots`。访客链接含访问凭证，仅提供给本人保存，不写日志。任何传给外部模型的数据均需单独核对授权，上传勾选仅表示发送给 Support。

## 验证

在此目录运行 `swift test`。宿主参考实现见 `YunleFun/Services/SupportCenterStore.swift`，包含失败重试、过期响应丢弃、身份变更与回执状态。

## 可选的失败请求关联

为每个可信 API 主机初始化一个 `FeedbackFailures(host:)`。收到 HTTP 响应时调用 `record(_:scope:)`，scope 用本地会话标识，留在内存。仅接收 HTTPS、目标主机、400–599 和 UUID 格式的 X-Request-Id。最多保留最近四次失败。确认时将 `events(scope:)` 合并到同产品的候选事件，白名单加入 `network.request.failed`。没有请求编号时照常提交。服务端应生成唯一编号并写入结构化日志。

云待办 iOS 和 macOS 采用仓库内 SwiftPM 副本。在相邻的 todo 仓库执行 `python3 scripts/sync-feedback-kit.py` 同步，再执行两个平台的测试。无需给 App 配置腾讯云密钥。
