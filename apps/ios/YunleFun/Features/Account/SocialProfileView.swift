import SwiftUI

struct AddFriendView: View {
    @EnvironmentObject private var accounts: AccountStore
    @State private var input = ""
    @State private var scanning = false

    var body: some View {
        Form {
            Section {
                Button { scanning = true } label: {
                    Label("扫码添加好友", systemImage: "qrcode.viewfinder")
                }.accessibilityIdentifier("friends.scan")
                if let user = accounts.user, user.isUsable, UserLink.valid(user.id) {
                    NavigationLink { PersonalCodeView(user: user) } label: {
                        Label("我的二维码", systemImage: "qrcode")
                    }
                }
            }
            Section {
                TextField("用户名、用户 ID 或主页链接", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("friends.input")
                if let key = UserLink.identifier(input) {
                    NavigationLink { SocialProfileView(identifier: key) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("查看「\(key)」主页").foregroundStyle(.primary)
                                Text("查看公开资料、成就与作品").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.accessibilityIdentifier("friends.lookup")
                } else if !input.isEmpty {
                    Text("请检查用户名、用户 ID 或云乐坊个人主页链接。").foregroundStyle(.secondary)
                }
            } header: { Text("查找用户") }
              footer: { Text("互相关注后成为好友，可以互相发送房间邀请。") }
        }
        .navigationTitle("添加好友").navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $scanning) { QRScannerView(purpose: .friend) }
    }
}

struct PersonalCodeView: View {
    let user: AccountUser
    @State private var code: UIImage?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ProfileAvatar(user: user, size: 68)
                Text(user.displayName).font(.title2.bold())
                if let code {
                    let image = Image(uiImage: code)
                    image.resizable().interpolation(.none).scaledToFit().frame(maxWidth: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 18)).accessibilityLabel("个人二维码")
                        .recognizeQR(code)
                    Text("用云乐坊扫一扫，查看我的公开主页").font(.subheadline).foregroundStyle(.secondary)
                    ShareLink(item: image, preview: SharePreview("云乐坊个人二维码", image: image)) {
                        Label("分享二维码", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                }
                ShareLink(item: UserLink.url(user.id)) { Label("分享主页链接", systemImage: "link") }
            }.multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity)
        }
        .navigationTitle("我的二维码").navigationBarTitleDisplayMode(.inline)
        .task(id: user.id) { code = try? ApplicationShareQRCode.image(payload: UserLink.url(user.id).absoluteString) }
    }
}

struct SocialProfileView: View {
    private enum ProfileLoadFailure {
        case notFound, unavailable
    }

    private struct ProfileStat: Identifiable {
        let id: String
        let label: String
        let value: Int
    }

    let identifier: String
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var profile: PublicAccountProfile?
    @State private var relation: FriendRelation?
    @State private var developerProfile: DeveloperProfile?
    @State private var isInitialLoading = true
    @State private var loadFailure: ProfileLoadFailure?
    @State private var relationError: String?
    @State private var isUpdatingFollow = false
    @State private var followError: String?
    @State private var followerDelta = 0
    @State private var login = false
    @State private var unfollow = false
    @State private var showingPersonalCode = false
    @State private var retry = 0

    private let service = RoomInviteService()
    private let developerService = DeveloperProfileService()

    private var developerLookupKey: String? {
        guard let profile,
              let rawLogin = profile.login?.trimmed.nilIfEmpty,
              !ProfileChanges.temporary(rawLogin),
              let normalized = DeveloperProfile.normalizedLogin(rawLogin) else { return nil }
        return "\(profile.userId):\(normalized)"
    }

    private var unlockedAchievements: [PublicCloudAchievement] {
        profile?.cloudAchievements?.unlockedItems ?? []
    }

    var body: some View {
        List {
            if let profile {
                heroSection(profile)
                if let developerProfile, !developerProfile.items.isEmpty {
                    worksSection(developerProfile)
                }
                if !unlockedAchievements.isEmpty {
                    achievementsSection(unlockedAchievements, equippedID: profile.cloudAchievements?.equippedId)
                }
            } else if let loadFailure {
                Section {
                    switch loadFailure {
                    case .notFound:
                        ContentStateView(title: "未找到用户",
                                         systemImage: "person.crop.circle.badge.questionmark",
                                         message: "未找到「\(identifier)」，请检查用户名、用户 ID 或主页链接。",
                                         actionTitle: "重试") { retry += 1 }
                    case .unavailable:
                        ContentStateView(title: "暂时无法读取主页",
                                         systemImage: "wifi.exclamationmark",
                                         message: "暂时无法读取公开资料，请检查网络后重试。",
                                         actionTitle: "重试") { retry += 1 }
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
        .loadingOverlay(isInitialLoading, hasContent: profile != nil, label: "正在读取公开资料") {
            await load(preservingContent: true)
        }
        .navigationTitle("个人主页")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let profile {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareLink(item: UserLink.url(profile.userId)) {
                        Label("分享主页", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showingPersonalCode) {
            if let currentUser = accounts.user {
                PersonalCodeView(user: currentUser)
            }
        }
        .sheet(isPresented: $login) { LoginView() }
        .task(id: "\(accounts.identityGeneration)-\(identifier)-\(retry)") {
            await load(preservingContent: false)
        }
        .task(id: developerLookupKey) {
            await loadDeveloperWorks()
        }
    }

    @ViewBuilder
    private func heroSection(_ profile: PublicAccountProfile) -> some View {
        Section {
            VStack(spacing: 14) {
                ProfileAvatar(user: AccountUser(id: profile.userId, name: profile.nickname,
                                                username: profile.login, picture: profile.avatar),
                              size: 84)

                VStack(spacing: 6) {
                    Text(profile.displayName)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    identityMetadata(profile)
                }

                if let bio = profile.trimmedBio {
                    Text(bio)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let stats = profileStats(for: profile)
                if !stats.isEmpty {
                    statsCard(stats)
                        .transition(.opacity)
                }

                primaryAction(for: profile)

                if let followError {
                    Label(followError, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }

                if profile.userId != accounts.user?.id {
                    Text(relation?.isFriend == true
                         ? "已互相关注，可以在联机房间互相发送邀请"
                         : "互相关注后即可互相邀请加入房间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .animation(reduceMotion ? nil : Motion.fade, value: developerProfile?.items.count ?? 0)
            .animation(reduceMotion ? nil : Motion.fade, value: followError)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 8, trailing: 20))
    }

    @ViewBuilder
    private func identityMetadata(_ profile: PublicAccountProfile) -> some View {
        let handle = profile.login?.trimmed.nilIfEmpty.map { "@" + $0 } ?? profile.userId
        let handleView = Text(handle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

        let hasMember = profile.isMember == true
        let hasFollowedBy = relation?.isFollowedBy == true && relation?.isFollowing == false

        if hasMember || hasFollowedBy {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    handleView
                    metadataBadges(isMember: hasMember, followedBy: hasFollowedBy)
                }
                VStack(spacing: 6) {
                    handleView
                    HStack(spacing: 6) {
                        metadataBadges(isMember: hasMember, followedBy: hasFollowedBy)
                    }
                }
            }
        } else {
            handleView
        }
    }

    @ViewBuilder
    private func metadataBadges(isMember: Bool, followedBy: Bool) -> some View {
        if isMember {
            Label("会员", systemImage: "crown.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .fixedSize()
        }
        if followedBy {
            Text("关注了你")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .fixedSize()
        }
    }

    private func profileStats(for profile: PublicAccountProfile) -> [ProfileStat] {
        var result: [ProfileStat] = []
        if let following = profile.visibleFollowingCount {
            result.append(ProfileStat(id: "following", label: "关注", value: following))
        }
        if let followers = profile.visibleFollowersCount {
            result.append(ProfileStat(id: "followers", label: "粉丝", value: max(0, followers + followerDelta)))
        }
        if let worksCount = developerProfile?.items.count, worksCount > 0 {
            result.append(ProfileStat(id: "works", label: "作品", value: worksCount))
        }
        let cloudsCount = unlockedAchievements.count
        if cloudsCount > 0 {
            result.append(ProfileStat(id: "clouds", label: "云朵", value: cloudsCount))
        }
        return result
    }

    @ViewBuilder
    private func statsCard(_ stats: [ProfileStat]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(stats) { stat in
                        statCell(stat)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(14)
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(stats.enumerated()), id: \.element.id) { index, stat in
                        if index > 0 {
                            Divider().frame(height: 22)
                        }
                        statCell(stat)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 8)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        .overlay(shape.strokeBorder(.quaternary, lineWidth: 0.5))
    }

    private func statCell(_ stat: ProfileStat) -> some View {
        VStack(spacing: 3) {
            Text("\(stat.value)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
                .numericTransition(Double(stat.value))
            Text(stat.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stat.label) \(stat.value)")
    }

    @ViewBuilder
    private func primaryAction(for profile: PublicAccountProfile) -> some View {
        if accounts.user?.isUsable != true {
            Button { login = true } label: {
                ctaLabel(title: "登录后关注", systemImage: "person.badge.plus", isLoading: false, isProminent: true)
            }
            .modifier(ProfileActionStyle(prominent: true))
        } else if profile.userId == accounts.user?.id {
            Button { showingPersonalCode = true } label: {
                ctaLabel(title: "我的二维码", systemImage: "qrcode", isLoading: false, isProminent: false)
            }
            .modifier(ProfileActionStyle(prominent: false))
        } else if let relation {
            let isFollowing = relation.isFollowing
            let title = relation.isFriend ? "互为好友" : isFollowing ? "已关注" : relation.isFollowedBy ? "回关" : "关注"
            let icon = relation.isFriend ? "person.2.fill" : isFollowing ? "checkmark" : "person.badge.plus"

            Button {
                if isFollowing { unfollow = true }
                else { Task { await setFollowing(true, for: profile) } }
            } label: {
                ctaLabel(title: title, systemImage: icon, isLoading: isUpdatingFollow,
                         isProminent: !isFollowing, bounceTrigger: isFollowing)
            }
            .modifier(ProfileActionStyle(prominent: !isFollowing))
            .disabled(isUpdatingFollow)
            .accessibilityHint(isFollowing ? "轻点可取消关注" : "互相关注后成为好友")
            .haptic(.success, trigger: relation.isFollowing) { old, new in !old && new }
            .haptic(.selection, trigger: relation.isFollowing) { old, new in old && !new }
            .haptic(.warning, trigger: followError) { _, new in new != nil }
            .confirmationDialog("取消关注这位用户？", isPresented: $unfollow, titleVisibility: .visible) {
                Button("取消关注", role: .destructive) {
                    Task { await setFollowing(false, for: profile) }
                }
            }
        } else if let relationError {
            VStack(spacing: 8) {
                Button { Task { await retryRelation(for: profile) } } label: {
                    ctaLabel(title: "重新读取关注状态", systemImage: "arrow.clockwise",
                             isLoading: isUpdatingFollow, isProminent: false)
                }
                .modifier(ProfileActionStyle(prominent: false))
                .disabled(isUpdatingFollow)
                Text(relationError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func ctaLabel(title: String, systemImage: String, isLoading: Bool,
                          isProminent: Bool, bounceTrigger: Bool = false) -> some View {
        let spinnerTint: Color = isProminent ? .white : .secondary
        if dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .bounceSymbol(value: bounceTrigger)
                    .accessibilityHidden(true)
                Text(title).fontWeight(.semibold)
                if isLoading {
                    LoadingIndicator(isLoading: true, label: "正在更新关注状态")
                        .controlSize(.small)
                        .tint(spinnerTint)
                }
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .bounceSymbol(value: bounceTrigger)
                    .accessibilityHidden(true)
                Text(title).fontWeight(.semibold)
            }
            .frame(minWidth: 168, maxWidth: 240)
            .overlay(alignment: .trailing) {
                LoadingIndicator(isLoading: isLoading, label: "正在更新关注状态")
                    .controlSize(.small)
                    .tint(spinnerTint)
                    .padding(.trailing, 12)
            }
        }
    }

    @ViewBuilder
    private func worksSection(_ developerProfile: DeveloperProfile) -> some View {
        Section {
            ForEach(Array(developerProfile.items.prefix(5))) { app in
                NavigationLink {
                    ApplicationDetailView(application: app)
                } label: {
                    ApplicationRow(application: app)
                }
            }
            if developerProfile.items.count > 5 {
                NavigationLink {
                    DeveloperApplicationsView(login: developerProfile.ownerLogin)
                } label: {
                    Label("查看全部 \(developerProfile.items.count) 个公开作品", systemImage: "square.grid.2x2")
                }
            }
        } header: {
            Text("公开作品")
        } footer: {
            Text("展示作者当前公开发布的版本，可能与云乐坊上架版本不同。")
        }
    }

    @ViewBuilder
    private func achievementsSection(_ items: [PublicCloudAchievement], equippedID: String?) -> some View {
        Section {
            ForEach(items) { achievement in
                let style = CloudAchievementStyle.forEffect(achievement.effect)
                HStack(spacing: 12) {
                    Image(systemName: style.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(style.color)
                        .frame(width: 36, height: 36)
                        .background(style.color.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(achievement.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if achievement.id == equippedID {
                                Text("展示中")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                        if let detail = achievement.description?.trimmed.nilIfEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(items.count > 1 ? "云朵成就 · \(items.count)" : "云朵成就")
        }
    }

    @MainActor
    private func load(preservingContent: Bool) async {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        if !preservingContent {
            profile = nil
            relation = nil
            developerProfile = nil
            loadFailure = nil
            relationError = nil
            followError = nil
            followerDelta = 0
            isUpdatingFollow = false
            unfollow = false
            isInitialLoading = true
        }
        defer {
            if access.isCurrent(boundary), !Task.isCancelled, !preservingContent {
                isInitialLoading = false
            }
        }
        do {
            let result = try await service.publicUser(identifier)
            try Task.checkCancellation()
            guard access.isCurrent(boundary) else { return }
            guard let result else {
                if !preservingContent { loadFailure = .notFound }
                return
            }
            var loadedRelation = preservingContent ? relation : nil
            var loadedRelationError: String?
            if let currentUser = accounts.user, currentUser.isUsable, result.userId != currentUser.id {
                if !preservingContent || !isUpdatingFollow {
                    do {
                        loadedRelation = try await access.perform(boundary: boundary) { identity in
                            try await service.relation(to: result.userId, identity: identity)
                        }
                        loadedRelationError = nil
                    } catch {
                        guard access.isCurrent(boundary), !Task.isCancelled else { return }
                        loadedRelationError = "暂时无法读取关注状态"
                    }
                }
            } else {
                loadedRelation = nil
                loadedRelationError = nil
            }
            try Task.checkCancellation()
            guard access.isCurrent(boundary) else { return }
            PublicAvatarResolver.shared.record(userID: result.userId, avatar: result.avatar)
            profile = result
            if !preservingContent || !isUpdatingFollow {
                relation = loadedRelation
                relationError = loadedRelationError
                followerDelta = 0
            }
            followError = nil
            loadFailure = nil
        } catch {
            if !Task.isCancelled, access.isCurrent(boundary), !preservingContent {
                loadFailure = .unavailable
            }
        }
    }

    @MainActor
    private func loadDeveloperWorks() async {
        guard let profile,
              let rawLogin = profile.login?.trimmed.nilIfEmpty,
              !ProfileChanges.temporary(rawLogin),
              let login = DeveloperProfile.normalizedLogin(rawLogin) else {
            developerProfile = nil
            return
        }
        let targetUserID = profile.userId
        guard let loaded = try? await developerService.profile(login: login),
              !Task.isCancelled,
              self.profile?.userId == targetUserID,
              !loaded.items.isEmpty else {
            if !Task.isCancelled, self.profile?.userId == targetUserID {
                developerProfile = nil
            }
            return
        }
        withAnimation(reduceMotion ? nil : Motion.fade) {
            developerProfile = loaded
        }
    }

    @MainActor
    private func setFollowing(_ following: Bool, for user: PublicAccountProfile) async {
        guard !isUpdatingFollow,
              profile?.userId == user.userId,
              let previousRelation = relation,
              previousRelation.isFollowing != following else { return }
        let previousDelta = followerDelta
        withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
            relation = FriendRelation(isFollowing: following, isFollowedBy: previousRelation.isFollowedBy)
            followerDelta += following ? 1 : -1
            followError = nil
        }
        isUpdatingFollow = true
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        defer { if access.isCurrent(boundary) { isUpdatingFollow = false } }
        do {
            try await access.perform(boundary: boundary) { identity in
                try await service.setFollowing(following, id: user.userId, identity: identity)
            }
            accounts.friendDirectory.invalidate()
            if let refreshed = try? await access.perform(boundary: boundary, action: { identity in
                try await service.relation(to: user.userId, identity: identity)
            }), access.isCurrent(boundary), !Task.isCancelled {
                withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                    relation = refreshed
                }
            }
        } catch {
            if access.isCurrent(boundary), !Task.isCancelled {
                withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                    relation = previousRelation
                    followerDelta = previousDelta
                    followError = following ? "关注未能完成，请重试。" : "取消关注未能完成，请重试。"
                }
            }
        }
    }

    @MainActor
    private func retryRelation(for user: PublicAccountProfile) async {
        guard !isUpdatingFollow, profile?.userId == user.userId else { return }
        isUpdatingFollow = true
        relationError = nil
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        defer { if access.isCurrent(boundary) { isUpdatingFollow = false } }
        do {
            let loaded = try await access.perform(boundary: boundary) { identity in
                try await service.relation(to: user.userId, identity: identity)
            }
            guard access.isCurrent(boundary), !Task.isCancelled else { return }
            withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                relation = loaded
                relationError = nil
            }
        } catch {
            if access.isCurrent(boundary), !Task.isCancelled {
                relationError = "暂时无法读取关注状态"
            }
        }
    }
}

private struct ProfileActionStyle: ViewModifier {
    let prominent: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, *) {
                if prominent { content.buttonStyle(.glassProminent) }
                else { content.buttonStyle(.glass) }
            } else {
                if prominent { content.buttonStyle(.borderedProminent) }
                else { content.buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(dynamicTypeSize.isAccessibilitySize ? .regular : .large)
    }
}

private enum CloudAchievementStyle {
    static func forEffect(_ effect: String?) -> (symbol: String, color: Color) {
        switch effect {
        case "first": return ("cloud.fill", .cyan)
        case "cotton": return ("cloud.fill", .indigo)
        case "dawn": return ("cloud.sun.fill", .orange)
        case "sunset": return ("sun.horizon.fill", .pink)
        default: return ("cloud.fill", .accentColor)
        }
    }
}
