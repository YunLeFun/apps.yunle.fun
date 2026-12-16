@_spi(Host) import YunleFeedback
import SwiftUI
import YunleSupportUI

struct SupportCenterView: View {
    let logs: DiagnosticLogStore
    let accounts: AccountStore
    var initialIssueDescription = ""
    var entry: SupportLink?
    var service: SupportCenterServing = SupportCenterService()

    var body: some View {
        switch entry ?? .compose(nil) {
        case .compose(let product):
            FeedbackComposeView(logs: logs, accounts: accounts, initialProduct: product ?? "www",
                                initialIssueDescription: initialIssueDescription, openedFromLink: entry != nil, service: service)
        case .tickets(let id):
            MyFeedbackView(accounts: accounts, requestedTicket: id, openedFromLink: true, service: service)
        case .board(let product):
            SupportBoardView(accounts: accounts, boardProduct: product, openedFromLink: true, service: service)
        case .roadmap:
            SupportBoardView(accounts: accounts, boardProduct: nil, openedFromLink: true, service: service)
        }
    }
}

private struct SupportErrorSection: View {
    @ObservedObject var model: SupportCenterStore
    let destination: SupportDestination
    var product: String?

    var body: some View {
        if let error = model.error {
            Section {
                Text(error).accessibilityIdentifier("support.center.error")
                Button(model.needsConsent ? "允许使用当前账号" : "重试连接") {
                    Task { await model.load(destination, product: product, consent: model.needsConsent) }
                }
            }
        }
    }
}

struct FeedbackComposeView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: SupportCenterStore
    @State private var description: String
    @State private var screenshots: [FeedbackScreenshot]
    @State private var isImportingScreenshots = false
    @State private var pendingSubmission: SubmissionDraft?
    @State private var product = "www"
    @Environment(\.dismiss) private var dismiss
    private let openedFromLink: Bool
    @State private var category = "problem"
    @State private var nativeTicket: SupportTicketPage?
    @State private var screenshotPreview: FeedbackScreenshot?
    @State private var confirmSubmit = false
    @ObservedObject private var logs: DiagnosticLogStore
    @State private var snapshot: FeedbackDiagnostics?
    @Environment(\.requestFeedbackLogin) private var requestLogin
    @State private var deferredLogin: String?
    @State private var showTools = false
    @State private var isTestFlight = false
    @State private var visibilityID = UUID()
    @Environment(\.screenshotFeedbackCoordinator) private var screenshotFeedback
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

    init(logs: DiagnosticLogStore, accounts: AccountStore, initialProduct: String = "www",
         initialIssueDescription: String = "", openedFromLink: Bool = false,
         service: SupportCenterServing = SupportCenterService()) {
        self.logs = logs
        self.accounts = accounts
        self.openedFromLink = openedFromLink
        _product = State(initialValue: initialProduct)
        _description = State(initialValue: initialIssueDescription)
        _screenshots = State(initialValue: [])
        _model = StateObject(wrappedValue: SupportCenterStore(accounts: accounts, service: service))
    }

    var body: some View {
        Form {
            if model.receipt == nil {
                HStack(spacing: 12) {
                    Label("反馈仅发给应用维护者", systemImage: "lock.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image("MailCloud").resizable().scaledToFit().frame(width: 100).accessibilityHidden(true)
                }
                .listRowBackground(Color.accentColor.opacity(0.08))
            }
            SupportErrorSection(model: model, destination: .compose)
            compose
        }
        .navigationTitle("提交反馈")
        .navigationBarTitleDisplayMode(.inline)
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
                if model.receipt == nil {
                    Button("提交") { prepare() }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("support.center.submit")
                }
            }
        }
        .task { isTestFlight = await TestFlightDistribution.current() }
        .onAppear { screenshotFeedback?.feedbackVisibilityChanged(visibilityID, visible: true) }
        .onDisappear { screenshotFeedback?.feedbackVisibilityChanged(visibilityID, visible: false) }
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
        .task(id: accounts.identityGeneration) { await model.load(.compose) }
        .loadingOverlay(model.isLoading, hasContent: true, label: "正在连接支持中心") {
            await model.load(.compose)
        }
        .onChange(of: accounts.identityGeneration) { _ in
            nativeTicket = nil
            confirmSubmit = false
            description = ""
            screenshotPreview = nil
            screenshots = []
            deferredLogin = nil
            showTools = false
            snapshot = nil
            pendingSubmission = nil
            model.identityChanged()
        }
        .onChange(of: logs.scopeGeneration) { _ in
            snapshot = nil; pendingSubmission = nil; confirmSubmit = false
            model.discardPendingDiagnostics()
        }
        .onChange(of: category) { _ in snapshot = nil }
        .onChange(of: product) { _ in snapshot = nil }
        .sheet(item: $nativeTicket) { page in
            SupportTicketView(page: page).id(accounts.identityGeneration)
        }
        .sheet(item: $screenshotPreview) { screenshot in
            NavigationStack { ScreenshotPreview(data: screenshot.data, imageLabel: "待提交的截图预览") }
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
        .onDisappear {
            if !showTools && nativeTicket == nil && screenshotPreview == nil { model.close() }
        }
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
            Section {
                Button { descriptionFocused = false; showTools = true } label: {
                    SupportMenuLabel("诊断与支持", icon: .system("stethoscope"))
                }
                .tint(.primary)
                .supportMenuRow()
                .accessibilityIdentifier("feedback.tools")
            } footer: { Text("需要上传完整诊断日志，或通过邮件、微信联系支持？可打开“诊断与支持”。") }
            .disabled(model.isSubmitting || isImportingScreenshots)
            if isTestFlight {
                Section {
                    DisclosureGroup("TestFlight 截图反馈指引") {
                        Text("截屏后打开系统截屏预览，选择“共享 Beta 版反馈”。也可以在 TestFlight 中选择云乐坊，点“发送反馈”，再选择“包括截屏”。提交前请遮挡个人信息。")
                            .font(.subheadline)
                        Link(destination: URL(string: "https://support.yunle.fun/testflight")!) {
                            SupportMenuLabel("查看截图反馈指引", icon: .system("viewfinder"), external: true)
                        }
                        .supportMenuRow()
                        .accessibilityIdentifier("feedback.testflight.guide")
                        Link(destination: URL(string: "https://testflight.apple.com/")!) {
                            SupportMenuLabel("Apple 官方 TestFlight 指引", icon: .system("apple.logo"), external: true)
                        }
                        .supportMenuRow()
                        .accessibilityIdentifier("feedback.testflight.official")
                    }
                }
                .accessibilityIdentifier("feedback.testflight.section")
            }
            if accounts.user == nil {
                Text("可直接以访客身份反馈。请保存提交后的私密链接，方便查看回复。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct MyFeedbackView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: SupportCenterStore
    @State private var requestedTicket: String?
    @Environment(\.dismiss) private var dismiss
    private let openedFromLink: Bool
    @State private var nativeTicket: SupportTicketPage?
    @State private var showLogin = false
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sharedModel = SharedFeedbackReceiptsModel()
    @State private var pendingShareClear: SharedFeedbackContext?

    init(accounts: AccountStore, requestedTicket: String? = nil, openedFromLink: Bool = false,
         service: SupportCenterServing = SupportCenterService()) {
        self.accounts = accounts
        self.openedFromLink = openedFromLink
        _requestedTicket = State(initialValue: requestedTicket)
        _model = StateObject(wrappedValue: SupportCenterStore(accounts: accounts, service: service))
    }

    var body: some View {
        Form {
            if accounts.user != nil { SupportErrorSection(model: model, destination: .tickets) }
            tickets
            SharedFeedbackReceiptsSection(model: sharedModel, reload: reloadShared,
                onOpen: { nativeTicket = $0 }, onRequestClear: { pendingShareClear = $0 })
        }
        .navigationTitle("我的反馈")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if openedFromLink {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
        .task(id: accounts.identityGeneration) {
            reloadShared()
            if accounts.user != nil { await model.load(.tickets) }
        }
        .onChange(of: accounts.isRestoring) { _ in reloadShared() }
        .onChange(of: scenePhase) { if $0 == .active { reloadShared() } }
        .loadingOverlay(model.isLoading, hasContent: model.hasLoaded || !sharedModel.records.isEmpty, label: "正在连接支持中心") {
            await model.load(.tickets)
        }
        .onChange(of: model.access?.userID) { _ in
            if let ticket = requestedTicket, let access = model.access, access.userID != nil {
                requestedTicket = nil
                nativeTicket = SupportTicketPage(ticketID: ticket, access: access)
            }
        }
        .onChange(of: accounts.identityGeneration) { _ in
            if !showLogin { requestedTicket = nil }
            showLogin = false
            nativeTicket = nil
            pendingShareClear = nil
            model.identityChanged()
        }
        .confirmationDialog("清除本机分享反馈记录？", isPresented: Binding(
            get: { pendingShareClear != nil }, set: { if !$0 { pendingShareClear = nil } }),
            titleVisibility: .visible, presenting: pendingShareClear) { request in
            Button("清除本机记录", role: .destructive) {
                sharedModel.clear(request)
                pendingShareClear = nil
            }
            Button("取消", role: .cancel) { pendingShareClear = nil }
        } message: { _ in Text("只清除本机保存的访问链接，不会删除支持中心的工单。") }
        .sheet(item: $nativeTicket) { page in
            SupportTicketView(page: page).id(accounts.identityGeneration)
        }
        .sheet(isPresented: $showLogin) {
            LoginView(continuationMessage: "登录后，支持中心会使用当前账号查看你的工单。")
                .environmentObject(accounts)
        }
        .onDisappear { if !showLogin && nativeTicket == nil { model.close() } }
    }

    private func reloadShared() {
        sharedModel.reload(userID: accounts.user?.id, isRestoring: accounts.isRestoring)
    }

    @ViewBuilder private var tickets: some View {
        if accounts.user == nil {
            Section {
                Text("登录后可查看当前账号提交的反馈工单。通过系统分享提交的访客工单会显示在下方。")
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
                    .tint(.primary)
                }
                if page.nextCursor != nil {
                    Button("加载更多工单") { Task { await model.load(.tickets, more: true) } }.disabled(model.isLoading)
                }
            }
        }
    }
}

struct SupportBoardView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: SupportCenterStore
    @Environment(\.dismiss) private var dismiss
    private let openedFromLink: Bool
    private let boardProduct: String?
    @State private var browser: SupportBrowserPage?
    @State private var selectedItem: SupportBoardItem?

    init(accounts: AccountStore, boardProduct: String? = nil, openedFromLink: Bool = false,
         service: SupportCenterServing = SupportCenterService()) {
        self.accounts = accounts
        self.openedFromLink = openedFromLink
        self.boardProduct = boardProduct
        _model = StateObject(wrappedValue: SupportCenterStore(accounts: accounts, service: service))
    }

    var body: some View {
        Form {
            SupportErrorSection(model: model, destination: .board, product: boardProduct)
            board
        }
        .navigationTitle("需求墙与路线图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if openedFromLink {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedItem != nil },
            set: { if !$0 { selectedItem = nil } }
        )) {
            if let item = selectedItem {
                SupportBoardDetail(item: item, accounts: accounts)
            }
        }
        .task(id: "\(accounts.identityGeneration)|\(boardProduct ?? "")") {
            await model.load(.board, product: boardProduct)
        }
        .loadingOverlay(model.isLoading, hasContent: model.hasLoaded, label: "正在连接支持中心") {
            await model.load(.board, product: boardProduct)
        }
        .onChange(of: accounts.identityGeneration) { _ in
            browser = nil
            selectedItem = nil
            model.identityChanged()
        }
        .sheet(item: $browser) { page in
            SupportBrowserView(page: page).id(accounts.identityGeneration)
        }
        .onDisappear { if browser == nil && selectedItem == nil { model.close() } }
    }

    @ViewBuilder private var board: some View {
        Section {
            if model.hasLoaded && model.board.isEmpty { Text("暂时没有公开需求。").foregroundStyle(.secondary) }
            ForEach(model.board) { item in
                Button { selectedItem = item } label: {
                    HStack(spacing: 12) {
                        boardRow(item)
                        Spacer(minLength: 8)
                        rowChevron
                    }
                    .contentShape(Rectangle())
                }
                .tint(.primary)
            }
            if model.boardCursor != nil {
                Button("加载更多需求") { Task { await model.load(.board, product: boardProduct, more: true) } }.disabled(model.isLoading)
            }
        } header: { Text("公开需求与产品进展") }
        footer: { Text("查看大家关心的问题。投票与完整路线图可在支持中心网页中继续。") }
        Section {
            Button { open(path: "roadmap") } label: {
                SupportMenuLabel("查看路线图", icon: .system("globe"), external: true)
            }
            .tint(.primary)
            .supportMenuRow()
        }
    }

    private func open(path: String) { browser = SupportBrowserPage(url: SupportCenterService.pageURL(path: path), access: model.access) }
}

struct SupportManagementView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: SupportCenterStore
    @Environment(\.dismiss) private var dismiss
    private let openedFromLink: Bool
    @State private var managedProduct: String?
    @State private var showLogin = false
    @State private var browser: SupportBrowserPage?
    @State private var detail: DetailDestination?

    private enum DetailDestination {
        case board(SupportBoardItem)
        case privateFeedback(SupportPrivateItem)
    }

    init(accounts: AccountStore, openedFromLink: Bool = false,
         service: SupportCenterServing = SupportCenterService()) {
        self.accounts = accounts
        self.openedFromLink = openedFromLink
        _model = StateObject(wrappedValue: SupportCenterStore(accounts: accounts, service: service))
    }

    var body: some View {
        Form {
            if accounts.user != nil { SupportErrorSection(model: model, destination: .manage, product: managedProduct) }
            management
        }
        .navigationTitle("反馈管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if openedFromLink {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { detail != nil },
            set: { if !$0 { detail = nil } }
        )) {
            switch detail {
            case .privateFeedback(let item):
                SupportPrivateDetail(item: item, accounts: accounts)
            case .board(let item):
                SupportBoardDetail(item: item, accounts: accounts)
            case nil:
                EmptyView()
            }
        }
        .task(id: "\(accounts.identityGeneration)|\(managedProduct ?? "")") {
            guard accounts.user != nil else { return }
            await model.load(.manage, product: managedProduct)
        }
        .loadingOverlay(model.isLoading, hasContent: model.hasLoaded, label: "正在连接支持中心") {
            await model.load(.manage, product: managedProduct)
        }
        .onChange(of: accounts.identityGeneration) { _ in
            browser = nil
            detail = nil
            managedProduct = nil
            showLogin = false
            model.identityChanged()
        }
        .sheet(item: $browser) { page in
            SupportBrowserView(page: page).id(accounts.identityGeneration)
        }
        .sheet(isPresented: $showLogin) {
            LoginView(continuationMessage: "登录后，支持中心会使用当前账号查看你的工单和管理权限。")
                .environmentObject(accounts)
        }
        .onDisappear {
            if browser == nil && !showLogin && detail == nil {
                model.close()
            }
        }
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
                    Button { detail = .privateFeedback(item) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.description).foregroundStyle(.primary).lineLimit(3)
                                Text("\(item.sourceSummary) · \(item.statusTitle)").font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                            Spacer(minLength: 8)
                            rowChevron
                        }
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                }
                if dashboard.privateFeedback.nextCursor != nil {
                    Button("下一页私密反馈") { Task { await model.load(.manage, product: dashboard.productId, more: true) } }
                        .disabled(model.isLoading)
                }
            }
            Section("公开需求") {
                ForEach(dashboard.feedback.items) { item in
                    Button { detail = .board(item) } label: {
                        HStack(spacing: 12) {
                            boardRow(item)
                            Spacer(minLength: 8)
                            rowChevron
                        }
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                }
                Button { open(path: "manage") } label: {
                    SupportMenuLabel("打开完整反馈管理", icon: .system("globe"), external: true)
                }
                .tint(.primary)
                .supportMenuRow()
            }
        }
    }

    private func open(path: String) { browser = SupportBrowserPage(url: SupportCenterService.pageURL(path: path), access: model.access) }
}

private var rowChevron: some View {
    Image(systemName: "chevron.right")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
}

private func boardRow(_ item: SupportBoardItem) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(item.title).font(.headline).foregroundStyle(.primary)
        Text("\(SupportProduct.title(item.productId)) · \(item.statusTitle) · \(item.voteCount) 票")
            .font(.caption).foregroundStyle(.secondary)
    }.padding(.vertical, 4)
}

private struct SupportBoardDetail: View {
    let item: SupportBoardItem
    @ObservedObject var accounts: AccountStore
    @State private var showWebsite = false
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
                Button { showWebsite = true } label: {
                    SupportMenuLabel("在支持中心继续", icon: .system("globe"), external: true)
                }
                .tint(.primary)
                .supportMenuRow()
            }
        }
        .navigationTitle("需求详情").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWebsite) {
            SupportWebsiteView(accounts: accounts, url: SupportCenterService.pageURL(path: "feedback/" + item.id))
        }
        .onChange(of: accounts.identityGeneration) { _ in showWebsite = false }
    }
}

private struct SupportPrivateDetail: View {
    let item: SupportPrivateItem
    @ObservedObject var accounts: AccountStore
    @State private var showWebsite = false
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
                Button { showWebsite = true } label: {
                    SupportMenuLabel("处理工单与回复", icon: .system("globe"), external: true)
                }
                .tint(.primary)
                .supportMenuRow()
            }
        }
        .navigationTitle("私密反馈").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWebsite) {
            SupportWebsiteView(accounts: accounts, url: SupportCenterService.pageURL(path: item.ticketId.map { "manage/tickets/" + $0 } ?? "manage"))
        }
        .onChange(of: accounts.identityGeneration) { _ in showWebsite = false }
    }
}
