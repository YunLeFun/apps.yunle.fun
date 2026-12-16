import SwiftUI

struct CatalogView: View {
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var category = "全部"
    @State private var officialOnly = false
    @State private var sortOption = CatalogSortOption.recommended
    @State private var showScanner = false
    @State private var isRefreshing = false
    @State private var webBuildAccess: AccountRequestBoundary?
    @StateObject private var discovery = WorkshopDiscoveryStore()
    @State private var returningShortcut: Shortcut?
    @AccessibilityFocusState(for: .voiceOver) private var focusedShortcut: Shortcut?
    private enum Shortcut: Hashable { case assistant, webBuild, applications, workshops, lookup }

    private enum CatalogSortOption: String, CaseIterable, Identifiable {
        case recommended = "推荐排序"
        case name = "按名称"
        var id: Self { self }
    }

    private var hasActiveFilters: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || category != "全部" || officialOnly || sortOption != .recommended
    }

    private var isBrowsing: Bool { !hasActiveFilters }

    private var applicationsMatchingQuery: [CloudApplication] {
        catalog.applications.filter {
            (!officialOnly || $0.isOfficial == true) && $0.matches(query)
        }
    }

    private var filtered: [CloudApplication] {
        let matched = applicationsMatchingQuery.filter { category == "全部" || $0.browseCategory == category }
        switch sortOption {
        case .recommended:
            return matched
        case .name:
            return matched.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private var categoryOptions: [FilterChipOption<String>] {
        let pool = applicationsMatchingQuery
        return catalog.categories.compactMap { name in
            let count = name == "全部" ? pool.count : pool.filter { $0.browseCategory == name }.count
            guard name == "全部" || name == category || count > 0 else { return nil }
            return FilterChipOption(
                id: name,
                title: name,
                systemImage: name == "全部" ? "square.grid.2x2" : nil,
                count: count,
                accessibilityID: "catalog.filter.\(name)"
            )
        }
    }

    var body: some View {
        content
        .loadingOverlay(catalog.isLoading && catalog.applications.isEmpty && !isRefreshing, label: "正在载入工坊")
        .navigationTitle("工坊")
        .onAppear {
            if let returningShortcut { focusedShortcut = returningShortcut; self.returningShortcut = nil }
        }
        .fullScreenCover(isPresented: $showScanner) { QRScannerView(purpose: .workshop) }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(dynamicTypeSize.isAccessibilitySize ? "搜索应用" : "搜索应用、用途或作者"))
        .task { await discovery.loadIfNeeded() }
        .task(id: accounts.identityGeneration) { await checkWebBuildAccess() }
        .refreshable {
            isRefreshing = true
            defer { isRefreshing = false }
            async let recommendations: Void = discovery.load()
            async let webBuild: Void = checkWebBuildAccess()
            await catalog.refreshWithIcons()
            _ = await (recommendations, webBuild)
        }
        .animation(Motion.standard(reduceMotion: reduceMotion), value: category)
        .haptic(.selection, trigger: category)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showScanner = true } label: { Label("扫描工坊二维码", systemImage: "qrcode.viewfinder") }
                    .accessibilityIdentifier("catalog.scan")
            }
        }
    }

    private var content: some View {
        List {
            if !catalog.applications.isEmpty {
                Section {
                    FilterChipBar(options: categoryOptions, selection: $category, accessibilityIdentifierPrefix: "catalog.filter")
                        .accessibilityIdentifier("catalog.filter")
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if isBrowsing {
                Section {
                    shortcut("AI 找应用", systemImage: "sparkles", entry: .assistant) { AssistantView() }
                        .accessibilityIdentifier("catalog.assistant")
                    if accounts.user?.isUsable == true, webBuildAccess?.generation == accounts.identityGeneration {
                        shortcut("AI 制作网页", systemImage: "sparkle.magnifyingglass", entry: .webBuild) { WebBuildView() }
                            .accessibilityIdentifier("catalog.webBuild")
                    }
                }
            }
            CatalogStatusView()
            if isBrowsing {
                WorkshopDiscoverySections(applications: catalog.applications, payload: discovery.payload)
            }
            if catalog.isLoading && catalog.applications.isEmpty {
                EmptyView()
            } else if let error = catalog.error, catalog.applications.isEmpty {
                ContentStateView(title: "暂时无法连接工坊", systemImage: "wifi.exclamationmark", message: error,
                                 actionTitle: "重试", action: { Task { await catalog.refreshWithIcons() } })
            } else if filtered.isEmpty {
                ContentStateView(title: query.isEmpty ? "还没有应用" : "没有找到相关应用", systemImage: "magnifyingglass",
                                 message: query.isEmpty ? "稍后再来看看。" : "试试其他关键词或筛选条件。",
                                 actionTitle: hasActiveFilters ? "显示全部" : nil,
                                 action: hasActiveFilters ? resetFilters : nil)
            } else {
                Section {
                    ForEach(filtered) { app in
                        NavigationLink(value: app) { ApplicationRow(application: app) }
                            .accessibilityIdentifier("catalog.application.\(app.id)")
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text(category == "全部" ? "全部应用 · \(filtered.count)" : "\(category) · \(filtered.count)")
                            .foregroundStyle(Color.primary)
                            .numericTransition(Double(filtered.count))
                        Spacer(minLength: 4)
                        Menu {
                            Toggle("仅看云乐坊出品", isOn: $officialOnly)
                            Divider()
                            Picker("排序", selection: $sortOption) {
                                ForEach(CatalogSortOption.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: (officialOnly || sortOption != .recommended) ? "line.3.horizontal.decrease.circle.fill" : "arrow.up.arrow.down")
                                    .font(.caption2.weight(.semibold))
                                Text(officialOnly ? "出品" : (sortOption == .recommended ? "筛选" : sortOption.rawValue))
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .foregroundStyle((officialOnly || sortOption != .recommended) ? Color.white : Color.primary)
                            .background((officialOnly || sortOption != .recommended) ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                        .textCase(nil)
                        .accessibilityIdentifier("catalog.sort")

                        if hasActiveFilters {
                            Button("显示全部", action: resetFilters)
                                .font(.caption.weight(.medium))
                                .textCase(nil)
                                .accessibilityIdentifier("catalog.filter.clear")
                        }
                    }
                }
            }
            if isBrowsing {
                Section("个人工坊与创作") {
                    shortcut("我的应用", systemImage: "square.and.pencil", entry: .applications) { MyApplicationsView() }
                    shortcut("个人工坊", systemImage: "person.2", entry: .workshops) { MyWorkshopsView() }
                    shortcut("打开个人工坊", systemImage: "number", entry: .lookup) { WorkshopLookupView() }
                }
            }
        }
    }

    private func resetFilters() {
        query = ""
        category = "全部"
        officialOnly = false
        sortOption = .recommended
    }

    private func checkWebBuildAccess() async {
        let boundary = await WebBuildService().availableBoundary(for: accounts)
        guard !Task.isCancelled else { return }
        webBuildAccess = boundary
    }

    private func shortcut<Destination: View>(_ title: String, systemImage: String, entry: Shortcut,
                                             @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination().onAppear { returningShortcut = entry; focusedShortcut = nil } } label: {
            shortcutLabel(title, systemImage: systemImage)
        }
        .accessibilityFocused($focusedShortcut, equals: entry)
    }

    @ViewBuilder private func shortcutLabel(_ title: String, systemImage: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(title).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
        } else {
            Label {
                Text(title).font(.body).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: systemImage).font(.body).accessibilityHidden(true)
            }
        }
    }
}
