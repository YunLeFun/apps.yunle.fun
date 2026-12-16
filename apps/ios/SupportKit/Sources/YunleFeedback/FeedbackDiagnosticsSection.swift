import SwiftUI

/// Captures on explicit opt-in. Reset the binding when the account or product changes.
public struct FeedbackDiagnosticsSection: View {
    @Binding private var snapshot: FeedbackDiagnostics?
    @State private var emptySnapshot = false
    private let appName: String
    private let capture: () -> FeedbackDiagnostics?

    public init(appName: String, snapshot: Binding<FeedbackDiagnostics?>, capture: @escaping () -> FeedbackDiagnostics?) {
        self.appName = appName
        _snapshot = snapshot
        self.capture = capture
    }

    public var body: some View {
        Section {
            Toggle("附带诊断信息", isOn: Binding(get: { snapshot != nil }, set: { enabled in
                snapshot = enabled ? capture() : nil
                emptySnapshot = enabled && snapshot == nil
            }))
            .accessibilityIdentifier("feedback.attach")
            if let snapshot {
                DisclosureGroup("预览 \(snapshot.events.count) 条事件") {
                    Text("\(appName) \(snapshot.version) (\(snapshot.build))")
                    ForEach(Array(snapshot.events.enumerated()), id: \.offset) { _, item in
                        Text("\(Date(timeIntervalSince1970: Double(item.time) / 1000).formatted(date: .abbreviated, time: .standard)) · \(item.code)")
                            .font(.caption).textSelection(.enabled)
                        if let status = item.status, let id = item.requestId {
                            Text("HTTP \(status) · \(id)").font(.caption).textSelection(.enabled)
                        }
                    }
                }
            } else if emptySnapshot {
                Text("最近 15 分钟没有可附带的记录，可直接提交反馈。").font(.footnote)
            }
        } footer: {
            Text("仅发送开启前 15 分钟内的应用事件和版本，最多 64 条（含最多 4 个失败请求编号和状态码），在线保留 7 天。仅供支持人员排查，不会自动交给 AI。")
        }
    }
}
