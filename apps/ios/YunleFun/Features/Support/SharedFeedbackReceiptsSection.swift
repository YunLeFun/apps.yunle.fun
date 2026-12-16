import SwiftUI

@MainActor
final class SharedFeedbackReceiptsModel: ObservableObject {
    @Published private(set) var records: [SharedFeedbackRecord] = []
    @Published private(set) var error: String?
    private(set) var context: SharedFeedbackContext?
    private let history: SharedFeedbackHistory
    private let channel: FeedbackChannel

    init(history: SharedFeedbackHistory = SharedFeedbackHistory(), channel: FeedbackChannel = .current) {
        self.history = history
        self.channel = channel
    }

    func reload(userID: String?, isRestoring: Bool) {
        guard !isRestoring else {
            context = nil
            records = []
            error = nil
            return
        }
        do {
            try history.activate(userID: userID, channel: channel)
            context = try history.rememberedContext()
            records = try context.map { try history.records(expected: $0) } ?? []
            error = nil
        } catch {
            context = nil
            records = []
            self.error = (error as? SharedFeedbackHistoryError)?.message ?? "分享反馈记录暂时无法读取，请稍后重试。"
        }
    }

    func clear(_ request: SharedFeedbackContext) {
        guard request == context else { return }
        do {
            try history.clear(expected: request)
            records = []
            error = nil
        } catch {
            self.error = (error as? SharedFeedbackHistoryError)?.message ?? "暂时无法清除记录，请稍后重试。"
        }
    }
}

struct SharedFeedbackReceiptsSection: View {
    @ObservedObject var model: SharedFeedbackReceiptsModel
    let reload: () -> Void
    let onOpen: (SupportTicketPage) -> Void
    let onRequestClear: (SharedFeedbackContext) -> Void

    var body: some View {
        if !model.records.isEmpty || model.error != nil {
            Section {
                if let error = model.error {
                    Text(error).accessibilityIdentifier("feedback.shared.error")
                    Button("重新读取分享反馈", action: reload)
                }
                ForEach(model.records) { record in
                    Button {
                        if record.ticketURL != nil { onOpen(SupportTicketPage(receipt: record.receipt)) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SupportProduct.title(record.receipt.productId)).foregroundStyle(.primary)
                            Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(record.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                    .accessibilityLabel("查看分享反馈工单，\(SupportProduct.title(record.receipt.productId))，\(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .accessibilityIdentifier("feedback.shared.ticket")
                }
                if !model.records.isEmpty, let context = model.context {
                    Button("清除本机分享反馈记录", role: .destructive) { onRequestClear(context) }
                        .accessibilityIdentifier("feedback.shared.clear")
                }
            } header: { Text("从系统分享提交的反馈") }
            footer: { Text("最多保留 20 条本机访客工单链接，切换账号后清空。链接仅供自己查看，请勿转发。") }
        }
    }
}
