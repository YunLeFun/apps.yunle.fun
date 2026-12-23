import Combine
import Foundation

@MainActor
final class NativeRecentRoomStore: ObservableObject {
    @Published private(set) var rooms: [NativeRecentRoom] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let service: NativeRecentRoomServing
    private let minimumRefreshInterval: TimeInterval
    private var accountID: String?
    private var lastLoadedAt: Date?
    private var generation = UUID()
    private var inFlight: Task<Void, Never>?

    init(service: NativeRecentRoomServing = NativeRoomCreationService(),
         minimumRefreshInterval: TimeInterval = 30) {
        self.service = service
        self.minimumRefreshInterval = minimumRefreshInterval
    }

    func activate(accountID: String?) {
        guard self.accountID != accountID else { return }
        inFlight?.cancel()
        inFlight = nil
        generation = UUID()
        self.accountID = accountID
        rooms = []
        error = nil
        lastLoadedAt = nil
        isLoading = false
    }

    func refresh(accounts: IdentityScopedAccountAuthorizing, force: Bool = false, now: Date = Date()) async {
        guard NativeGameHostEnvironment.previewOrigin == nil else { return }
        let uid = accounts.user?.id
        if uid != accountID {
            activate(accountID: uid)
        }
        guard uid != nil else { return }
        if !force, let lastLoadedAt, now.timeIntervalSince(lastLoadedAt) < minimumRefreshInterval {
            return
        }
        if let inFlight {
            await inFlight.value
            return
        }

        let currentGeneration = generation
        let access = AccountRequestAccess<NativeRecentRoomError>(accounts: accounts)
        let boundary = access.boundary
        isLoading = true
        error = nil

        let task = Task { [weak self] in
            defer {
                if let self, self.generation == currentGeneration {
                    self.isLoading = false
                    self.inFlight = nil
                }
            }
            do {
                let fetched = try await access.perform(boundary: boundary) { [service] identity in
                    try await service.recentRooms(limit: 10, identity: identity)
                }
                guard let self, self.generation == currentGeneration, access.isCurrent(boundary), !Task.isCancelled else { return }
                self.rooms = fetched
                self.lastLoadedAt = now
                self.error = nil
            } catch {
                guard let self, self.generation == currentGeneration, access.isCurrent(boundary), !Task.isCancelled else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                if let recentError = error as? NativeRecentRoomError, recentError == .unauthorized {
                    return
                }
                if self.rooms.isEmpty {
                    self.error = (error as? LocalizedError)?.errorDescription ?? NativeRecentRoomError.unavailable.localizedDescription
                }
            }
        }
        inFlight = task
        await task.value
    }
}
