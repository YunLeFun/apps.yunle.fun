import ImageIO
import PhotosUI
import SwiftUI

@MainActor
final class AvatarImageCache {
    static let shared = AvatarImageCache()

    private let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 160
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0)
            configuration.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: configuration, delegate: AuthRedirectPolicy(), delegateQueue: nil)
        }
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }

    func load(url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let session = self.session
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 4 * 1024 * 1024 else { return nil }
            return await AvatarSource.decode(data, maxSize: 256)
        }
        inFlight[url] = task
        let decoded = await task.value
        inFlight[url] = nil
        if let decoded {
            store(decoded, for: url)
        }
        return decoded
    }
}

@MainActor
final class PublicAvatarResolver {
    static let shared = PublicAvatarResolver()

    private var cache: [String: String?] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<String?, Never>] = [:]
    private var activeRequests = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxEntries: Int
    private let maxConcurrent: Int

    init(maxEntries: Int = 300, maxConcurrent: Int = 4) {
        self.maxEntries = max(1, maxEntries)
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func cachedAvatar(for userID: String) -> String? {
        cache[userID] ?? nil
    }

    func hasResolved(_ userID: String) -> Bool {
        cache.keys.contains(userID)
    }

    func record(userID: String, avatar: String?) {
        guard UserLink.valid(userID) else { return }
        storeCache(userID: userID, avatar: Self.validatedAvatar(avatar))
    }

    func resolve(userID: String, service: RoomInviteService) async -> String? {
        guard UserLink.valid(userID) else { return nil }
        if let entry = cache[userID] {
            return entry
        }
        if let existing = inFlight[userID] {
            return await existing.value
        }
        let task = Task<String?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            await self.acquireSlot()
            defer {
                self.releaseSlot()
                self.inFlight[userID] = nil
            }
            if let entry = self.cache[userID] {
                return entry
            }
            let profile = try? await service.publicUser(userID)
            let validated = Self.validatedAvatar(profile?.avatar)
            self.storeCache(userID: userID, avatar: validated)
            return validated
        }
        inFlight[userID] = task
        return await task.value
    }

    private static func validatedAvatar(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmed.nilIfEmpty,
              let url = PublicAccountProfile.displayURL(trimmed) else { return nil }
        return url.absoluteString
    }

    private func storeCache(userID: String, avatar: String?) {
        if cache.keys.contains(userID) {
            if let index = order.firstIndex(of: userID) {
                order.remove(at: index)
            }
        } else if order.count >= maxEntries, let oldest = order.first {
            order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        order.append(userID)
        cache[userID] = .some(avatar)
    }

    private func acquireSlot() async {
        if activeRequests < maxConcurrent {
            activeRequests += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeRequests = max(0, activeRequests - 1)
        }
    }
}

struct ProfileAvatar: View {
    let user: AccountUser
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        AvatarImage(user: user, size: size)
            .id([user.id, user.picture ?? ""])
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.12))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

struct FriendAvatar: View {
    enum Presence {
        case online, playing
    }

    let userID: String
    let displayName: String
    let login: String?
    let avatar: String?
    let hasAvatarField: Bool
    var size: CGFloat = 48
    var presence: Presence? = nil
    let service: RoomInviteService
    private let resolverOverride: PublicAvatarResolver?

    @State private var resolvedAvatar: String?

    private var resolver: PublicAvatarResolver {
        resolverOverride ?? .shared
    }

    init(userID: String, displayName: String, login: String? = nil, avatar: String? = nil,
         hasAvatarField: Bool = false, size: CGFloat = 48, presence: Presence? = nil,
         service: RoomInviteService = RoomInviteService(), resolver: PublicAvatarResolver? = nil) {
        self.userID = userID
        self.displayName = displayName
        self.login = login
        self.avatar = avatar
        self.hasAvatarField = hasAvatarField
        self.size = size
        self.presence = presence
        self.service = service
        self.resolverOverride = resolver
    }

    init(friend: RoomInviteFriend, size: CGFloat = 48, presence: Presence? = nil,
         service: RoomInviteService = RoomInviteService(), resolver: PublicAvatarResolver? = nil) {
        self.init(userID: friend.userId, displayName: friend.displayName, login: friend.normalizedLogin,
                  avatar: friend.resolvedAvatarURLString, hasAvatarField: friend.hasAvatarField,
                  size: size, presence: presence, service: service, resolver: resolver)
    }

    init(playmate: Playmate, size: CGFloat = 48,
         service: RoomInviteService = RoomInviteService(), resolver: PublicAvatarResolver? = nil) {
        self.init(userID: playmate.userId, displayName: playmate.displayName, login: nil,
                  avatar: playmate.avatar?.trimmed.nilIfEmpty, hasAvatarField: false,
                  size: size, presence: nil, service: service, resolver: resolver)
    }

    private var effectiveAvatar: String? {
        avatar?.trimmed.nilIfEmpty ?? resolver.cachedAvatar(for: userID) ?? resolvedAvatar
    }

    var body: some View {
        let account = AccountUser(id: userID, name: displayName, username: login, picture: effectiveAvatar)
        ProfileAvatar(user: account, size: size)
            .overlay(alignment: .bottomTrailing) {
                presenceBadge
            }
            .task(id: "\(userID)-\(avatar ?? "")-\(hasAvatarField)") {
                guard avatar?.trimmed.nilIfEmpty == nil, !hasAvatarField else { return }
                if let cached = resolver.cachedAvatar(for: userID) {
                    resolvedAvatar = cached
                    return
                }
                guard !resolver.hasResolved(userID) else { return }
                let loaded = await resolver.resolve(userID: userID, service: service)
                guard !Task.isCancelled else { return }
                resolvedAvatar = loaded
            }
    }

    @ViewBuilder
    private var presenceBadge: some View {
        switch presence {
        case .online:
            Circle()
                .fill(Color.green)
                .frame(width: 12, height: 12)
                .padding(2)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                .offset(x: 3, y: 3)
        case .playing:
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Color.green, in: Circle())
                .padding(2)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                .offset(x: 3, y: 3)
        case nil:
            EmptyView()
        }
    }
}

private struct AvatarImage: View {
    let user: AccountUser
    let size: CGFloat
    @State private var image: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var validatedURL: URL? {
        user.avatarURL.flatMap { PublicAccountProfile.displayURL($0.absoluteString) }
    }

    private var displayedImage: UIImage? {
        if let image { return image }
        if let validatedURL { return AvatarImageCache.shared.image(for: validatedURL) }
        return nil
    }

    var body: some View {
        Group {
            if let displayedImage {
                Image(uiImage: displayedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(String(user.displayName.prefix(1)))
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .task(id: validatedURL) {
            guard let url = validatedURL else {
                image = nil
                return
            }
            if let cached = AvatarImageCache.shared.image(for: url) {
                image = cached
                return
            }
            let started = Date()
            let decoded = await AvatarImageCache.shared.load(url: url)
            guard !Task.isCancelled else { return }
            if let decoded {
                let slowNetwork = Date().timeIntervalSince(started) > 0.08
                withAnimation(slowNetwork && !reduceMotion ? Motion.fade : nil) {
                    image = decoded
                }
            }
        }
    }
}

struct AvatarPicker: View {
    let user: AccountUser
    @Binding var jpeg: Data?
    @Binding var loading: Bool
    @State private var selection: PhotosPickerItem?
    @State private var source: AvatarSource?
    @State private var failed = false

    var body: some View {
        Section {
            PhotosPicker(selection: $selection, matching: .images) {
                HStack(spacing: 16) {
                    if let jpeg, let image = UIImage(data: jpeg) {
                        Image(uiImage: image).resizable().frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    } else {
                        ProfileAvatar(user: user, size: 72)
                    }
                    Label("更换头像", systemImage: "photo")
                    if loading { Spacer(); ProgressView() }
                }
                .padding(.vertical, 4)
            }
            .disabled(loading)
            .accessibilityIdentifier("profile.avatar")
            if jpeg != nil { Button("撤销头像更改") { jpeg = nil } }
            if failed { Text("无法读取照片，请重新选择。").foregroundStyle(.red) }
        } footer: {
            Text("头像、昵称、用户名和简介会公开显示。")
        }
        .task(id: selection) {
            guard let item = selection else { return }
            loading = true
            failed = false
            defer { selection = nil; loading = false }
            guard let bytes = try? await item.loadTransferable(type: Data.self),
                  let image = await AvatarSource.decode(bytes) else { failed = true; return }
            source = AvatarSource(image: image)
        }
        .sheet(item: $source) { source in
            AvatarCrop(image: source.image) { jpeg = $0; failed = $0 == nil }
        }
    }
}

struct AvatarSource: Identifiable {
    let id = UUID()
    let image: UIImage

    static func decode(_ bytes: Data, maxSize: Int = 1536) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    // Offsets are fractions of the square preview, independent of screen size.
    func frame(zoom: CGFloat, offset: CGSize) -> CGRect {
        let factor = zoom / min(image.size.width, image.size.height)
        let width = image.size.width * factor
        let height = image.size.height * factor
        return CGRect(x: min(0, max(1 - width, (1 - width) / 2 + offset.width)),
                      y: min(0, max(1 - height, (1 - height) / 2 + offset.height)),
                      width: width, height: height)
    }

    func jpeg(zoom: CGFloat, offset: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format)
        return renderer.jpegData(withCompressionQuality: 0.88) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            image.draw(in: frame(zoom: zoom, offset: offset).applying(CGAffineTransform(scaleX: 512, y: 512)))
        }
    }
}

private struct AvatarCrop: View {
    let image: UIImage
    let completion: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    let delta = CGSize(width: offset.width + drag.width / max(side, 1),
                                       height: offset.height + drag.height / max(side, 1))
                    let rect = AvatarSource(image: image).frame(zoom: zoom, offset: delta)
                    Image(uiImage: image).resizable()
                        .frame(width: rect.width * side, height: rect.height * side)
                        .offset(x: rect.minX * side, y: rect.minY * side)
                        .frame(width: side, height: side, alignment: .topLeading)
                        .clipped().contentShape(Rectangle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                let end = CGSize(width: offset.width + value.translation.width / max(side, 1),
                                                 height: offset.height + value.translation.height / max(side, 1))
                                let final = AvatarSource(image: image).frame(zoom: zoom, offset: end)
                                offset = CGSize(width: final.midX - 0.5, height: final.midY - 0.5)
                            })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("头像预览")
                }
                Text("拖动照片调整位置").foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: $zoom, in: 1...3).accessibilityLabel("缩放")
                    Image(systemName: "plus.magnifyingglass")
                }
                Button("重置") { zoom = 1; offset = .zero }
            }
            .padding()
            .navigationTitle("裁剪头像").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用") {
                        completion(AvatarSource(image: image).jpeg(zoom: zoom, offset: offset))
                        dismiss()
                    }
                }
            }
        }
    }
}
