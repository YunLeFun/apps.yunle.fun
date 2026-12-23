import SwiftUI

struct NativeGameRoomInvitationView: View {
    let invitation: NativeGameRoomInvitation
    let join: () -> Void

    var body: some View {
        ScrollView {
            RoomInviteCard(gameName: invitation.gameName, inviterName: invitation.inviterName, join: join)
            .padding(16)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(16)
        }
        .navigationTitle("游戏邀请")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GamesView: View {
    @ObservedObject var store: NativeGameCatalogStore
    @ObservedObject var history: NativeGameHistoryStore
    let open: (NativeGame, NativeGameMode) -> Void
    let resume: (RuntimeSessionRecovery) -> Void
    let endSession: (RuntimeSessionRecovery) -> Void
    let runningSessions: [NativeGameContinuation]
    let onRoom: (NativeGameRoomIntent) -> Void
    @ObservedObject var rooms: NativeGameRoomStore
    @State private var endingSession: NativeGameContinuation?
    var fallback: ((NativeGame) -> Void)? = nil
    var prepareResources: ((NativeGame) -> Void)? = nil
    var openChaosParty: ((NativeGame) -> Void)? = nil
    var startLanHost: ((NativeGame) -> Void)? = nil
    var createRoom: ((String?) -> Void)? = nil
    @EnvironmentObject private var gameResources: NativeGameResourceCache
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var filter = GameFilter.all
    @State private var playerFilter = PlayerCountFilter.any
    @State private var sortOption = GameSortOption.recommended
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var featuredTransition
    @State private var detailGame: NativeGame?
    @State private var openedFromFeatured = false
    @State private var sharingRoom: RoomShareRequest?
    @State private var joinSheet: JoinSheet?
    @State private var pendingRoom: NativeGameRoomIntent?
    @State private var pendingRoomIdentity: UUID?
    @State private var pendingCreation: UUID?
    @StateObject private var recentRooms = NativeRecentRoomStore()

    private struct JoinSheet: Identifiable { let id = UUID(); let identity: UUID; var publicRooms = false }
    private struct RoomShareRequest: Identifiable, Equatable {
        let id = UUID()
        let room: NativeGameRoomIntent
        let gameName: String?
        let isContinuationRoom: Bool
    }
    enum GameFilter: String, CaseIterable, Identifiable {
        case all = "全部", solo = "单人", local = "同屏", online = "联机", board = "棋类", party = "派对", arcade = "街机"
        var id: Self { self }
        var systemImage: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .solo: return "person"
            case .local: return "person.2"
            case .online: return "globe"
            case .board: return "checkerboard.rectangle"
            case .party: return "sparkles"
            case .arcade: return "gamecontroller"
            }
        }
        func matches(_ game: NativeGame) -> Bool {
            switch self {
            case .all: return true
            case .solo:
                return game.launchModes.contains { ["computer", "tutorial", "pve"].contains($0.id) }
                    || game.players?.min == 1
            case .local:
                return game.launchModes.contains { $0.id == "local" }
                    && (game.players?.max ?? 1) > 1
                    && !game.launchModes.contains { $0.id == "local" && ($0.title.contains("单人") || $0.title.contains("练习")) }
            case .online: return game.launchModes.contains { $0.id == "online" }
            case .board: return game.type == "board"
            case .party: return game.type == "party"
            case .arcade: return game.type == "arcade"
            }
        }
    }

    enum PlayerCountFilter: String, CaseIterable, Identifiable {
        case any = "不限人数"
        case one = "1 人"
        case two = "2 人"
        case threeToFour = "3–4 人"
        case fivePlus = "5+ 人"
        var id: Self { self }
        var shortTitle: String {
            self == .any ? "人数" : rawValue
        }
        func matches(_ game: NativeGame) -> Bool {
            guard let players = game.players else { return self == .any }
            switch self {
            case .any: return true
            case .one: return players.min <= 1 && players.max >= 1
            case .two: return players.min <= 2 && players.max >= 2
            case .threeToFour: return players.min <= 4 && players.max >= 3
            case .fivePlus: return players.max >= 5
            }
        }
    }

    enum GameSortOption: String, CaseIterable, Identifiable {
        case recommended = "推荐排序"
        case name = "按名称"
        case players = "按最多人数"
        var id: Self { self }
    }

    private var hasActiveFilters: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || filter != .all || playerFilter != .any || sortOption != .recommended
    }
    private var isBrowsing: Bool { !hasActiveFilters }
    private var gamesMatchingQuery: [NativeGame] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty && playerFilter == .any { return store.games }
        return store.games.filter { game in
            playerFilter.matches(game) && (term.isEmpty || ([game.name, game.description, game.typeLabel ?? ""] + game.launchModes.map(\.title))
                .contains { $0.localizedStandardContains(term) })
        }
    }
    private func visibleGames(in pool: [NativeGame]) -> [NativeGame] {
        let matched = filter == .all ? pool : pool.filter { filter.matches($0) }
        switch sortOption {
        case .recommended:
            return matched
        case .name:
            return matched.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .players:
            return matched.sorted { lhs, rhs in
                let lMax = lhs.players?.max ?? 1
                let rMax = rhs.players?.max ?? 1
                if lMax != rMax { return lMax > rMax }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }
    private var featuredGames: [NativeGame] {
        let preferredOrder = ["watermelon", "pachinko", "paper-star", "gomoku", "storm-cloud", "flight-chess"]
        let byID = Dictionary(uniqueKeysWithValues: store.games.map { ($0.gameId, $0) })
        return preferredOrder.compactMap { byID[$0] }
    }
    private func filterOptions(in pool: [NativeGame]) -> [FilterChipOption<GameFilter>] {
        return GameFilter.allCases.compactMap { candidate in
            let count = candidate == .all ? pool.count : pool.reduce(0) { $0 + (candidate.matches($1) ? 1 : 0) }
            guard candidate == .all || candidate == filter || count > 0 else { return nil }
            return FilterChipOption(
                id: candidate,
                title: candidate.rawValue,
                systemImage: candidate.systemImage,
                count: count,
                accessibilityID: "games.filter.\(candidate)"
            )
        }
    }
    private var recentGames: [(NativeGameHistoryEntry, NativeGame, NativeGameMode)] {
        history.entries.prefix(6).compactMap { entry in
            guard let game = store.game(id: entry.gameID), let mode = game.mode(id: entry.modeID) else { return nil }
            return (entry, game, mode)
        }
    }

    var body: some View {
        let pool = gamesMatchingQuery
        let results = visibleGames(in: pool)
        List {
            catalogNotice
            if !store.games.isEmpty {
                Section {
                    FilterChipBar(options: filterOptions(in: pool), selection: $filter, accessibilityIdentifierPrefix: "games.filter")
                        .accessibilityIdentifier("games.filter")
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if isBrowsing {
                runningSection
                NativeRecentRoomsSection(
                    store: recentRooms,
                    games: store.games,
                    isDisabled: accounts.isRestoring,
                    onEnter: { intent in onRoom(intent) },
                    onShare: { intent, gameName in
                        sharingRoom = RoomShareRequest(room: intent, gameName: gameName, isContinuationRoom: false)
                    },
                    onRefresh: { Task { await recentRooms.refresh(accounts: accounts, force: true) } }
                )
                roomSection
                publicRoomsSection
                featuredSection
                recentSection
            }
            gamesSection(results)
        }
        .modifier(GameSectionSpacing())
        .animation(reduceMotion ? nil : .default, value: runningSessions.map(\.id))
        .alert(item: $endingSession) { session in
            let name = session.gameID.flatMap { store.game(id: $0)?.name }
            return Alert(
                title: Text(name.map { "结束《\($0)》？" } ?? "结束游戏？"),
                message: Text("未保存的进度可能会丢失。若正在联机，你将断开连接。"),
                primaryButton: .destructive(Text("结束游戏")) { endSession(session.recovery) },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("寻乐")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(dynamicTypeSize.isAccessibilitySize ? "搜索游戏" : "搜索游戏或玩法"))
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                NavigationLink {
                    GameInteractionSettingsView()
                } label: { Label("游戏交互设置", systemImage: "gearshape") }
                .accessibilityIdentifier("games.settings")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { joinSheet = JoinSheet(identity: accounts.identityGeneration) } label: { Label("加入房间", systemImage: "person.2.badge.plus") }
                    .accessibilityIdentifier("games.join-room")
                    .disabled(accounts.isRestoring || accounts.isInitialRestorePending)
            }
        }
        .sheet(item: $detailGame, onDismiss: { openedFromFeatured = false }) { game in
            GameDetailSheet(
                game: game,
                isRestoring: accounts.isRestoring,
                onLaunch: { mode in launchGame(game, mode: mode) },
                fallback: fallback,
                prepareResources: prepareResources,
                openChaosParty: openChaosParty,
                startLanHost: startLanHost,
                isOfflineCached: gameResources.hasOfflineBundle(gameID: game.gameId)
            )
            .zoomDestination(id: game.id, in: featuredTransition, reduceMotion: reduceMotion || !openedFromFeatured)
        }
        .sheet(item: $sharingRoom) { request in
            if accounts.user?.isUsable == true {
                RoomInvitePicker(
                    accounts: accounts,
                    service: RoomInviteService(),
                    room: request.room,
                    gameName: request.gameName
                ) {
                    request.isContinuationRoom ? rooms.continuation : request.room
                }
            } else {
                RoomShareView(room: request.room, gameName: request.gameName)
            }
        }
        .onChange(of: rooms.continuation) {
            if sharingRoom?.isContinuationRoom == true, $0 != sharingRoom?.room {
                sharingRoom = nil
            }
            if $0 != nil {
                Task { await recentRooms.refresh(accounts: accounts, force: true) }
            }
        }
        .sheet(item: $joinSheet, onDismiss: continueRequestedRoom) { sheet in
            if sheet.publicRooms {
                NativePublicRoomsView(games: store.games, onCreate: {
                    guard sheet.identity == accounts.identityGeneration else { return }
                    pendingCreation = sheet.identity
                }) { intent in
                    queueRoom(intent, from: sheet)
                }
            } else {
                GameRoomJoinView { intent in
                    queueRoom(intent, from: sheet)
                }
            }
        }
        .task(id: accounts.identityGeneration) {
            history.activate(accountID: accounts.user?.id)
            recentRooms.activate(accountID: accounts.user?.id)
            await store.load()
            if accounts.user?.isUsable == true {
                await recentRooms.refresh(accounts: accounts)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task {
                    await store.refreshIfNeeded()
                    if accounts.user?.isUsable == true {
                        await recentRooms.refresh(accounts: accounts)
                    }
                }
            }
        }
        .onChange(of: accounts.identityGeneration) { _ in
            sharingRoom = nil
            pendingRoom = nil
            pendingRoomIdentity = nil
            pendingCreation = nil
            joinSheet = nil
        }
        .loadingOverlay(store.isLoading, hasContent: !store.games.isEmpty, label: "正在寻找好玩的游戏") {
            async let catalogRefresh: Void = store.load(force: true)
            if accounts.user?.isUsable == true {
                async let roomsRefresh: Void = recentRooms.refresh(accounts: accounts, force: true)
                _ = await (catalogRefresh, roomsRefresh)
            } else {
                await catalogRefresh
            }
        }
    }

    private var publicRoomsSection: some View {
        Section {
            let layout = dynamicTypeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            Group {
                if #available(iOS 26, *) {
                    GlassEffectContainer(spacing: 8) {
                        layout { roomActions }.buttonStyle(.glass)
                    }
                } else {
                    layout { roomActions }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(.primary)
                }
            }
            .disabled(accounts.isRestoring || accounts.isInitialRestorePending)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder private var roomActions: some View {
        if let createRoom {
            Button { createRoom(nil) } label: {
                roomLabel("创建房间", systemImage: "plus.circle.fill")
            }
            .accessibilityHint("选择游戏，设置公开或私密")
            .accessibilityIdentifier("games.create-room")
        }
        Button { joinSheet = JoinSheet(identity: accounts.identityGeneration, publicRooms: true) } label: {
            roomLabel("公开房间", systemImage: "person.2.fill")
        }
        .accessibilityHint("浏览并加入公开房间")
        .accessibilityIdentifier("games.public-rooms")
    }

    private func roomLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
    }

    private func queueRoom(_ intent: NativeGameRoomIntent, from sheet: JoinSheet) {
        guard sheet.identity == accounts.identityGeneration else { return }
        pendingRoom = intent
        pendingRoomIdentity = sheet.identity
    }

    @ViewBuilder private var catalogNotice: some View {
        if let error = store.error, !store.games.isEmpty {
            Section {
                HStack {
                    Label("游戏列表暂未更新", systemImage: "wifi.exclamationmark").font(.subheadline)
                    Spacer()
                    Button("重试") { Task { await store.load(force: true) } }
                }
                .accessibilityIdentifier("games.catalog-notice")
                .accessibilityHint(error)
            } footer: { Text("可以继续浏览已收录的游戏，进入时会确认玩法是否可用。") }
        }
        if let notice = store.storageNotice { Section { Text(notice).font(.footnote).foregroundStyle(.secondary) } }
    }

    @ViewBuilder private var runningSection: some View {
        if !runningSessions.isEmpty {
            Section("继续游戏") {
                ForEach(runningSessions) { session in
                    Button { resume(session.recovery) } label: {
                        if let id = session.gameID, let game = store.game(id: id) {
                            gameSummary(game, subtitle: "恢复正在运行的游戏", systemImage: "play.circle.fill")
                        } else {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(session.recovery.title).foregroundStyle(.primary)
                                    Text("恢复正在运行的房间或页面").font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "play.circle.fill") }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(accounts.isRestoring)
                    .accessibilityIdentifier("games.resume.\(session.gameID ?? session.id)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("结束游戏") { endingSession = session }
                            .tint(.red)
                            .disabled(accounts.isRestoring)
                    }
                    .contextMenu {
                        Button("继续游戏") { resume(session.recovery) }
                        Button(role: .destructive) { endingSession = session } label: {
                            Label("结束游戏", systemImage: "stop.circle")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var roomSection: some View {
        if let room = rooms.continuation,
           !recentRooms.rooms.contains(where: { $0.inviteCode == room.inviteCode && $0.canRejoin }) {
            let game = rooms.gameID.flatMap { store.game(id: $0) }
            let isRestoring = accounts.isRestoring
            let identity = accounts.identityGeneration
            Section {
                LastRoomRow(
                    room: room,
                    game: game,
                    isRestoring: isRestoring,
                    enter: {
                        guard !accounts.isRestoring, accounts.identityGeneration == identity, rooms.continuation == room else { return }
                        onRoom(room)
                    },
                    share: {
                        guard !accounts.isRestoring, accounts.identityGeneration == identity, rooms.continuation == room else { return }
                        sharingRoom = RoomShareRequest(room: room, gameName: game?.name, isContinuationRoom: true)
                    },
                    remove: {
                        guard !accounts.isRestoring, accounts.identityGeneration == identity, rooms.continuation == room else { return }
                        rooms.clear()
                    }
                )
            }
        }
    }

    private struct LastRoomRow: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        let room: NativeGameRoomIntent
        let game: NativeGame?
        let isRestoring: Bool
        let enter: () -> Void
        let share: () -> Void
        let remove: () -> Void

        private var titleColor: Color {
            isRestoring ? Color(uiColor: .secondaryLabel) : Color.primary
        }

        var body: some View {
            let name = game?.name
            let isSpectator = room.role == .spectator
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        enterButton(name: name, isSpectator: isSpectator)
                        shareButton
                    }
                } else {
                    HStack(spacing: 12) {
                        enterButton(name: name, isSpectator: isSpectator)
                        shareButton
                    }
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("移除记录", role: .destructive, action: remove)
                    .disabled(isRestoring)
            }
        }

        private func enterButton(name: String?, isSpectator: Bool) -> some View {
            Button(action: enter) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            leadingIcon
                            textColumn(name: name, isSpectator: isSpectator)
                        }
                    } else {
                        HStack(spacing: 12) {
                            leadingIcon
                            textColumn(name: name, isSpectator: isSpectator)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isRestoring)
            .accessibilityIdentifier("games.continue-room")
            .accessibilityLabel(roomLabel(name: name, isSpectator: isSpectator))
            .accessibilityHint("进入时会重新确认房间和席位是否仍可用。")
            .contextMenu {
                Button(action: enter) {
                    Label("返回上次房间", systemImage: "arrow.uturn.backward")
                }
                .disabled(isRestoring)
                Button(action: share) {
                    Label("分享房间二维码", systemImage: "qrcode")
                }
                .disabled(isRestoring)
                Button(role: .destructive, action: remove) {
                    Label("移除记录", systemImage: "trash")
                }
                .disabled(isRestoring)
            }
        }

        private var leadingIcon: some View {
            Group {
                if let game {
                    GameArtworkIcon(game: game, size: 44)
                } else {
                    RoundedRectangle(cornerRadius: 44 * 0.22, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(width: 44, height: 44)
                        .overlay {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                        }
                }
            }
            .opacity(isRestoring ? 0.55 : 1)
            .accessibilityHidden(true)
        }

        private func textColumn(name: String?, isSpectator: Bool) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("返回上次房间")
                    .font(.body)
                    .foregroundStyle(titleColor)
                    .fixedSize(horizontal: false, vertical: true)
                subtitle(name: name, isSpectator: isSpectator)
                    .font(.subheadline)
                    .foregroundStyle(isRestoring ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        @ViewBuilder private func subtitle(name: String?, isSpectator: Bool) -> some View {
            let codeText = Text(room.inviteCode).font(.subheadline.monospaced())
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    if let name {
                        if isSpectator { Text("\(name) · 观战") } else { Text(name) }
                    } else if isSpectator {
                        Text("观战")
                    }
                    codeText
                }
            } else if let name {
                if isSpectator {
                    Text("\(name) · \(codeText) · 观战")
                } else {
                    Text("\(name) · \(codeText)")
                }
            } else if isSpectator {
                Text("\(codeText) · 观战")
            } else {
                codeText
            }
        }

        private func roomLabel(name: String?, isSpectator: Bool) -> Text {
            let spelledCode = Text(room.inviteCode).speechSpellsOutCharacters(true)
            if let name {
                return isSpectator
                    ? Text("返回上次房间，\(name)，房间号，\(spelledCode)，观战")
                    : Text("返回上次房间，\(name)，房间号，\(spelledCode)")
            }
            return isSpectator
                ? Text("返回上次房间，房间号，\(spelledCode)，观战")
                : Text("返回上次房间，房间号，\(spelledCode)")
        }

        private var shareButton: some View {
            Button(action: share) {
                if dynamicTypeSize.isAccessibilitySize {
                    Label("分享房间二维码", systemImage: "qrcode")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(titleColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(titleColor)
                        .frame(width: 36, height: 36)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(isRestoring)
            .accessibilityIdentifier("games.share-room")
            .accessibilityLabel("分享房间二维码")
        }
    }

    @ViewBuilder private var recentSection: some View {
        let recentGames = self.recentGames
        if !recentGames.isEmpty {
            Section("最近玩过") {
                ForEach(recentGames, id: \.0.id) { _, game, mode in
                    Button { launchGame(game, mode: mode) } label: { gameSummary(game, subtitle: mode.title, systemImage: "clock") }
                        .buttonStyle(.plain)
                        .disabled(accounts.isRestoring || !game.isPlayable || !mode.available)
                        .accessibilityIdentifier("games.recent.\(game.gameId)")
                }
            }
        }
    }

    @ViewBuilder private var featuredSection: some View {
        let featuredGames = self.featuredGames
        if !featuredGames.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(featuredGames) { game in
                            Button {
                                openedFromFeatured = true
                                detailGame = game
                            } label: {
                                GameFeaturedCard(game: game, showsArt: dynamicTypeSize <= .xLarge)
                                    .modifier(FeaturedCardWidth())
                            }
                            .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                            .zoomSource(id: game.id, in: featuredTransition)
                            .accessibilityIdentifier("games.featured.\(game.gameId)")
                        }
                    }
                    .modifier(FeaturedTargets())
                }
                .modifier(FeaturedPaging())
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text("精选推荐").font(.title2.bold()).foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder private func gamesSection(_ visibleGames: [NativeGame]) -> some View {
        if store.games.isEmpty && store.isLoading {
            EmptyView()
        } else if store.games.isEmpty {
            Section {
                ContentStateView(title: "游戏列表暂不可用", systemImage: "gamecontroller",
                                 message: store.error ?? "稍后刷新，看看新收录的游戏。", actionTitle: "刷新",
                                 action: { Task { await store.load(force: true) } })
            }
        } else if visibleGames.isEmpty {
            Section {
                ContentStateView(title: "没有找到相关游戏", systemImage: "magnifyingglass", message: "试试其他关键词或筛选条件。",
                                 actionTitle: "显示全部", action: resetFilters)
            } header: {
                gamesSectionHeader(count: visibleGames.count)
            }
        } else {
            Section {
                ForEach(visibleGames) { game in compactGameRow(game) }
            } header: {
                gamesSectionHeader(count: visibleGames.count)
            }
        }
    }

    private func gamesSectionHeader(count: Int) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize || hasActiveFilters
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(isBrowsing ? "全部游戏 · \(count)" : "筛选结果 · \(count)")
                .foregroundStyle(Color.primary)
                .numericTransition(Double(count))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            let controls = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            controls {
                Menu {
                    Picker("人数", selection: $playerFilter) {
                        ForEach(PlayerCountFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    headerFilterPill(
                        title: playerFilter.shortTitle,
                        systemImage: "person.2",
                        active: playerFilter != .any
                    )
                }
                .textCase(nil)
                .accessibilityIdentifier("games.player-filter")

                Menu {
                    Picker("排序", selection: $sortOption) {
                        ForEach(GameSortOption.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    headerFilterPill(
                        title: sortOption == .recommended ? "排序" : sortOption.rawValue,
                        systemImage: "arrow.up.arrow.down",
                        active: sortOption != .recommended
                    )
                }
                .textCase(nil)
                .accessibilityIdentifier("games.sort")

                if hasActiveFilters {
                    Button("重置", action: resetFilters)
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                        .accessibilityIdentifier("games.filter.reset")
                }
            }
        }
    }

    private func headerFilterPill(title: String, systemImage: String, active: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage).font(.caption2.weight(.semibold))
            Text(title).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(active ? Color(uiColor: .systemBackground) : Color.primary)
        .background(active ? Color.primary : Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private func resetFilters() {
        query = ""
        filter = .all
        playerFilter = .any
        sortOption = .recommended
    }

    private func compactGameRow(_ game: NativeGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { detailGame = game } label: {
                    HStack(spacing: 12) {
                        GameArtworkIcon(game: game, size: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(game.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(game.description)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            HStack(spacing: 6) {
                                GameMetadataBadges(game: game)
                                if gameResources.hasOfflineBundle(gameID: game.gameId) {
                                    Text("离线可玩")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .foregroundStyle(Color.green)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if game.launchModes.count == 1, let singleMode = game.launchModes.first {
                    compactModeButton(game: game, mode: singleMode, isPrimary: true)
                } else {
                    Button { detailGame = game } label: {
                        Image(systemName: "info.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(game.name)详情")
                }
            }

            if game.launchModes.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if game.gameId == "chaos-athletics" {
                            if let startLanHost {
                                Button { startLanHost(game) } label: {
                                    Text("扫码大屏")
                                        .modifier(GameModePill(isPrimary: true))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableButtonStyle())
                                .disabled(accounts.isRestoring || !game.isPlayable)
                                .accessibilityLabel("\(game.name)，离线局域网扫码大屏")
                                .accessibilityHint("同一 Wi-Fi 或热点下朋友手机扫码即玩，未缓存时引导下载离线包。")
                                .accessibilityIdentifier("games.launch.chaos-athletics.lan-host")
                            }
                            if let openChaosParty {
                                Button { openChaosParty(game) } label: {
                                    Text("同屏派对")
                                        .modifier(GameModePill(isPrimary: false))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableButtonStyle())
                                .disabled(accounts.isRestoring || !game.isPlayable)
                                .accessibilityLabel("\(game.name)，同屏派对")
                                .accessibilityIdentifier("games.launch.chaos-athletics.party")
                            }
                        }
                        ForEach(game.launchModes) { mode in
                            compactModeButton(
                                game: game,
                                mode: mode,
                                isPrimary: game.gameId != "chaos-athletics" && mode.id == game.availableModes.first?.id
                            )
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("games.game.\(game.gameId)")
    }

    private func compactModeButton(game: NativeGame, mode: NativeGameMode, isPrimary: Bool) -> some View {
        Button { launchGame(game, mode: mode) } label: {
            Text(mode.title)
                .modifier(GameModePill(isPrimary: isPrimary))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(accounts.isRestoring || !game.isPlayable || !mode.available)
        .accessibilityLabel("\(game.name)，\(mode.title)")
        .accessibilityHint(mode.available ? (mode.requiresLogin ? "联网玩法，进入时确认登录。" : "直接进入这个玩法。") : "当前客户端暂未提供这个玩法，可在 Play 中查看。")
        .accessibilityIdentifier("games.launch.\(game.gameId).\(mode.id)")
    }

    private func gameSummary(_ game: NativeGame, subtitle: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            GameArtworkIcon(game: game, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(game.name).foregroundStyle(Color.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func continueRequestedRoom() {
        if let identity = pendingCreation {
            pendingCreation = nil
            if identity == accounts.identityGeneration { createRoom?(nil) }
            return
        }
        let intent = pendingRoom
        let identity = pendingRoomIdentity
        pendingRoom = nil
        pendingRoomIdentity = nil
        guard let intent, identity == accounts.identityGeneration else { return }
        onRoom(intent)
    }

    private func launchGame(_ game: NativeGame, mode: NativeGameMode) {
        if mode.id == "online", let createRoom { createRoom(game.gameId) }
        else { open(game, mode) }
    }
}

private struct GameModePill: ViewModifier {
    let isPrimary: Bool
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(enabled ? (isPrimary ? Color.accentColor : Color.primary) : Color.secondary)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

private struct GameSectionSpacing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, *) { content.listSectionSpacing(16) } else { content }
    }
}

private struct FeaturedCardWidth: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.containerRelativeFrame(.horizontal) { width, _ in min(380, width * 0.91) }
        } else {
            content.frame(width: 266)
        }
    }
}

private struct FeaturedTargets: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, *) { content.scrollTargetLayout() } else { content }
    }
}

private struct FeaturedPaging: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, *) { content.scrollTargetBehavior(.viewAligned) } else { content }
    }
}

struct GameInteractionSettingsView: View {
    @EnvironmentObject private var runtime: NativeWebRuntime

    var body: some View {
        Form {
            Section {
                Toggle("双击放大网页", isOn: $runtime.gameInteractionSettings.allowsDoubleTapZoom)
                Toggle("长按选中与预览", isOn: $runtime.gameInteractionSettings.allowsLongPress)
                Toggle("页面边缘回弹", isOn: $runtime.gameInteractionSettings.allowsPageBounce)
            } header: {
                Text("游戏网页手势")
            } footer: {
                Text("设置应用于本机所有寻乐对局。开启后由游戏网页决定是否支持该手势。关闭后仍可正常滚动、双指缩放和编辑输入框。")
            }
        }
        .navigationTitle("游戏交互设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GameRoomJoinView: View {
    let onJoin: (NativeGameRoomIntent) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var scannedRoom: NativeGameRoomIntent?
    @State private var input = ""
    @State private var role = NativeGameRoomIntent.Role.player
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { focused = false; scanning = true } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("扫码加入房间").font(.headline).foregroundStyle(Color.primary)
                                Text("使用相机或从相册识别").font(.subheadline).foregroundStyle(Color.secondary)
                            }
                        } icon: {
                            Image(systemName: "qrcode.viewfinder").font(.title).foregroundStyle(Color.accentColor)
                        }
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("games.scan-room")
                    .fullScreenCover(isPresented: $scanning, onDismiss: {
                        guard let scannedRoom else { return }
                        onJoin(scannedRoom)
                        dismiss()
                    }) {
                        QRScannerView(purpose: .room) { room in
                            scannedRoom = room
                            scanning = false
                        }
                    }
                }
                Section {
                    HStack {
                        TextField("六位房间号或邀请链接", text: $input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focused).submitLabel(.go).onSubmit(join)
                            .accessibilityIdentifier("games.room-input")
                        PasteButton(payloadType: String.self) { values in
                            if let value = values.first { input = value }
                        }
                        .labelStyle(.iconOnly)
                    }
                    .onChange(of: input) { _ in error = nil }
                    Picker("进入方式", selection: $role) {
                        Text("加入对局").tag(NativeGameRoomIntent.Role.player)
                        Text("观战").tag(NativeGameRoomIntent.Role.spectator)
                    }
                    .pickerStyle(.segmented)
                    .disabled(link != nil)
                    .onChange(of: link) { if let link = $0 { role = link.role } }
                } header: { Text("手动加入") }
                  footer: { Text("邀请链接会保留指定的进入方式。联机需要登录。") }
                if let error { Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("games.room-error") } }
                Section {
                    Button(action: join) {
                        Text(role == .spectator ? "进入观战" : "加入房间").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("games.room-submit")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("加入房间").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private var link: NativeGameRoomIntent? {
        guard input.contains("://") else { return nil }
        return try? NativeGameRoomIntent(input: input)
    }

    private func join() {
        do {
            let intent = try NativeGameRoomIntent(input: input, role: role)
            focused = false
            onJoin(intent)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct GameDetailSheet: View {
    let game: NativeGame
    let isRestoring: Bool
    let onLaunch: (NativeGameMode) -> Void
    var fallback: ((NativeGame) -> Void)? = nil
    var prepareResources: ((NativeGame) -> Void)? = nil
    var openChaosParty: ((NativeGame) -> Void)? = nil
    var startLanHost: ((NativeGame) -> Void)? = nil
    var isOfflineCached = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        GameCardHeader(game: game, isBrowsing: true, showsArt: !dynamicTypeSize.isAccessibilitySize)
                        Text(game.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }

                Section("选择玩法") {
                    ForEach(game.launchModes) { mode in
                        Button {
                            dismiss()
                            onLaunch(mode)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mode.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(modeSubtitle(for: mode))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(mode.available ? "开始" : "暂未开放")
                                    .modifier(GameModePill(isPrimary: mode.id == game.availableModes.first?.id))
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                        .disabled(isRestoring || !game.isPlayable || !mode.available)
                    }
                    if game.gameId == "chaos-athletics" {
                        if let openChaosParty {
                            Button {
                                dismiss()
                                openChaosParty(game)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("同屏派对（iPad 传阅）")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(isOfflineCached ? "已缓存离线包 · 断网直接开玩" : "单机 2–8 人防偷看交接")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("开始")
                                        .modifier(GameModePill(isPrimary: true))
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                            .disabled(isRestoring || !game.isPlayable)
                            .accessibilityIdentifier("games.chaos.party")
                        }
                        if let startLanHost {
                            Button {
                                dismiss()
                                startLanHost(game)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("离线局域网主持（手机扫码）")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(isOfflineCached ? "同一 Wi-Fi / 热点下手机扫码即玩，无需联网" : "需先下载约 2.3 MB 离线游戏包")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(isOfflineCached ? "开房" : "先缓存")
                                        .modifier(GameModePill(isPrimary: isOfflineCached))
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
                            .disabled(isRestoring || !game.isPlayable)
                            .accessibilityIdentifier("games.chaos.lan-host")
                        }
                    }
                }

                if game.fallbackURL != nil || game.resourceManifestURL != nil {
                    Section("更多") {
                        if game.fallbackURL != nil, let fallback {
                            Button {
                                dismiss()
                                fallback(game)
                            } label: {
                                Label("在 Play 查看玩法", systemImage: "arrow.up.forward.app")
                            }
                            .accessibilityIdentifier("games.fallback.\(game.gameId)")
                        }
                        if game.resourceManifestURL != nil, let prepareResources {
                            Button {
                                dismiss()
                                prepareResources(game)
                            } label: {
                                Label(isOfflineCached ? "离线缓存（已缓存 · 断网可玩）" : "缓存到本地（断网可玩）",
                                      systemImage: isOfflineCached ? "checkmark.icloud" : "arrow.down.circle")
                            }
                            .accessibilityIdentifier("games.resources.\(game.gameId)")
                        }
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle(game.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func modeSubtitle(for mode: NativeGameMode) -> String {
        if !mode.available {
            return mode.unavailableReason ?? "当前客户端暂未提供这个玩法"
        }
        var parts: [String] = []
        parts.append(mode.requiresNetwork ? "联网玩法" : "本地直开")
        if mode.requiresLogin { parts.append("需要登录") }
        if mode.orientation == "landscape" { parts.append("横屏") }
        else if mode.orientation == "portrait" { parts.append("竖屏") }
        return parts.joined(separator: " · ")
    }
}
