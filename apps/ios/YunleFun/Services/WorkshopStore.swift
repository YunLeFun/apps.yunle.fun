import Combine
import Foundation

@MainActor
final class WorkshopHomeCache {
    static let shared = WorkshopHomeCache()
    private static let maximumPagesPerAccount = 20
    private let directory: URL
    private var memory: [String: AccountCache] = [:]

    private struct AccountCache: Codable {
        var version = 1
        var switchableWorkshops: [PersonalWorkshop] = []
        var pages: [String: WorkshopPage] = [:]
        var pageOrder: [String] = []
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WorkshopHomeCache", isDirectory: true)
    }

    func switchableWorkshops(for accountID: String) -> [PersonalWorkshop] {
        load(accountID: accountID).switchableWorkshops
    }

    func saveSwitchableWorkshops(_ workshops: [PersonalWorkshop], for accountID: String) {
        var cache = load(accountID: accountID)
        guard cache.switchableWorkshops != workshops else { return }
        cache.switchableWorkshops = workshops
        save(cache, accountID: accountID)
    }

    func page(id: String, for accountID: String) -> WorkshopPage? {
        guard let page = load(accountID: accountID).pages[id],
              page.workshop.id == id, page.permitsApps, page.workshop.status == .active else {
            return nil
        }
        return page
    }

    func savePage(_ page: WorkshopPage, for accountID: String) {
        let id = page.workshop.id
        guard page.permitsApps, page.workshop.status == .active else {
            removePage(id: id, for: accountID)
            return
        }
        var cache = load(accountID: accountID)
        if cache.pages[id] == page, cache.pageOrder.last == id { return }
        cache.pages[id] = page
        cache.pageOrder.removeAll { $0 == id }
        cache.pageOrder.append(id)
        while cache.pageOrder.count > Self.maximumPagesPerAccount {
            let evicted = cache.pageOrder.removeFirst()
            cache.pages.removeValue(forKey: evicted)
        }
        save(cache, accountID: accountID)
    }

    func removePage(id: String, for accountID: String) {
        var cache = load(accountID: accountID)
        guard cache.pages.removeValue(forKey: id) != nil else { return }
        cache.pageOrder.removeAll { $0 == id }
        save(cache, accountID: accountID)
    }

    func delete(accountID: String) {
        memory.removeValue(forKey: accountID)
        try? FileManager.default.removeItem(at: fileURL(for: accountID))
    }

    private func fileURL(for accountID: String) -> URL {
        let name = Data(accountID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    private func load(accountID: String) -> AccountCache {
        if let existing = memory[accountID] { return existing }
        let url = fileURL(for: accountID)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(AccountCache.self, from: data),
           decoded.version == 1 {
            memory[accountID] = decoded
            return decoded
        }
        let empty = AccountCache()
        memory[accountID] = empty
        return empty
    }

    private func save(_ cache: AccountCache, accountID: String) {
        memory[accountID] = cache
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: fileURL(for: accountID), options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            // Cache writes are best-effort; in-memory state stays consistent.
        }
    }
}

@MainActor
final class MyWorkshopsStore: ObservableObject {
    @Published private var owned: WorkshopManagement?
    @Published private var joinedRecords: [PersonalWorkshop] = []
    @Published private var cachedWorkshops: [PersonalWorkshop] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isWriting = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    private let access: AccountRequestAccess<WorkshopError>
    private let service: WorkshopServing
    private let cache: WorkshopHomeCache?
    private let now: () -> Date
    private var loadedBoundary: AccountRequestBoundary?
    private var cachedBoundary: AccountRequestBoundary?
    private var lastLoadedAt: Date?
    private var loadID = UUID()
    private var writeID: UUID?
    init(accounts: IdentityScopedAccountAuthorizing, service: WorkshopServing = WorkshopService(),
         cache: WorkshopHomeCache? = nil, now: @escaping () -> Date = Date.init) {
        access = AccountRequestAccess(accounts: accounts); self.service = service
        self.cache = cache; self.now = now
        if let cache, let uid = access.boundary.uid {
            let stored = cache.switchableWorkshops(for: uid)
            if !stored.isEmpty {
                cachedWorkshops = stored
                cachedBoundary = access.boundary
            }
        }
    }
    var hasLoaded: Bool { loadedBoundary.map(access.isCurrent) ?? false }
    var hasCachedWorkshops: Bool { cachedBoundary.map(access.isCurrent) == true && !cachedWorkshops.isEmpty }
    var management: WorkshopManagement? { hasLoaded ? owned : nil }
    var joined: [PersonalWorkshop] { hasLoaded ? joinedRecords : [] }
    var switchableWorkshops: [PersonalWorkshop] {
        if hasLoaded {
            var seen = Set<String>()
            return ([management?.workshop].compactMap { $0 } + joined).filter { seen.insert($0.id).inserted }
        }
        if cachedBoundary.map(access.isCurrent) == true { return cachedWorkshops }
        return []
    }
    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }
    func refreshIfStale(maxAge: TimeInterval = 30) async {
        guard !isLoading else { return }
        if hasLoaded, error == nil, let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < maxAge { return }
        await refresh()
    }
    func refresh() async {
        guard !isWriting else { return }
        let boundary = access.boundary, requestID = UUID()
        loadID = requestID; isLoading = true; if error != nil { error = nil }
        defer { if loadID == requestID { isLoading = false } }
        guard let uid = boundary.uid else {
            owned = nil; joinedRecords = []; loadedBoundary = nil
            cachedWorkshops = []; cachedBoundary = nil; lastLoadedAt = nil
            return
        }
        do {
            let result = try await access.perform(boundary: boundary) { identity in
                async let mine = self.service.mine(identity: identity)
                async let joined = self.service.joined(identity: identity)
                return try await (mine, joined)
            }
            guard loadID == requestID, access.isCurrent(boundary), !Task.isCancelled else { return }
            if owned != result.0 { owned = result.0 }
            if joinedRecords != result.1 { joinedRecords = result.1 }
            loadedBoundary = boundary
            if !cachedWorkshops.isEmpty { cachedWorkshops = [] }
            cachedBoundary = nil; lastLoadedAt = now()
            cache?.saveSwitchableWorkshops(switchableWorkshops, for: uid)
        } catch {
            guard loadID == requestID, access.isCurrent(boundary), !Task.isCancelled else { return }
            self.error = WorkshopError.message(for: error)
        }
    }
    func save(_ draft: WorkshopDraft, expectedID: String?, generation: UUID) async throws {
        guard access.boundary.generation == generation else { throw WorkshopError.identityChanged }
        guard draft.isValid, management?.workshop.id == expectedID, expectedID != nil || hasLoaded else { throw WorkshopError.conflict }
        let workshop = try await write(generation: generation) { identity in
            if let id = expectedID { return try await self.service.update(id: id, draft: draft, identity: identity) }
            return try await self.service.create(draft: draft, identity: identity)
        }
        if var owned, owned.workshop.id == workshop.id { owned.workshop = workshop; self.owned = owned }
        else { owned = WorkshopManagement(workshop: workshop, pending: [], guests: [], blocked: []) }
        loadedBoundary = access.boundary
        if let uid = access.boundary.uid {
            cache?.saveSwitchableWorkshops(switchableWorkshops, for: uid)
        }
        notice = expectedID == nil ? "个人工坊已创建" : "工坊设置已保存"
    }

    func decide(member: WorkshopMembership, action: WorkshopDecision, generation: UUID) async throws {
        guard access.boundary.generation == generation else { throw WorkshopError.identityChanged }
        guard let management, management.workshop.id == member.workshopId,
              management.member(member.userUid) == member, action.allows(member.status) else { throw WorkshopError.conflict }
        let result = try await write(generation: generation) { identity in
            try await self.service.decide(id: member.workshopId, member: member, action: action, identity: identity)
        }
        owned?.apply(result); notice = action.label + "已完成"
    }
    private func write<Result>(generation: UUID, operation: (AuthorizedAccount) async throws -> Result) async throws -> Result {
        guard access.boundary.generation == generation else { throw WorkshopError.identityChanged }
        guard !isWriting else { throw WorkshopError.throttled }
        let boundary = access.boundary, requestID = UUID()
        loadID = UUID(); isLoading = false; writeID = requestID; isWriting = true; error = nil; notice = nil
        defer { if writeID == requestID { isWriting = false; writeID = nil } }
        let result = try await access.perform(boundary: boundary, action: operation)
        guard writeID == requestID else { throw WorkshopError.identityChanged }
        return result
    }
}

@MainActor
final class WorkshopPageStore: ObservableObject {
    let id: String
    @Published private var payload: WorkshopPage?
    @Published private(set) var isLoading = false
    @Published private(set) var isWriting = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    private let access: AccountRequestAccess<WorkshopError>
    private let service: WorkshopServing
    private let cache: WorkshopHomeCache?
    private let now: () -> Date
    private var loadedBoundary: AccountRequestBoundary?
    private var lastLoadedAt: Date?
    private var loadID = UUID()
    private var writeID: UUID?
    init(id: String, accounts: IdentityScopedAccountAuthorizing, service: WorkshopServing = WorkshopService(),
         cache: WorkshopHomeCache? = nil, now: @escaping () -> Date = Date.init) {
        self.id = id; access = AccountRequestAccess(accounts: accounts); self.service = service
        self.cache = cache; self.now = now
        if let cache, let uid = access.boundary.uid, let cached = cache.page(id: id, for: uid) {
            payload = cached
            loadedBoundary = access.boundary
        }
    }
    var page: WorkshopPage? { loadedBoundary.map(access.isCurrent) == true ? payload : nil }
    func loadIfNeeded(maxAge: TimeInterval = 60) async {
        guard !isLoading else { return }
        if loadedBoundary.map(access.isCurrent) == true, error == nil,
           let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < maxAge {
            return
        }
        await refresh()
    }
    func refreshIfStale(maxAge: TimeInterval = 30) async {
        await loadIfNeeded(maxAge: maxAge)
    }
    func refresh() async {
        guard !isWriting else { return }
        let boundary = access.boundary, requestID = UUID()
        loadID = requestID; isLoading = true; if error != nil { error = nil }
        defer { if loadID == requestID { isLoading = false } }
        do {
            let result: WorkshopPage
            if boundary.uid == nil { result = try await service.page(id: id, identity: nil) }
            else { result = try await access.perform(boundary: boundary) { try await self.service.page(id: self.id, identity: $0) } }
            guard loadID == requestID, access.isCurrent(boundary), !Task.isCancelled else { return }
            if payload != result { payload = result }
            loadedBoundary = boundary; lastLoadedAt = now()
            if let uid = boundary.uid { cache?.savePage(result, for: uid) }
        } catch {
            guard loadID == requestID, access.isCurrent(boundary), !Task.isCancelled else { return }
            if let workshopError = error as? WorkshopError, [.unauthorized, .forbidden, .notFound].contains(workshopError) {
                payload = nil; loadedBoundary = nil; lastLoadedAt = nil
                if let uid = boundary.uid { cache?.removePage(id: id, for: uid) }
            }
            self.error = WorkshopError.message(for: error)
        }
    }
    func join(generation: UUID) async throws {
        guard let page, page.workshop.status == .active, page.workshop.joinPolicy != .closed,
              page.access == .none || page.access == .anonymous else { throw WorkshopError.conflict }
        let result = try await write(generation: generation) { try await self.service.join(id: self.id, identity: $0) }
        payload = WorkshopPage(surface: "workshop", access: result.joined ? .active : .pending, workshop: page.workshop, apps: [])
        loadedBoundary = access.boundary
        notice = result.joined ? "已加入工坊" : "申请已提交，等待坊主审批"
        await refresh()
    }
    func leave(generation: UUID) async throws {
        guard let page, page.access == .active else { throw WorkshopError.conflict }
        _ = try await write(generation: generation) { try await self.service.leave(id: self.id, identity: $0) }
        payload = WorkshopPage(surface: "workshop", access: .none, workshop: page.workshop, apps: [])
        loadedBoundary = access.boundary; notice = "已离开工坊"
        if let uid = access.boundary.uid { cache?.removePage(id: id, for: uid) }
    }

    private func write<Result>(generation: UUID, operation: (AuthorizedAccount) async throws -> Result) async throws -> Result {
        guard access.boundary.generation == generation else { throw WorkshopError.identityChanged }
        guard !isWriting else { throw WorkshopError.throttled }
        let boundary = access.boundary, requestID = UUID()
        loadID = UUID(); isLoading = false; writeID = requestID; isWriting = true; error = nil; notice = nil
        defer { if writeID == requestID { isWriting = false; writeID = nil } }
        let result = try await access.perform(boundary: boundary, action: operation)
        guard writeID == requestID else { throw WorkshopError.identityChanged }
        return result
    }
}
