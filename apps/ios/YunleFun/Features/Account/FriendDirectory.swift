import SwiftUI
import CryptoKit

@MainActor
final class SocialBadges: ObservableObject {
    @Published private(set) var activity = false
    @Published private(set) var invites = false
    private var uid: String?
    private var request = UUID()
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var hasUnread: Bool { activity || invites }

    func select(_ id: String?) {
        guard id != uid else { return }
        request = UUID()
        uid = id
        if activity { activity = false }
        if invites { invites = false }
    }

    private var key: String {
        "social.seen." + Data(SHA256.hash(data: Data((uid ?? "").utf8))).base64EncodedString()
    }

    func seen(_ items: [RoomInviteMessage], uid: String?, first: Bool) {
        guard let uid, uid == self.uid else { return }
        let ids = items.map(\.id)
        let existing = defaults.stringArray(forKey: key) ?? []
        let new = ids + existing.filter { !ids.contains($0) }
        defaults.set(Array(new.prefix(300)), forKey: key)
        if first { invites = false }
    }

    func refresh(_ accounts: AccountStore, service: RoomInviteService) async {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        guard uid == boundary.uid, uid != nil else { return }
        let token = UUID()
        request = token
        let unread = try? await access.perform(boundary: boundary) { try await service.unread($0) }
        guard request == token, access.isCurrent(boundary), !Task.isCancelled else { return }
        if let unread, activity != unread { activity = unread }
        let page = try? await access.perform(boundary: boundary) { try await service.messages(skip: 0, identity: $0) }
        guard request == token, access.isCurrent(boundary), let page, !Task.isCancelled else { return }
        let seen = Set(defaults.stringArray(forKey: key) ?? [])
        let hasInvites = page.items.contains { $0.read != true && !seen.contains($0.id) }
        if invites != hasInvites { invites = hasInvites }
    }
}

struct FriendDirectory: View {
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var runtime: NativeWebRuntime
    @EnvironmentObject private var recent: RecentPlaymates
    @Environment(\.requestGameRoom) private var joinRoom
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let serviceOverride: RoomInviteService?
    private let avatarResolverOverride: PublicAvatarResolver?

    @State private var group: FriendGroup
    @State private var search = ""
    @State private var pages: [FriendGroup: RoomInvitePage<RoomInviteFriend>] = [:]
    @State private var loadingGroups: Set<FriendGroup> = []
    @State private var loadingMoreGroup: FriendGroup?
    @State private var loadErrors: [FriendGroup: String] = [:]
    @State private var paginationErrors: [FriendGroup: String] = [:]
    @State private var followedBackIDs: Set<String> = []
    @State private var followingInFlightIDs: Set<String> = []
    @State private var followError: String?
    @State private var clearingRecent = false
    @State private var selectedProfileID: String?
    @State private var showingAddFriend = false
    @State private var showingPersonalCode = false

    init(initialGroup: FriendGroup = .mutual,
         service: RoomInviteService? = nil,
         avatarResolver: PublicAvatarResolver? = nil) {
        self.serviceOverride = service
        self.avatarResolverOverride = avatarResolver
        _group = State(initialValue: initialGroup)
    }

    private var service: RoomInviteService {
        serviceOverride ?? runtime.roomInviteService
    }

    private var avatarResolver: PublicAvatarResolver {
        avatarResolverOverride ?? .shared
    }

    private var trimmedSearch: String {
        search.trimmed
    }

    private var canShowPersonalCode: Bool {
        guard let user = accounts.user, user.isUsable, UserLink.valid(user.id) else { return false }
        return true
    }

    var body: some View {
        listContainer
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("我的好友")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "昵称、用户名或用户 ID")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if let user = accounts.user, user.isUsable, UserLink.valid(user.id) {
                        NavigationLink {
                            PersonalCodeView(user: user)
                        } label: {
                            Label("我的二维码", systemImage: "qrcode")
                        }
                        .accessibilityIdentifier("friends.code")
                    }
                    NavigationLink {
                        AddFriendView()
                    } label: {
                        Label("添加好友", systemImage: "person.badge.plus")
                    }
                    .accessibilityIdentifier("friends.add")
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedProfileID != nil },
                set: { if !$0 { selectedProfileID = nil } }
            )) {
                if let selectedProfileID {
                    SocialProfileView(identifier: selectedProfileID)
                }
            }
            .navigationDestination(isPresented: $showingAddFriend) {
                AddFriendView()
            }
            .navigationDestination(isPresented: $showingPersonalCode) {
                if let user = accounts.user, user.isUsable, UserLink.valid(user.id) {
                    PersonalCodeView(user: user)
                }
            }
            .task(id: group) {
                await loadGroupIfNeeded(group)
            }
            .onAppear {
                if group != .recent && !accounts.friendDirectory.pages(for: group).isFresh() {
                    Task { await loadGroupIfNeeded(group) }
                }
            }
            .onChange(of: group) { _ in
                followError = nil
            }
            .haptic(.success, trigger: followedBackIDs.count) { old, new in new > old }
            .haptic(.warning, trigger: followError) { _, new in new != nil }
    }

    private var listContainer: some View {
        let isInitialLoading = group != .recent && loadingGroups.contains(group)
        let hasContent = group == .recent || activePage(for: group) != nil
        return VStack(spacing: 0) {
            FilterChipBar(options: groupOptions, selection: $group, accessibilityIdentifierPrefix: "friends.group")
                .accessibilityIdentifier("friends.group")
                .padding(.top, 4)
                .padding(.bottom, 4)
            listBody
                .loadingOverlay(
                    isInitialLoading,
                    hasContent: hasContent,
                    label: "正在载入\(group.title)",
                    refresh: refreshAction(for: group)
                )
                .modifier(FriendListSectionSpacing())
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func refreshAction(for targetGroup: FriendGroup) -> (@MainActor () async -> Void)? {
        guard targetGroup != .recent else { return nil }
        return {
            await refreshCurrentGroup()
        }
    }

    private var listBody: some View {
        List {
            if !trimmedSearch.isEmpty, let identifier = UserLink.identifier(trimmedSearch) {
                Section {
                    NavigationLink { SocialProfileView(identifier: identifier) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 40, height: 40)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("查找用户「\(identifier)」")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("查看公开主页与关注状态")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("friends.lookup.card")
                }
            }

            if group == .recent {
                PlaymateListContent(search: trimmedSearch,
                                    service: service,
                                    resolver: avatarResolver,
                                    clearing: $clearingRecent)
            } else {
                socialDirectorySections(for: group)
            }
        }
    }

    @ViewBuilder
    private func socialDirectorySections(for currentGroup: FriendGroup) -> some View {
        let cache = accounts.friendDirectory.pages(for: currentGroup)
        let page = activePage(for: currentGroup)
        let isFresh = cache.isFresh()
        let items = page?.items ?? []
        let matches = items.filter { friendMatches($0, query: trimmedSearch) }

        if let followError {
            Section {
                Label(followError, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if page == nil, let error = loadErrors[currentGroup] {
            Section {
                ContentStateView(
                    title: "暂时无法读取列表",
                    systemImage: "wifi.exclamationmark",
                    message: error,
                    actionTitle: "重试"
                ) {
                    Task { await load(group: currentGroup, skip: 0, silent: false) }
                }
            }
            .listRowBackground(Color.clear)
        } else if let page, items.isEmpty, page.nextSkip == nil {
            emptyStateSection(for: currentGroup)
        } else if !items.isEmpty && matches.isEmpty {
            Section {
                let hasLookup = !trimmedSearch.isEmpty && UserLink.identifier(trimmedSearch) != nil
                ContentStateView(
                    title: "当前分组没有匹配的用户",
                    systemImage: "magnifyingglass",
                    message: hasLookup
                        ? "可以试试上方的「查找用户」卡片查看公开主页，或更换关键词。"
                        : "试试更换昵称、用户名或用户 ID。"
                )
            }
            .listRowBackground(Color.clear)
        } else if !matches.isEmpty {
            if currentGroup == .mutual, trimmedSearch.isEmpty, isFresh,
               matches.contains(where: { isFriendActive($0) }) {
                let active = matches.filter { isFriendActive($0) }.sorted {
                    priorityRank($0) < priorityRank($1)
                }
                let others = matches.filter { !isFriendActive($0) }
                Section {
                    ForEach(active) { friend in
                        friendRow(friend, group: currentGroup, isFresh: isFresh)
                    }
                } header: {
                    Text("在线中 · \(active.count)")
                }
                if !others.isEmpty {
                    Section {
                        ForEach(others) { friend in
                            friendRow(friend, group: currentGroup, isFresh: isFresh)
                        }
                    } header: {
                        Text("其他好友 · \(others.count)")
                    }
                }
            } else {
                Section {
                    ForEach(matches) { friend in
                        friendRow(friend, group: currentGroup, isFresh: isFresh)
                    }
                } header: {
                    if page?.nextSkip == nil {
                        Text("\(sectionTitle(for: currentGroup)) · \(matches.count)")
                    } else {
                        Text(sectionTitle(for: currentGroup))
                    }
                }
            }

            if let pageError = paginationErrors[currentGroup] {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(pageError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let next = page?.nextSkip, next > 0 {
                            Button("重试加载更多") {
                                Task { await load(group: currentGroup, skip: next, silent: false) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if let next = page?.nextSkip, next > 0 {
                Section {
                    Button {
                        Task { await load(group: currentGroup, skip: next, silent: false) }
                    } label: {
                        HStack {
                            Spacer()
                            if loadingMoreGroup == currentGroup {
                                LoadingIndicator(isLoading: true, label: "正在加载更多")
                            } else {
                                Text("加载更多")
                                    .font(.subheadline.weight(.medium))
                            }
                            Spacer()
                        }
                    }
                    .disabled(loadingMoreGroup != nil || loadingGroups.contains(currentGroup))
                }
            }
        }
    }

    @ViewBuilder
    private func emptyStateSection(for currentGroup: FriendGroup) -> some View {
        Section {
            switch currentGroup {
            case .mutual:
                ContentStateView(
                    title: "还没有互关好友",
                    systemImage: "person.2",
                    message: "和对方互相关注后就会成为好友，可以一起开房联机或发送邀请。",
                    actionTitle: "添加好友"
                ) { showingAddFriend = true }
            case .following:
                ContentStateView(
                    title: "还没有关注任何人",
                    systemImage: "person.badge.plus",
                    message: "搜索用户名、用户 ID 或扫描二维码，发现更多云友。",
                    actionTitle: "添加好友"
                ) { showingAddFriend = true }
            case .followers:
                ContentStateView(
                    title: "还没有粉丝",
                    systemImage: "person.wave.2",
                    message: "分享你的主页链接或个人二维码，让更多云友关注你。",
                    actionTitle: canShowPersonalCode ? "我的二维码" : nil,
                    action: canShowPersonalCode ? { showingPersonalCode = true } : nil
                )
            case .recent:
                EmptyView()
            }
        }
        .listRowBackground(Color.clear)
    }

    private func friendRow(_ friend: RoomInviteFriend, group currentGroup: FriendGroup, isFresh: Bool) -> some View {
        let room = (currentGroup == .mutual && isFresh) ? joinableRoom(for: friend) : nil
        let isFollowedBack = friend.isFollowing == true || followedBackIDs.contains(friend.id)
        return FriendDirectoryRow(
            friend: friend,
            group: currentGroup,
            isFresh: isFresh,
            joinableRoom: room,
            isFollowedBack: isFollowedBack,
            isUpdatingFollow: followingInFlightIDs.contains(friend.id),
            service: service,
            avatarResolver: avatarResolver,
            openProfile: { selectedProfileID = friend.id },
            onJoinRoom: room.flatMap { targetRoom in
                joinRoom.map { join in { join(targetRoom) } }
            },
            onFollowBack: {
                Task { await followBack(friend) }
            }
        )
    }

    private var groupOptions: [FilterChipOption<FriendGroup>] {
        FriendGroup.allCases.map { candidate in
            let count: Int? = {
                if candidate == .recent {
                    return recent.items.isEmpty ? nil : recent.items.count
                }
                let page = activePage(for: candidate)
                guard let page, page.nextSkip == nil, !page.items.isEmpty else { return nil }
                return page.items.count
            }()
            return FilterChipOption(
                id: candidate,
                title: candidate.title,
                systemImage: candidate.systemImage,
                count: count,
                accessibilityID: "friends.group.\(candidate.rawValue)"
            )
        }
    }

    private func activePage(for targetGroup: FriendGroup) -> RoomInvitePage<RoomInviteFriend>? {
        pages[targetGroup] ?? accounts.friendDirectory.pages(for: targetGroup).page
    }

    private func sectionTitle(for targetGroup: FriendGroup) -> String {
        switch targetGroup {
        case .mutual: return "互关好友"
        case .following: return "已关注"
        case .followers: return "粉丝"
        case .recent: return "最近玩伴"
        }
    }

    private func friendMatches(_ friend: RoomInviteFriend, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return [friend.displayName, friend.nickname, friend.normalizedLogin ?? "", friend.id]
            .contains { $0.localizedStandardContains(query) }
    }

    private func joinableRoom(for friend: RoomInviteFriend) -> NativeGameRoomIntent? {
        guard let code = friend.inviteCode, NativeGameRoomIntent.validCode(code) else { return nil }
        return try? NativeGameRoomIntent(input: code)
    }

    private func isFriendActive(_ friend: RoomInviteFriend) -> Bool {
        friend.playing != nil || joinableRoom(for: friend) != nil
    }

    private func priorityRank(_ friend: RoomInviteFriend) -> Int {
        if joinableRoom(for: friend) != nil { return 0 }
        if friend.playing == true { return 1 }
        if friend.playing == false { return 2 }
        return 3
    }

    private func loadGroupIfNeeded(_ targetGroup: FriendGroup) async {
        guard targetGroup != .recent else { return }
        let cache = accounts.friendDirectory.pages(for: targetGroup)
        guard !cache.isFresh() else { return }
        await load(group: targetGroup, skip: 0, silent: activePage(for: targetGroup) != nil)
    }

    private func refreshCurrentGroup() async {
        guard group != .recent else { return }
        accounts.friendDirectory.pages(for: group).invalidate()
        await load(group: group, skip: 0, silent: false)
    }

    private func load(group targetGroup: FriendGroup, skip: Int, silent: Bool) async {
        guard targetGroup != .recent else { return }
        if skip == 0 {
            guard !loadingGroups.contains(targetGroup) else { return }
            loadingGroups.insert(targetGroup)
            if !silent { loadErrors[targetGroup] = nil }
            paginationErrors[targetGroup] = nil
        } else {
            guard loadingMoreGroup == nil else { return }
            loadingMoreGroup = targetGroup
            paginationErrors[targetGroup] = nil
        }
        defer {
            if skip == 0 {
                loadingGroups.remove(targetGroup)
            } else if loadingMoreGroup == targetGroup {
                loadingMoreGroup = nil
            }
        }

        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        do {
            let result = try await access.perform(boundary: boundary) { identity in
                try await service.directory(targetGroup, skip: skip, identity: identity)
            }
            guard !Task.isCancelled, access.isCurrent(boundary) else { return }
            if skip == 0 {
                accounts.friendDirectory.pages(for: targetGroup).store(result)
                pages[targetGroup] = result
                loadErrors[targetGroup] = nil
                paginationErrors[targetGroup] = nil
                if targetGroup == .followers {
                    let stillPending = Set(result.items.filter { $0.isFollowing == false }.map(\.id))
                    followedBackIDs.subtract(stillPending)
                }
            } else {
                let existingItems = activePage(for: targetGroup)?.items ?? []
                let existingIDs = Set(existingItems.map(\.id))
                let merged = RoomInvitePage(
                    items: existingItems + result.items.filter { !existingIDs.contains($0.id) },
                    nextSkip: result.nextSkip,
                    repliesEnabled: result.repliesEnabled
                )
                pages[targetGroup] = merged
                paginationErrors[targetGroup] = nil
            }
        } catch {
            guard !Task.isCancelled, access.isCurrent(boundary) else { return }
            let message = (error as? RoomInviteError)?.errorDescription ?? AccountError.message(for: error)
            if skip == 0 {
                if !silent {
                    loadErrors[targetGroup] = message
                }
            } else {
                paginationErrors[targetGroup] = message
            }
        }
    }

    private func followBack(_ friend: RoomInviteFriend) async {
        guard !followingInFlightIDs.contains(friend.id) else { return }
        followingInFlightIDs.insert(friend.id)
        followError = nil
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        defer {
            if access.isCurrent(boundary) {
                followingInFlightIDs.remove(friend.id)
            }
        }
        do {
            try await access.perform(boundary: boundary) { identity in
                try await service.setFollowing(true, id: friend.id, identity: identity)
            }
            guard !Task.isCancelled, access.isCurrent(boundary) else { return }
            withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                followedBackIDs.insert(friend.id)
                followError = nil
            }
            accounts.friendDirectory.invalidate()
        } catch {
            guard !Task.isCancelled, access.isCurrent(boundary) else { return }
            withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                followError = "回关「\(friend.displayName)」失败，请稍后重试。"
            }
        }
    }
}

private struct FriendDirectoryRow: View {
    private enum TrailingAction {
        case joinRoom, followBack
    }

    let friend: RoomInviteFriend
    let group: FriendGroup
    let isFresh: Bool
    let joinableRoom: NativeGameRoomIntent?
    let isFollowedBack: Bool
    let isUpdatingFollow: Bool
    let service: RoomInviteService
    let avatarResolver: PublicAvatarResolver
    let openProfile: () -> Void
    let onJoinRoom: (() -> Void)?
    let onFollowBack: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var trailingAction: TrailingAction? {
        if group == .mutual && isFresh && joinableRoom != nil && onJoinRoom != nil {
            return .joinRoom
        }
        if group == .followers && friend.isFollowing == false && !isFollowedBack {
            return .followBack
        }
        return nil
    }

    private var avatarPresence: FriendAvatar.Presence? {
        guard group == .mutual && isFresh else { return nil }
        if friend.playing == true { return .playing }
        if friend.playing == false { return .online }
        return nil
    }

    var body: some View {
        rowContent
            .padding(.vertical, 4)
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                dynamicTypeSize.isAccessibilitySize ? dimensions[.leading] : dimensions[.leading] + 60
            }
            .contextMenu {
                Button(action: openProfile) {
                    Label("查看公开主页", systemImage: "person.crop.circle")
                }
                if let login = friend.normalizedLogin {
                    Button {
                        UIPasteboard.general.string = "@\(login)"
                    } label: {
                        Label("复制用户名", systemImage: "doc.on.doc")
                    }
                }
                if UserLink.valid(friend.id) {
                    ShareLink(item: UserLink.url(friend.id)) {
                        Label("分享主页链接", systemImage: "square.and.arrow.up")
                    }
                }
            }
    }

    @ViewBuilder
    private var rowContent: some View {
        if let trailingAction {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button(action: openProfile) {
                    identityBlock
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看\(friend.displayName)的公开主页")

                trailingButton(trailingAction)
            }
        } else {
            NavigationLink {
                SocialProfileView(identifier: friend.id)
            } label: {
                identityBlock
            }
        }
    }

    private var identityBlock: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            FriendAvatar(friend: friend,
                         size: 48,
                         presence: avatarPresence,
                         service: service,
                         resolver: avatarResolver)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(friend.displayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if friend.isMember == true {
                        Image(systemName: "crown.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("会员")
                    }
                }

                if let login = friend.normalizedLogin {
                    Text("@\(login)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }

                statusView
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusView: some View {
        if group == .mutual && isFresh {
            if let playing = friend.playing {
                let text = joinableRoom != nil
                    ? (playing ? "游戏中 · 公开房间" : "在线 · 公开房间")
                    : (playing ? "游戏中" : "在线")
                HStack(spacing: 5) {
                    if playing {
                        Image(systemName: "gamecontroller.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                    } else {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(text)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                }
            } else if joinableRoom != nil {
                HStack(spacing: 5) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("公开房间")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                }
            }
        } else if group == .followers && isFollowedBack {
            Text("互为好友")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
    }

    @ViewBuilder
    private func trailingButton(_ action: TrailingAction) -> some View {
        switch action {
        case .joinRoom:
            Button("加入") { onJoinRoom?() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .accessibilityLabel("加入\(friend.displayName)的公开房间")
        case .followBack:
            Button(action: onFollowBack) {
                if isUpdatingFollow {
                    ProgressView()
                        .controlSize(.small)
                        .frame(minWidth: 32)
                        .accessibilityLabel("正在回关\(friend.displayName)")
                } else {
                    Text("回关")
                }
            }
            .buttonStyle(.bordered)
            .tint(.accentColor)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .fixedSize()
            .disabled(isUpdatingFollow)
            .accessibilityLabel("回关\(friend.displayName)")
        }
    }
}

private struct FriendListSectionSpacing: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content
                .listSectionSpacing(12)
                .contentMargins(.top, 6, for: .scrollContent)
        } else {
            content
        }
    }
}
