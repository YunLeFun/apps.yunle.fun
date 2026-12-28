import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var runtime: NativeWebRuntime
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var sync: HomeSyncCoordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("home.showRecent") private var showRecent = true
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var editing = false
    @State private var isRefreshing = false
    @State private var membershipRefreshTrigger = 0
    @State private var removals = 0
    @State private var openFolder: HomeFolderSelection?
    @State private var pinChanges = 0
    @State private var viewportWidth: CGFloat = 0
    @State private var stableViewportHeight: CGFloat = 0
    let browse: () -> Void
    @Environment(\.openHomeRoute) private var openRoute

    /// Everything that changes the visible grid; animating on it lets icons
    /// glide into place after add / remove / pin instead of jumping.
    private var layoutKey: [String] { library.layoutKey }

    var body: some View {
        Group {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HomeResults(query: searchText)
            } else if let issue = library.storageError {
                ScrollView {
                    ContentStateView(title: "云居需要一点帮助", systemImage: "externaldrive.badge.exclamationmark", message: issue,
                                     actionTitle: "重试") {
                        library.activateAccount(library.accountID)
                        library.updateCatalog(catalog.applications, markingMissingPublicAppsUnavailable: catalog.successfulLoadID != nil)
                        sync.identityChanged()
                    }
                }
            } else if editing && !dynamicTypeSize.isAccessibilitySize {
                editCanvas
            } else if editing {
                List {
                    let installed = library.installedApplications
                    ForEach(installed, id: \.homeKey) { app in
                        ApplicationRow(application: current(app))
                    }
                        .onMove(perform: library.move)
                        .onDelete { indices in
                            let apps = indices.map { installed[$0] }
                            apps.forEach(library.remove)
                        }
                    if !library.snapshot.configuration.dockApps.isEmpty {
                        Section("常用应用") {
                            ForEach(library.dockApplications, id: \.homeKey) { app in
                                HStack {
                                    ApplicationRow(application: current(app))
                                    Spacer()
                                    Button { withAnimation(Motion.fade) { library.setPinned(app, false) } } label: {
                                        Label("取消常用", systemImage: "pin.slash")
                                    }
                                }
                            }
                        }
                    }
                }
                .environment(\.editMode, .constant(.active))
            } else if library.snapshot.configuration.installedApps.isEmpty && library.snapshot.configuration.dockApps.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        statusNotices
                        runningApplicationsLink
                        HomeContextualTipsView().equatable()
                        ContentStateView(title: "把喜欢的应用带回云居", systemImage: "square.grid.2x2",
                                         message: "从工坊添加应用，下次打开更顺手。", actionTitle: "去工坊看看", action: browse)
                            .accessibilityIdentifier("home.empty")
                    }
                    .padding()
                }
            } else {
                if dynamicTypeSize.isAccessibilitySize {
                    List { homeSections(metrics: gridMetrics(for: 0)) }
                } else {
                    let metrics = gridMetrics(for: viewportWidth)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) { homeSections(metrics: metrics) }
                            .padding(.horizontal, HomeGridMetrics.margin)
                            .padding(.vertical)
                            .frame(maxWidth: .infinity, minHeight: stableViewportHeight > 0 ? stableViewportHeight : nil, alignment: .topLeading)
                            // Like the system home screen, holding blank space starts editing.
                            .background(Color.clear.contentShape(Rectangle()).onLongPressGesture(perform: enterEditing))
                    }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if abs(size.width - viewportWidth) > 0.5 {
                            viewportWidth = size.width
                            stableViewportHeight = size.height
                        } else if stableViewportHeight == 0 || abs(size.height - stableViewportHeight) > 80 {
                            stableViewportHeight = size.height
                        }
                    }
                }
            }
        }
        .haptic(.impact, trigger: removals)
        .haptic(.impact, trigger: editing) { old, new in !old && new }
        .onChange(of: layoutKey) { keys in
            if editing && keys == ["|"] { withAnimation(Motion.fade) { editing = false } }
        }
        .onAppear { syncTipsState() }
        .onChange(of: layoutKey) { _ in syncTipsState() }
        .onChange(of: runtime.applications.count) { count in
            if count > 0 { ContextualTipsCoordinator.recordRunningSessionAvailable() }
        }
        .haptic(.selection, trigger: pinChanges)
        .yunleRefreshable { await refreshHome() }
        .navigationTitle("云居")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(dynamicTypeSize.isAccessibilitySize ? "搜索" : "搜索应用、游戏、用户和功能"))
        .modifier(HomeSearchSuggestions(query: $searchText))
        .onChange(of: accounts.identityGeneration) { _ in searchText = "" }
        .onChange(of: scenePhase) {
            if $0 == .active {
                Task {
                    if catalog.error != nil { await refreshCatalog() }
                }
            }
        }
        .background { HomeMembershipRefresh(refreshTrigger: membershipRefreshTrigger) }
        .sheet(item: $openFolder) { HomeFolderView(folderID: $0.id) }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if library.canUndoLayout {
                    Button { library.undoLayout() } label: { Label("撤销上次编辑", systemImage: "arrow.uturn.backward") }
                        .keyboardShortcut("z", modifiers: .command)
                }
            }
            ToolbarItem(placement: .navigationBarLeading) {
                HomeAssistantToolbarButton()
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if editing {
                    Button("完成") { withAnimation(Motion.fade) { editing = false } }
                        .accessibilityIdentifier("home.edit.done")
                } else if dynamicTypeSize.isAccessibilitySize {
                    NavigationLink { HomeOptionsView { dismiss in
                        homeActions(edit: { enterEditing(); dismiss() }, add: { dismiss(); browse() })
                    } } label: {
                        optionsLabel
                    }
                    .accessibilityLabel("云居选项")
                    .accessibilityValue(showsSyncActivity ? "正在同步云居" : (showsCatalogActivity ? "正在载入应用信息" : ""))
                    .accessibilityIdentifier("home.options")
                } else {
                    Menu {
                        homeActions(edit: enterEditing, add: browse)
                    } label: { optionsLabel }
                    .accessibilityLabel("云居选项")
                    .accessibilityValue(showsSyncActivity ? "正在同步云居" : (showsCatalogActivity ? "正在载入应用信息" : ""))
                    .accessibilityIdentifier("home.options")
                }
            }
        }
    }

    @ViewBuilder private func homeActions(edit: @escaping () -> Void, add: @escaping () -> Void) -> some View {
        Button { openRoute(.feature(.scan)) } label: { Label("扫一扫", systemImage: "qrcode.viewfinder") }
            .accessibilityIdentifier("home.scan")
        Button(action: add) { Label("添加应用", systemImage: "square.grid.2x2") }
            .accessibilityIdentifier("home.add")
        Button { openRoute(.feature(.friends)) } label: { Label("添加好友", systemImage: "person.badge.plus") }
            .accessibilityIdentifier("home.friends")
        Button { openRoute(.feature(.join)) } label: { Label("加入房间", systemImage: "person.2.badge.plus") }
            .accessibilityIdentifier("home.join")
        Divider()
        if !library.snapshot.configuration.installedApps.isEmpty || !library.snapshot.configuration.dockApps.isEmpty {
            Button(action: edit) { Label("编辑云居", systemImage: "square.and.pencil") }
        }
        if !runtime.applications.isEmpty {
            NavigationLink { RunningApplicationsView() } label: {
                Label("正在运行（\(runtime.applications.count)）", systemImage: "square.stack")
            }
        }
        if accounts.user != nil || sync.supportsICloud {
            NavigationLink { HomeSyncSettingsView() } label: { Label(sync.message, systemImage: "icloud") }
        }
    }

    private var showsSyncActivity: Bool {
        sync.isActive && sync.isSyncing && !isRefreshing
    }

    private var showsCatalogActivity: Bool {
        showsCatalogLoadingRow && !isRefreshing
    }

    private var showsFirstSyncProgress: Bool {
        let snapshot = library.snapshot
        return showsSyncActivity && snapshot.base == nil
            && snapshot.configuration.installedApps.isEmpty && snapshot.configuration.dockApps.isEmpty
    }

    private var optionsLabel: some View {
        ZStack {
            if showsFirstSyncProgress {
                ProgressView()
                    .controlSize(.small)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("home.sync.progress")
            } else {
                Image(systemName: "plus")
            }
        }
        .frame(width: 24, height: 24)
    }

    private func enterEditing() {
        guard !library.snapshot.configuration.installedApps.isEmpty || !library.snapshot.configuration.dockApps.isEmpty else { return }
        ContextualTipsCoordinator.markHomeEdited()
        withAnimation(Motion.fade) { editing = true }
    }

    private func syncTipsState() {
        let count = library.snapshot.configuration.installedApps.count + library.snapshot.configuration.dockApps.count
        ContextualTipsCoordinator.updateHomeAppCount(count)
        if !runtime.applications.isEmpty {
            ContextualTipsCoordinator.recordRunningSessionAvailable()
        }
    }

    /// 我的应用: with 常用应用 shown, pinned apps live only there; with it hidden,
    /// dock-only apps join the end of the main grid.
    private var mainApplications: [CloudApplication] {
        let installed = library.installedApplications
        if library.snapshot.dockVisible {
            let pinned = library.pinnedKeys
            return installed.filter { !pinned.contains($0.homeKey) }
        }
        var keys = Set<String>(minimumCapacity: installed.count)
        for app in installed { keys.insert(app.homeKey) }
        return installed + library.dockApplications.filter { !keys.contains($0.homeKey) }
    }

    private var editCanvas: some View {
        GeometryReader { proxy in
            let metrics = gridMetrics(for: proxy.size.width)
            HomeScrollView { scroller in
                HomeEditCanvas(
                    dock: library.snapshot.dockVisible ? library.dockApplications.map(current) : nil,
                    items: mainItems,
                    reorderable: Set(library.snapshot.configuration.installedApps.map(\.appId)
                        + library.snapshot.configuration.folders.map { HomeLibrary.folderKey($0.id) }),
                    dockCapacity: 4,
                    metrics: metrics,
                    viewportHeight: proxy.size.height,
                    scroller: scroller,
                    reorderDock: { library.reorder($0, inDock: true) },
                    reorderItems: { library.reorderItems($0) },
                    setPinned: { apps, pinned in
                        let changed = library.setPinned(apps, pinned)
                        if changed { pinChanges += 1 }
                        return changed
                    },
                    remove: { app in
                        withAnimation(Motion.standard(reduceMotion: reduceMotion)) { library.remove(app) }
                        removals += 1
                    },
                    createFolder: { name, keys, anchor in library.createFolder(named: name, with: keys, at: anchor) },
                    addToFolder: { library.addToFolder($0, keys: $1) },
                    dissolveFolder: { library.dissolveFolder($0.id) },
                    openFolder: { openFolder = HomeFolderSelection(id: $0.id) })
                .padding(.horizontal, HomeGridMetrics.margin)
                .padding(.vertical)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
                // Tapping blank space leaves editing, as on the system home screen.
                .background(Color.clear.contentShape(Rectangle()).onTapGesture {
                    withAnimation(Motion.fade) { editing = false }
                })
                .animation(Motion.standard(reduceMotion: reduceMotion), value: layoutKey)
            }
            .accessibilityIdentifier("home.edit.canvas")
        }
    }

    private func gridMetrics(for containerWidth: CGFloat) -> HomeGridMetrics {
        HomeGridMetrics(width: containerWidth > 0 ? containerWidth - 2 * HomeGridMetrics.margin : 370, sizeClass: sizeClass)
    }

    private func current(_ app: CloudApplication) -> CloudApplication {
        app.refreshingPublicMetadata(with: catalog.application(id: app.id))
    }

    private func refreshCatalog() async {
        await catalog.load()
        library.updateCatalog(catalog.applications,
            markingMissingPublicAppsUnavailable: catalog.error == nil && catalog.successfulLoadID != nil)
    }

    /// Pull-to-refresh is the retry for a failed catalog load and a failed sync.
    /// State updates can replace SwiftUI's refresh action and cancel its task, so
    /// this explicit user request stays alive until the data refresh finishes.
    private func refreshHome() async {
        let identity = accounts.identityGeneration
        await Task { @MainActor in
            guard identity == accounts.identityGeneration, !isRefreshing else { return }
            isRefreshing = true
            defer { isRefreshing = false }
            membershipRefreshTrigger &+= 1
            // A slow public catalog must not block retrying cloud sync.
            async let catalogRefresh: Void = refreshCatalog()
            await sync.recheck()
            await catalogRefresh
        }.value
    }

    /// Catalog and sync notices share a tight stack so a network failure does not
    /// push the grids down by two multi-line cards.
    @ViewBuilder private var statusNotices: some View {
        if showsCatalogNotice || showsSyncNotice {
            VStack(alignment: .leading, spacing: 8) {
                if showsCatalogNotice { catalogStatus }
                if showsSyncNotice { syncStatus }
            }
        }
    }

    private var showsCatalogLoadingRow: Bool {
        catalog.isLoading && library.hasUnavailableHomeApp
    }

    /// Suppressed while the unavailable-app loading row is standing in for the same failure.
    private var catalogFailure: ServiceFailure? {
        guard !showsCatalogLoadingRow else { return nil }
        return catalog.failure
    }

    private var combinesOfflineFailures: Bool {
        guard catalogFailure?.isOffline == true,
              sync.isActive, case .failed(let failure) = sync.phase else { return false }
        return failure.isOffline
    }

    private var showsCatalogNotice: Bool {
        catalogFailure != nil && !combinesOfflineFailures
    }

    private var showsSyncNotice: Bool {
        guard sync.isActive else { return false }
        switch sync.phase {
        case .failed, .conflict:
            return true
        case .idle:
            return library.snapshot.base == nil && !library.snapshot.autoSyncEnabled
        case .syncing:
            return false
        }
    }

    @ViewBuilder private var catalogStatus: some View {
        if let failure = catalogFailure, !combinesOfflineFailures {
            HomeStatusStrip(
                systemImage: "wifi.exclamationmark",
                message: failure.isOffline ? "应用信息载入失败" : "应用信息载入失败。\(failure.message)",
                accessibilityMessage: "应用信息载入失败。\(failure.message)",
                refresh: refreshFromBanner
            )
        }
    }

    @ViewBuilder private var syncStatus: some View {
        if combinesOfflineFailures {
            HomeStatusStrip(
                systemImage: "wifi.exclamationmark",
                message: "应用信息载入失败，\(sync.message)",
                refresh: refreshFromBanner
            ) {
                syncSettingsLink
            }
        } else if sync.isActive {
            switch sync.phase {
            case .failed:
                HomeStatusStrip(
                    systemImage: "exclamationmark.icloud",
                    message: sync.message,
                    refresh: refreshFromBanner
                ) {
                    syncSettingsLink
                }
            case .conflict:
                NavigationLink { HomeSyncSettingsView() } label: {
                    HomeStatusStrip(
                        systemImage: "exclamationmark.icloud",
                        message: sync.message,
                        accessibilityMessage: "\(sync.message)。查看并选择要保留的版本。",
                        stacksActions: true
                    ) {
                        Text("查看并选择要保留的版本")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.sync.conflict")
            case .idle where library.snapshot.base == nil && !library.snapshot.autoSyncEnabled:
                HomeStatusStrip(systemImage: "icloud", message: "尚未同步，此设备尚未读取云端云居。", stacksActions: true) {
                    syncStartButton
                }
            default:
                EmptyView()
            }
        }
    }

    private var refreshFromBanner: () -> Void {
        { Task { await refreshHome() } }
    }

    private var syncStartButton: some View {
        Button("立即同步") { Task { await sync.synchronize() } }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("home.sync.start")
    }

    private var syncSettingsLink: some View {
        NavigationLink { HomeSyncSettingsView() } label: { Text("云居同步") }
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var runningApplicationsLink: some View {
        if !runtime.applications.isEmpty {
            NavigationLink { RunningApplicationsView() } label: {
                Label("正在运行（\(runtime.applications.count)）", systemImage: "square.stack")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.running")
        }
    }

    @ViewBuilder private func homeSections(metrics: HomeGridMetrics) -> some View {
        // Accessibility text uses a List. Each notice has to be its own row so
        // the conflict link stays a real navigation row; the regular home groups
        // them tightly inside the scroll view.
        if dynamicTypeSize.isAccessibilitySize {
            catalogStatus
            syncStatus
            runningApplicationsLink
            HomeContextualTipsView().equatable()
            applicationsGrid(metrics: metrics)
        } else {
            statusNotices
                .animation(Motion.fade, value: showsSyncNotice)
            runningApplicationsLink
                .animation(Motion.fade, value: runtime.applications.count)
            HomeContextualTipsView().equatable()
            applicationsGrid(metrics: metrics)
                .animation(Motion.standard(reduceMotion: reduceMotion), value: layoutKey)
        }
    }

    private func applicationsGrid(metrics: HomeGridMetrics) -> some View {
        let dock = (library.snapshot.dockVisible && !library.snapshot.configuration.dockApps.isEmpty)
            ? library.dockApplications.map(current) : []
        let recent = (showRecent && library.snapshot.configuration.installedApps.count > 4)
            ? library.recentApplications(limit: 4).map(current) : []
        return HomeApplicationsGrid(
            dockApplications: dock,
            recentApplications: recent,
            mainItems: mainItems,
            metrics: metrics,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            installedIDs: library.installedIDs,
            installedKeys: library.installedKeys,
            pinnedKeys: library.pinnedKeys,
            dockFull: library.snapshot.configuration.dockApps.count >= 4,
            folders: library.snapshot.configuration.folders,
            folderByAppKey: library.folderByAppKey,
            runningAppIDs: Set(runtime.applications.map(\.id)),
            reduceMotion: reduceMotion,
            layoutKey: layoutKey,
            openApp: { runtime.open($0, catalog: catalog, library: library) },
            enterEditing: enterEditing,
            setPinned: { app, pinned in library.setPinned(app, pinned); pinChanges += 1 },
            removeApp: { library.remove($0); removals += 1 },
            openFolder: { openFolder = HomeFolderSelection(id: $0) },
            removeFromFolder: { key in withAnimation(Motion.fade) { library.removeFromFolder(key) } },
            addToFolder: { id, key in withAnimation(Motion.fade) { library.addToFolder(id, keys: [key]) } },
            createFolder: { app in
                withAnimation(Motion.fade) {
                    _ = library.createFolder(named: HomeGridItem.suggestedFolderName(for: [app]), with: [app.homeKey], at: app.homeKey)
                }
            },
            dissolveFolder: { id in withAnimation(Motion.fade) { library.dissolveFolder(id) } },
            endRuntime: { runtime.end($0) }
        )
        .equatable()
    }

    /// 我的应用 with folders collapsed into folder cells.
    private var mainItems: [HomeGridItem] {
        HomeGridItem.items(mainApplications.map(current), folders: library.snapshot.configuration.folders)
    }
}

private struct HomeAssistantToolbarButton: View {
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var wallet: WalletStore
    @EnvironmentObject private var assistantRollout: AssistantRolloutStore
    private var showsAssistant: Bool {
        let user = accounts.user?.isUsable == true ? accounts.user?.id : nil
        return assistantRollout.rollout.admits(userID: user, isMember: wallet.snapshot?.membership.isActive)
    }

    var body: some View {
        Group {
            if showsAssistant {
                NavigationLink { AssistantView() } label: { Label("AI 助手", systemImage: "sparkles").labelStyle(.iconOnly) }
                    .accessibilityIdentifier("home.assistant")
            }
        }
    }
}

private struct HomeMembershipRefresh: View {
    let refreshTrigger: Int
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var wallet: WalletStore
    @EnvironmentObject private var assistantRollout: AssistantRolloutStore
    @Environment(\.scenePhase) private var scenePhase

    private func loadMembership(force: Bool = false) async {
        guard assistantRollout.rollout.audience == .members, accounts.user?.isUsable == true, !wallet.isLoading else { return }
        if !force, wallet.snapshot != nil, let checked = wallet.checkedAt, Date().timeIntervalSince(checked) < 10 * 60 { return }
        await wallet.refreshAccount()
    }

    var body: some View {
        Color.clear.allowsHitTesting(false)
        // Read membership once per identity, and again when it is unknown or stale on returning to the app.
        .task(id: "\(accounts.identityGeneration)|\(assistantRollout.rollout.audience.rawValue)") {
            await loadMembership()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await loadMembership() }
            }
        }
        .onChange(of: refreshTrigger) { _ in
            Task { await loadMembership(force: true) }
        }
    }
}

private struct HomeApplicationsGrid: View, Equatable {
    let dockApplications: [CloudApplication]
    let recentApplications: [CloudApplication]
    let mainItems: [HomeGridItem]
    let metrics: HomeGridMetrics
    let isAccessibilitySize: Bool
    let installedIDs: Set<String>
    let installedKeys: Set<String>
    let pinnedKeys: Set<String>
    let dockFull: Bool
    let folders: [HomeFolder]
    let folderByAppKey: [String: HomeFolder]
    let runningAppIDs: Set<String>
    let reduceMotion: Bool
    let layoutKey: [String]
    let openApp: (CloudApplication) -> Void
    let enterEditing: () -> Void
    let setPinned: (CloudApplication, Bool) -> Void
    let removeApp: (CloudApplication) -> Void
    let openFolder: (String) -> Void
    let removeFromFolder: (String) -> Void
    let addToFolder: (String, String) -> Void
    let createFolder: (CloudApplication) -> Void
    let dissolveFolder: (String) -> Void
    let endRuntime: (CloudApplication) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dockApplications == rhs.dockApplications
            && lhs.recentApplications == rhs.recentApplications
            && lhs.mainItems == rhs.mainItems
            && lhs.metrics == rhs.metrics
            && lhs.isAccessibilitySize == rhs.isAccessibilitySize
            && lhs.installedIDs == rhs.installedIDs
            && lhs.installedKeys == rhs.installedKeys
            && lhs.pinnedKeys == rhs.pinnedKeys
            && lhs.dockFull == rhs.dockFull
            && lhs.folders == rhs.folders
            && lhs.runningAppIDs == rhs.runningAppIDs
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.layoutKey == rhs.layoutKey
    }

    private func contains(_ app: CloudApplication) -> Bool {
        installedIDs.contains(app.id) || installedKeys.contains(app.homeKey)
    }

    private func isPinned(_ app: CloudApplication) -> Bool {
        pinnedKeys.contains(app.homeKey)
    }

    var body: some View {
        // The dock leads, as a pinned shelf under the title; edit mode keeps
        // the same order so it doesn't move when jiggling starts.
        if !dockApplications.isEmpty {
            if isAccessibilitySize {
                section("常用应用", applications: dockApplications)
            } else {
                dock(dockApplications)
            }
        }
        if !recentApplications.isEmpty {
            section("最近使用", applications: recentApplications)
        }
        if !mainItems.isEmpty {
            mainSection(mainItems)
        }
    }

    @ViewBuilder private func mainSection(_ items: [HomeGridItem]) -> some View {
        if isAccessibilitySize {
            Section("我的应用") {
                ForEach(items) { item in
                    switch item {
                    case .app(let app): applicationButton(app)
                    case .folder(let folder, let apps): folderButton(folder, apps: apps)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("我的应用").font(.headline).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: metrics.gridItems, spacing: HomeGridMetrics.rowSpacing) {
                    ForEach(items) { item in
                        Group {
                            switch item {
                            case .app(let app): applicationButton(app)
                            case .folder(let folder, let apps): folderButton(folder, apps: apps)
                            }
                        }
                        .transition(Motion.appear(reduceMotion: reduceMotion))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private func folderButton(_ folder: HomeFolder, apps: [CloudApplication]) -> some View {
        Button { openFolder(folder.id) } label: {
            if isAccessibilitySize {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder.name).font(.headline).foregroundStyle(.primary)
                        Text("\(apps.count) 个应用").font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "folder") }
            } else {
                HomeAppGlyph(name: folder.name, labelWidth: metrics.labelWidth) { HomeFolderIcon(apps: apps) }
                    .contentShape(Rectangle())
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .modifier(HomeButtonStyle(grid: !isAccessibilitySize))
        .accessibilityLabel("\(folder.name)，文件夹，\(apps.count) 个应用")
        .accessibilityIdentifier("home.folder.\(folder.id)")
        .contextMenu {
            Button { openFolder(folder.id) } label: { Label("打开", systemImage: "folder") }
            if !isAccessibilitySize {
                Button(action: enterEditing) { Label("编辑云居", systemImage: "apps.iphone") }
            }
            Button(role: .destructive) { dissolveFolder(folder.id) } label: {
                Label("解散文件夹", systemImage: "folder.badge.minus")
            }
        }
    }

    /// Non-drag way into folders (and the VoiceOver one): pick a folder, or
    /// start a new one named after the app's category.
    @ViewBuilder private func folderMenu(_ app: CloudApplication) -> some View {
        if let folder = folderByAppKey[app.homeKey] {
            Button { removeFromFolder(app.homeKey) } label: {
                Label("移出“\(folder.name)”", systemImage: "arrow.up.forward.square")
            }
        } else if contains(app) && !isPinned(app) {
            Menu {
                ForEach(folders) { folder in
                    Button(folder.name) { addToFolder(folder.id, app.homeKey) }
                }
                Button { createFolder(app) } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
            } label: { Label("移入文件夹", systemImage: "folder") }
        }
    }

    @ViewBuilder private func section(_ title: String, applications: [CloudApplication]) -> some View {
        if isAccessibilitySize {
            Section(title) {
                ForEach(applications, id: \.homeKey) { app in
                    applicationButton(app)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: metrics.gridItems, spacing: HomeGridMetrics.rowSpacing) {
                    ForEach(applications, id: \.homeKey) { app in
                        applicationButton(app).transition(Motion.appear(reduceMotion: reduceMotion))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    /// 常用应用 as a Home Screen dock: no visible title or names, one row of up
    /// to four icons. VoiceOver keeps the section name and every app name.
    private func dock(_ applications: [CloudApplication]) -> some View {
        HomeDockPlatter {
            HomeDockRow(items: applications.map(HomeDockItem.init), metrics: metrics) { item in
                applicationButton(item.app, showsName: false).transition(Motion.appear(reduceMotion: reduceMotion))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("常用应用")
        .accessibilityIdentifier("home.dock")
    }

    private func applicationButton(_ app: CloudApplication, showsName: Bool = true) -> some View {
        let isInHome = contains(app)
        let pinned = isPinned(app)
        return Button { openApp(app) } label: {
            if isAccessibilitySize {
                ApplicationRow(application: app).foregroundStyle(.primary)
            } else {
                HomeAppGlyph(name: app.name, showsName: showsName, labelWidth: metrics.labelWidth, isUnavailable: app.isUnavailable == true) {
                    ApplicationIcon(application: app, size: HomeGridMetrics.iconSize)
                }
                .contentShape(Rectangle())
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .modifier(HomeButtonStyle(grid: !isAccessibilitySize))
        .accessibilityLabel("打开\(app.name)")
        .accessibilityValue(app.accessLabel ?? "")
        .contextMenu {
            if isInHome && !isAccessibilitySize {
                Button(action: enterEditing) { Label("编辑云居", systemImage: "apps.iphone") }
            }
            NavigationLink(value: app) { Label("应用详情", systemImage: "info.circle") }
            if isInHome {
                Button { setPinned(app, !pinned) } label: {
                    Label(pinned ? "取消常用" : "设为常用", systemImage: pinned ? "pin.slash" : "pin")
                }
                .disabled(!pinned && dockFull)
                folderMenu(app)
                Button(role: .destructive) { removeApp(app) } label: { Label("从云居移除", systemImage: "minus.circle") }
            }
            if runningAppIDs.contains(app.id) {
                Button(role: .destructive) { endRuntime(app) } label: { Label("结束运行", systemImage: "xmark.circle") }
            }
        }
    }
}

/// Grid icons get the springboard press; list rows keep the system highlight.
private struct HomeButtonStyle: ViewModifier {
    let grid: Bool
    func body(content: Content) -> some View {
        if grid { content.buttonStyle(PressableButtonStyle()) } else { content.buttonStyle(.plain) }
    }
}

private struct HomeOptionsView<Actions: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let actions: (DismissAction) -> Actions

    var body: some View {
        List { actions(dismiss) }
            .navigationTitle("云居选项")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RunningApplicationsView: View {
    @State private var confirmClose = false
    @EnvironmentObject private var runtime: NativeWebRuntime
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var library: HomeLibrary

    var body: some View {
        List {
            if runtime.applications.isEmpty {
                ContentStateView(title: "还没有运行中的应用", systemImage: "square.stack",
                                 message: "打开云居或工坊里的应用后，可在这里恢复或结束会话。")
                    .accessibilityIdentifier("home.running.empty")
            }
            ForEach(runtime.applications) { app in
                Button { runtime.open(app, catalog: catalog, library: library) } label: {
                    HStack {
                        if let image = runtime.thumbnail(for: app) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 54, height: 76, alignment: .top)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .accessibilityHidden(true)
                        }
                        ApplicationRow(application: app).foregroundStyle(.primary)
                    }
                }
                .accessibilityIdentifier("home.running.application.\(app.id)")
                .swipeActions {
                    Button("结束", role: .destructive) { runtime.end(app) }
                }
            }
        }
        .accessibilityIdentifier("home.running.list")
        .navigationTitle("正在运行")
        .onAppear { ContextualTipsCoordinator.markRunningListOpened() }
        .toolbar {
            if !runtime.applications.isEmpty {
                Button("全部关闭") { confirmClose = true }
            }
        }
        .confirmationDialog("未保存的内容可能丢失", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("全部关闭", role: .destructive) { runtime.applications.forEach { runtime.end($0) } }
        }
    }
}

/// One status row. A settings link can sit beside or under the message.
/// Pull-to-refresh retries a failed load; the message exposes that as a VoiceOver action.
private struct HomeStatusStrip<Actions: View>: View {
    let systemImage: String
    let message: String
    var accessibilityMessage: String?
    var stacksActions = false
    var refresh: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // The list row, or the empty home's own padding, is the container.
            row.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            row
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder private var row: some View {
        if Actions.self == EmptyView.self {
            messageLabel
        } else if dynamicTypeSize.isAccessibilitySize || stacksActions {
            VStack(alignment: .leading, spacing: 4) {
                messageLabel
                actions()
            }
        } else {
            HStack(alignment: .center, spacing: 8) {
                messageLabel
                actions()
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
        }
    }

    private var messageLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            messageText
        }
    }

    private var baseText: some View {
        Text(visibleMessage)
            .font(.subheadline)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(accessibilityMessage ?? message)
    }

    private var visibleMessage: String {
        guard refresh != nil else { return message }
        return message + (message.hasSuffix("。") ? "" : "。") + "下拉可重试"
    }

    @ViewBuilder private var messageText: some View {
        if let refresh {
            baseText
                .accessibilityHint("下拉可重试")
                .accessibilityAction(named: Text("刷新"), refresh)
        } else {
            baseText
        }
    }
}

extension HomeStatusStrip where Actions == EmptyView {
    init(systemImage: String, message: String, accessibilityMessage: String? = nil, stacksActions: Bool = false, refresh: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.message = message
        self.accessibilityMessage = accessibilityMessage
        self.stacksActions = stacksActions
        self.refresh = refresh
        self.actions = { EmptyView() }
    }
}

struct HomeResults: View {
    @EnvironmentObject private var accounts: AccountStore
    private func remember() { SearchRecents(accounts.user?.id).save(query) }
    @Environment(\.openHomeRoute) private var openRoute
    let query: String
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var games: NativeGameCatalogStore

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = library.snapshot.applications + library.snapshot.dockApplications + library.snapshot.recentApplications
        let apps = Self.results(local: local, catalog: catalog.applications, term: term)
        let authors = Set(catalog.applications.compactMap(\.ownerLogin)).filter {
            $0.localizedStandardContains(term) && DeveloperProfile.normalizedLogin($0) == $0
        }.sorted()
        let matches = games.games.filter { game in
            game.name.localizedStandardContains(term) || game.launchModes.contains { $0.title.localizedStandardContains(term) }
        }
        let features = HomeFeature.allCases.filter { $0 != .search && (term.isEmpty || $0.matches(term)) }
        let room = try? NativeGameRoomIntent(input: term)
        let url = URL(string: term)
        let route = url.flatMap(HomeRoute.parse)
        let destination = url.flatMap(NativeLink.destination)
        let userID = UserLink.identifier(term)
        List {
            if let route {
                Button("打开站内链接") { openRoute(route) }
            } else if let room {
                Button("打开房间 \(room.inviteCode)") { openRoute(.link(room.url)) }
            } else if let destination {
                NavigationLink("打开站内页面") { NativeDestinationView(destination: destination) }
            }
            if let userID, destination == nil {
                Section("用户") {
                    NavigationLink { SocialProfileView(identifier: userID) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("查找用户「\(userID)」")
                                    .foregroundStyle(.primary)
                                Text("查看公开主页、成就与作品")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if !features.isEmpty {
                Section("功能") {
                    ForEach(features) { value in
                        Button { remember(); openRoute(.feature(value)) } label: {
                            Label(value.label.title, systemImage: value.label.icon)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("home.search." + value.rawValue)
                    }
                }
            }
            if !matches.isEmpty {
                Section("游戏") {
                    ForEach(matches) { game in
                        Menu(game.name) {
                            ForEach(game.availableModes) { mode in
                                Button(mode.title) { remember(); launch(game, mode) }
                            }
                        }.disabled(game.availableModes.isEmpty)
                    }
                }
            }
            ForEach(apps) { app in
                NavigationLink { ApplicationDetailView(application: app).onAppear { remember() } } label: { ApplicationRow(application: app) }
            }
            if !authors.isEmpty {
                Section("开发者") {
                    ForEach(authors, id: \.self) { login in
                        NavigationLink(login) { DeveloperApplicationsView(login: login) }
                    }
                }
            }
            if features.isEmpty && userID == nil && room == nil && route == nil && destination == nil && matches.isEmpty && authors.isEmpty && apps.isEmpty { Text("没有找到匹配内容") }
        }
    }

    @Environment(\.homeGameLaunch) private var launch

    static func results(local: [CloudApplication], catalog: [CloudApplication], term: String) -> [CloudApplication] {
        var seen = Set<String>()
        return (local + catalog).filter { $0.matches(term) && seen.insert($0.id).inserted }
    }
}

private struct HomeGameLaunch: EnvironmentKey {
    static let defaultValue: (NativeGame, NativeGameMode) -> Void = { _, _ in }
}

extension EnvironmentValues {
    var homeGameLaunch: (NativeGame, NativeGameMode) -> Void {
        get { self[HomeGameLaunch.self] }
        set { self[HomeGameLaunch.self] = newValue }
    }
}

struct SearchRecents {
    let defaults: UserDefaults
    private let key: String
    init(_ uid: String?, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "home.recentSearch." + (uid.map { "user." + $0 } ?? "guest")
    }
    var items: [String] { defaults.stringArray(forKey: key) ?? [] }
    func clear() { defaults.removeObject(forKey: key) }
    func save(_ input: String) {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(term.count), (try? NativeGameRoomIntent(input: term)) == nil,
              term.allSatisfy({ $0.isLetter || $0 == " " }) else { return }
        defaults.set(Array(([term] + items.filter { $0.caseInsensitiveCompare(term) != .orderedSame }).prefix(8)), forKey: key)
    }
}

struct HomeSearchSuggestions: ViewModifier {
    @Binding var query: String
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.openHomeRoute) private var openRoute
    @State private var recent: [String] = []
    private var store: SearchRecents { SearchRecents(accounts.user?.id) }

    func body(content: Content) -> some View {
        content.searchSuggestions {
            if query.isEmpty {
                if !recent.isEmpty {
                    Section("最近搜索") {
                        ForEach(recent, id: \.self) { term in
                            Label(term, systemImage: "clock").searchCompletion(term)
                        }
                        Button("清空最近搜索") { store.clear(); recent = [] }
                    }
                }
                Section("快捷功能") {
                    ForEach([HomeFeature.scan, .friends, .join, .create]) { feature in
                        Button { openRoute(.feature(feature)) } label: {
                            Label(feature.label.title, systemImage: feature.label.icon)
                        }
                    }
                }
            }
        }
        .onSubmit(of: .search) { store.save(query); recent = store.items }
        .task(id: accounts.identityGeneration) { recent = store.items }
        .onChange(of: query) { if $0.isEmpty { recent = store.items } }
    }
}
