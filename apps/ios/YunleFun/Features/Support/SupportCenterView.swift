@_spi(Host) import YunleFeedback
import SwiftUI
import YunleSupportUI

struct SupportCenterView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: SupportCenterStore
    @State private var destination: SupportDestination
    @State private var description: String
    @State private var screenshots: [FeedbackScreenshot]
    @State private var isImportingScreenshots = false
    @State private var pendingSubmission: SubmissionDraft?
    @State private var product = "www"
    @State private var requestedTicket: String?
    @Environment(\.dismiss) private var dismiss
    private let openedFromLink: Bool
    private let boardProduct: String?
    private var filter: String? { destination == .board ? boardProduct : managedProduct }
    @State private var managedProduct: String?
    @State private var category = "problem"
    @State private var browser: SupportBrowserPage?
    @State private var nativeTicket: SupportTicketPage?
    @State private var screenshotPreview: FeedbackScreenshot?
    @State private var showLogin = false
    @State private var confirmSubmit = false
    @ObservedObject private var logs: DiagnosticLogStore
    @State private var snapshot: FeedbackDiagnostics?
    @Environment(\.requestFeedbackLogin) private var requestLogin
    @State private var deferredLogin: String?
    @State private var showTools = false
    @State private var showWebsite = false
    @State private var isTestFlight = false
    @State private var visibilityID = UUID()
    @State private var pendingShareClear: SharedFeedbackClearRequest?
    @Environment(\.screenshotFeedbackCoordinator) private var screenshotFeedback
    private let sharedHistory = SharedFeedbackHistory()
    @FocusState private var descriptionFocused: Bool

    private struct SubmissionDraft {
        let product: String
        let category: String
        let description: String
        let screenshots: [FeedbackScreenshot]
        let diagnostics: FeedbackDiagnostics?
        let scope: UUID
        let identity: UUID
    }

    init(logs: DiagnosticLogStore, accounts: AccountStore, initialIssueDescription: String = "",
         entry: SupportLink? = nil, service: SupportCenterServing = SupportCenterService()) {
        self.logs = logs
        self.accounts = accounts
        openedFromLink = entry != nil
        switch entry ?? .compose(nil) {
        case .compose(let product):
            _product = State(initialValue: product ?? "www")
            _destination = State(initialValue: .compose)
            boardProduct = nil
        case .tickets(let id):
            _requestedTicket = State(initialValue: id)
            _destination = State(initialValue: .tickets)
            boardProduct = nil
        case .board(let product):
            boardProduct = product
            _destination = State(initialValue: .board)
        case .roadmap:
            boardProduct = nil
            _destination = State(initialValue: .board)
        }
        _description = State(initialValue: initialIssueDescription)
        _screenshots = State(initialValue: [])
        _model = StateObject(wrappedValue: SupportCenterStore(accounts: accounts, service: service))
    }

    var body: some View {
        Form {
            if destination == .compose {
                if model.receipt == nil {
                    HStack(spacing: 12) {
                        Label("反馈仅发给应用维护者", systemImage: "lock.fill")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Image("MailCloud").resizable().scaledToFit().frame(width: 100).accessibilityHidden(true)
                    }
                    .listRowBackground(Color.accentColor.opacity(0.08))
                }
                TestFlightFeedbackSection(appName: "云乐坊", isTestFlight: isTestFlight)
                    .accessibilityIdentifier("feedback.testflight")
            } else {
                Button("返回反馈表单") { requestedTicket = nil; destination = .compose }
            }
            if let error = model.error {
                Section {
                    Text(error).accessibilityIdentifier("support.center.error")
                    if model.needsConsent {
                        Button("允许使用当前账号") { Task { await model.load(destination, product: filter, consent: true) } }
                    } else {
                        Button("重试连接") { Task { await model.load(destination, product: filter) } }
                    }
                }
            }
            switch destination {
            case .compose: compose
            case .tickets: tickets
            case .board: board
            case .manage: management
            }
            if destination == .compose { supportLinks }
        }
        .navigationTitle(destination == .compose ? "反馈与建议" : destination.title)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if openedFromLink {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }.disabled(model.isSubmitting || isImportingScreenshots)
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if descriptionFocused {
                    Button { descriptionFocused = false } label: { Label("收起键盘", systemImage: "keyboard.chevron.compact.down") }
                        .accessibilityIdentifier("feedback.dismiss-keyboard")
                }
                if destination == .compose && model.receipt == nil {
                    Button("提交") { prepare() }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("support.center.submit")
                }
            }
        }
        .task { isTestFlight = await TestFlightDistribution.current() }
        .onAppear { screenshotFeedback?.feedbackVisibilityChanged(visibilityID, visible: true) }
        .onDisappear { screenshotFeedback?.feedbackVisibilityChanged(visibilityID, visible: false) }
        .sheet(isPresented: $showWebsite) { SupportWebsiteView(accounts: accounts) }
        .sheet(isPresented: $showTools, onDismiss: {
            if let text = deferredLogin { deferredLogin = nil; requestLogin?(text) }
        }) {
            NavigationStack {
                DiagnosticToolsView(logs: logs, accounts: accounts, initialIssueDescription: description)
                    .environment(\.requestFeedbackLogin, requestLogin.map { _ in
                        { text in deferredLogin = text; showTools = false }
                    })
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { showTools = false } } }
            }
        }
        .confirmationDialog("清除本机分享反馈记录？", isPresented: Binding(
            get: { pendingShareClear != nil }, set: { if !$0 { pendingShareClear = nil } }),
            titleVisibility: .visible, presenting: pendingShareClear) { request in
            Button("清除本机记录", role: .destructive) {
                do { try sharedHistory.clear(expected: request.context); request.completed(nil) }
                catch { request.completed(error) }
                pendingShareClear = nil
            }
            Button("取消", role: .cancel) { pendingShareClear = nil }
        } message: { _ in Text("只清除本机保存的访问链接，不会删除支持中心的工单。") }
        .task(id: loadID) { await model.load(destination, product: filter) }
        .loadingOverlay(model.isLoading, hasContent: model.hasLoaded || destination == .compose, label: "正在连接支持中心") {
            await model.load(destination, product: filter)
        }
        .onChange(of: model.access?.userID) { _ in
            if let ticket = requestedTicket, let access = model.access, access.userID != nil, destination == .tickets {
                requestedTicket = nil
                nativeTicket = SupportTicketPage(ticketID: ticket, access: access)
            }
        }
        .onChange(of: accounts.identityGeneration) { _ in
            if !showLogin { requestedTicket = nil }
            browser = nil; nativeTicket = nil; confirmSubmit = false; description = ""; managedProduct = nil
            screenshotPreview = nil
            screenshots = []
            deferredLogin = nil; showTools = false; showWebsite = false; pendingShareClear = nil
            snapshot = nil; pendingSubmission = nil
            model.identityChanged()
        }
        .onChange(of: destination) { _ in browser = nil; confirmSubmit = false; descriptionFocused = false }
        .onChange(of: logs.scopeGeneration) { _ in
            snapshot = nil; pendingSubmission = nil; confirmSubmit = false
            model.discardPendingDiagnostics()
        }
        .onChange(of: category) { _ in snapshot = nil }
        .onChange(of: product) { _ in snapshot = nil }
        .sheet(item: $browser) { page in
            SupportBrowserView(page: page).id(accounts.identityGeneration)
        }
        .sheet(item: $nativeTicket) { page in
            SupportTicketView(page: page).id(accounts.identityGeneration)
        }
        .sheet(item: $screenshotPreview) { screenshot in
            NavigationStack { ScreenshotPreview(data: screenshot.data, imageLabel: "待提交的截图预览") }
        }
        .sheet(isPresented: $showLogin) {
            LoginView(continuationMessage: "登录后，支持中心会使用当前账号查看你的工单和管理权限。")
                .environmentObject(accounts)
        }
        .confirmationDialog("提交这条私密反馈？", isPresented: $confirmSubmit, titleVisibility: .visible,
                            presenting: pendingSubmission) { draft in
            Button("提交反馈") {
                Task {
                    guard draft.scope == logs.scopeGeneration, draft.identity == accounts.identityGeneration else { return }
                    await model.submit(product: draft.product, category: draft.category,
                                       description: draft.description, screenshots: draft.screenshots, diagnostics: draft.diagnostics)
                }
            }
            Button("取消", role: .cancel) { }
        } message: { draft in
            Text("将向\(SupportProduct.title(draft.product))支持人员发送描述、\(draft.screenshots.count) 张截图\(draft.diagnostics.map { "和 \($0.events.count) 条诊断事件" } ?? "，不含诊断信息")。")
        }
        .onChange(of: model.receipt?.id) { if $0 != nil { screenshots = []; snapshot = nil; description = "" } }
        .onChange(of: confirmSubmit) { if !$0 { pendingSubmission = nil } }
        .id(accounts.identityGeneration)
        .interactiveDismissDisabled(model.isSubmitting || isImportingScreenshots)
        .navigationBarBackButtonHidden(model.isSubmitting)
        .onDisappear { if !showTools && !showWebsite && browser == nil && nativeTicket == nil && screenshotPreview == nil { model.close() } }
    }

    private var canSubmit: Bool {
        model.access != nil && !model.isSubmitting && !model.isLoading && !accounts.isRestoring &&
        !isImportingScreenshots && (5...4000).contains(description.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
    }

    private func prepare() {
        guard canSubmit else { return }
        descriptionFocused = false
        pendingSubmission = SubmissionDraft(product: product, category: category, description: description,
            screenshots: screenshots, diagnostics: category == "problem" ? snapshot : nil,
            scope: logs.scopeGeneration, identity: accounts.identityGeneration)
        confirmSubmit = true
    }

    @ViewBuilder private var supportLinks: some View {
        Section {
            if accounts.user != nil { Button("我的反馈") { destination = .tickets } }
            Button { descriptionFocused = false; showTools = true } label: {
                Label("诊断与支持", systemImage: "stethoscope")
            }.accessibilityIdentifier("feedback.tools")
            Button { showWebsite = true } label: {
                Label("完整支持中心", systemImage: "globe")
            }.accessibilityIdentifier("feedback.support-website")
            Menu("更多") {
                Button("需求墙与路线图") { destination = .board }
                if accounts.user != nil { Button("反馈管理") { destination = .manage } }
            }
        } footer: { Text("需要通过邮件或微信联系？请打开“诊断与支持”。") }
        .disabled(model.isSubmitting || isImportingScreenshots)
        SharedFeedbackReceiptsSection(accounts: accounts, history: sharedHistory,
            onOpen: { nativeTicket = $0 },
            onRequestClear: { pendingShareClear = SharedFeedbackClearRequest(context: $0, completed: $1) })
            .id(accounts.identityGeneration)
            .disabled(model.isSubmitting)
    }

    private var loadID: String { "\(accounts.identityGeneration)|\(destination.rawValue)|\(filter ?? "")" }

    @ViewBuilder private var compose: some View {
        if let receipt = model.receipt {
            Section {
                Label("反馈已收到", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                switch model.attachment {
                case .none: EmptyView()
                case .uploading: ProgressView("正在附加诊断信息")
                case .sent: Label("已附带诊断信息", systemImage: "checkmark")
                case .failed:
                    Text("诊断信息尚未确认，反馈已保存。")
                    Button("重试上传诊断信息") { Task { await model.retryDiagnostics() } }
                }
                Text(receipt.id).font(.footnote.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("support.center.receipt")
                if let url = SupportCenterService.ticketURL(receipt) {
                    Button("查看工单与回复") { nativeTicket = SupportTicketPage(receipt: receipt, access: model.access) }
                    if accounts.user == nil {
                        ShareLink("保存工单访问链接", item: url)
                        Text("此链接包含访客访问凭证，请保存到自己的备忘录，不要转发给他人。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: { Text("反馈内容仅支持人员可见。请在工单中查看后续回复。") }
        } else {
            Section {
                Picker("反馈类型", selection: $category) {
                    Text("遇到问题").tag("problem")
                    Text("功能建议").tag("suggestion")
                    Text("其他").tag("other")
                }.pickerStyle(.segmented)
                TextEditor(text: $description).frame(minHeight: 120).focused($descriptionFocused)
                    .accessibilityLabel("问题描述").accessibilityIdentifier("feedback.description")
                Picker("相关产品", selection: $product) {
                    ForEach(SupportProduct.submissionIDs, id: \.self) { Text(SupportProduct.title($0)).tag($0) }
                }
            } header: { Text(category == "problem" ? "遇到了什么问题？" : "告诉我们你的想法") }
            footer: {
                Text("\(description.utf16.count) / 4000 · 至少 5 个字符，请勿填写密码或验证码。")
            }
            .disabled(model.isSubmitting)
            FeedbackScreenshotSection(screenshots: $screenshots, onPreview: { descriptionFocused = false; screenshotPreview = $0 },
                                      onImportingChanged: { isImportingScreenshots = $0 })
                .disabled(model.isSubmitting)
            if category == "problem" {
                FeedbackDiagnosticsSection(appName: "云乐坊", snapshot: $snapshot, capture: { logs.feedbackSnapshot(includeRequests: product == "www") })
                    .disabled(model.isSubmitting || accounts.isRestoring || logs.accountID != accounts.user?.id)
                    .id(logs.scopeGeneration.uuidString + product)
            }
            if accounts.user == nil {
                Text("可直接以访客身份反馈。请保存提交后的私密链接，方便查看回复。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var tickets: some View {
        if accounts.user == nil {
            Section {
                Text("请使用提交反馈时的账号登录。访客请打开保存的私密链接。")
                Button("登录云乐坊") { showLogin = true }
            }
        } else if let page = model.tickets, let access = model.access {
            Section {
                if page.items.isEmpty { Text("还没有工单").foregroundStyle(.secondary) }
                ForEach(page.items, id: \.id) { ticket in
                    Button {
                        nativeTicket = SupportTicketPage(ticketID: ticket.id, access: access)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(ticket.title).foregroundStyle(.primary)
                            Text("\(SupportProduct.title(ticket.productId)) · \(ticket.statusTitle)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if page.nextCursor != nil {
                    Button("加载更多工单") { Task { await model.load(.tickets, more: true) } }.disabled(model.isLoading)
                }
            }
        }
    }

    @ViewBuilder private var board: some View {
        Section {
            if model.hasLoaded && model.board.isEmpty { Text("暂时没有公开需求。").foregroundStyle(.secondary) }
            ForEach(model.board) { item in
                NavigationLink {
                    SupportBoardDetail(item: item, access: model.access)
                } label: { boardRow(item) }
            }
            if model.boardCursor != nil {
                Button("加载更多需求") { Task { await model.load(.board, product: boardProduct, more: true) } }.disabled(model.isLoading)
            }
        } header: { Text("公开需求与产品进展") }
        footer: { Text("查看大家关心的问题。投票与完整路线图可在支持中心网页中继续。") }
        Section { Button("查看路线图") { open(path: "roadmap") } }
    }

    @ViewBuilder private var management: some View {
        if accounts.user == nil {
            Section {
                Label("登录后验证管理权限", systemImage: "person.badge.key")
                Button("登录云乐坊") { showLogin = true }
            }
        } else if let dashboard = model.dashboard {
            Section {
                Picker("管理产品", selection: Binding(get: { managedProduct ?? dashboard.productId }, set: { managedProduct = $0 })) {
                    ForEach(dashboard.productIds, id: \.self) { Text(SupportProduct.title($0)).tag($0) }
                }
            }
            Section("私密反馈") {
                if dashboard.privateFeedback.items.isEmpty { Text("当前没有私密反馈。").foregroundStyle(.secondary) }
                ForEach(dashboard.privateFeedback.items) { item in
                    NavigationLink {
                        SupportPrivateDetail(item: item, access: model.access)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.description).lineLimit(3)
                            Text("\(item.sourceSummary) · \(item.statusTitle)").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
                if dashboard.privateFeedback.nextCursor != nil {
                    Button("下一页私密反馈") { Task { await model.load(.manage, product: dashboard.productId, more: true) } }
                        .disabled(model.isLoading)
                }
            }
            Section("公开需求") {
                ForEach(dashboard.feedback.items) { item in
                    NavigationLink { SupportBoardDetail(item: item, access: model.access) } label: { boardRow(item) }
                }
                Button("打开完整反馈管理") { open(path: "manage") }
            }
        }
    }

    private func boardRow(_ item: SupportBoardItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title).font(.headline)
            Text("\(SupportProduct.title(item.productId)) · \(item.statusTitle) · \(item.voteCount) 票")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
    private func open(path: String) { browser = SupportBrowserPage(url: SupportCenterService.pageURL(path: path), access: model.access) }
}

private struct SupportBoardDetail: View {
    let item: SupportBoardItem
    let access: SupportAccess?
    @State private var browser: SupportBrowserPage?
    var body: some View {
        List {
            Section {
                Text(item.title).font(.title2.bold())
                LabeledContent("状态", value: item.statusTitle)
                LabeledContent("支持票数", value: String(item.voteCount))
                Text(item.publicContent).textSelection(.enabled)
            }
            if let response = item.officialResponse, !response.isEmpty { Section("官方回复") { Text(response).textSelection(.enabled) } }
            Section {
                Button("在支持中心继续") {
                    browser = SupportBrowserPage(url: SupportCenterService.pageURL(path: "feedback/" + item.id), access: access)
                }
            }
        }
        .navigationTitle("需求详情").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $browser) { SupportBrowserView(page: $0) }
    }
}

private struct SupportPrivateDetail: View {
    let item: SupportPrivateItem
    let access: SupportAccess?
    @State private var browser: SupportBrowserPage?
    var body: some View {
        List {
            Section {
                LabeledContent("产品", value: SupportProduct.title(item.productId))
                LabeledContent("来源平台", value: item.sourceTitle)
                if let version = item.context?.version, !version.isEmpty {
                    LabeledContent("客户端版本", value: version)
                }
                LabeledContent("状态", value: item.statusTitle)
                Text(item.description).textSelection(.enabled)
                Text(item.id).font(.caption.monospaced()).textSelection(.enabled)
            }
            Section {
                Button("处理工单与回复") {
                    let path = item.ticketId.map { "manage/tickets/" + $0 } ?? "manage"
                    browser = SupportBrowserPage(url: SupportCenterService.pageURL(path: path), access: access)
                }
            }
        }
        .navigationTitle("私密反馈").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $browser) { SupportBrowserView(page: $0) }
    }
}
