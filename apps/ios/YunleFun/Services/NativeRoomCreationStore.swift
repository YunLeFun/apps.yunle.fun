import Combine
import CryptoKit
import Foundation

@MainActor
final class NativeRoomCreationStore: ObservableObject {
    @Published private(set) var operation: NativeRoomCreationOperation?
    @Published private(set) var isCreating = false
    @Published private(set) var error: String?
    @Published private(set) var needsConsent = false
    @Published private(set) var capacityStatus: NativeRoomCapacityStatus?
    @Published private(set) var isCheckingCapacity = false
    private let access: AccountRequestAccess<NativeRoomCreationError>
    private let boundary: AccountRequestBoundary
    private let service: NativeRoomCreating
    private let defaults: UserDefaults
    private let journalKey: String

    init(accounts: IdentityScopedAccountAuthorizing, service: NativeRoomCreating = NativeRoomCreationService(), defaults: UserDefaults = .standard) {
        access = AccountRequestAccess(accounts: accounts); boundary = access.boundary
        self.service = service; self.defaults = defaults
        let scope = SHA256.hash(data: Data((boundary.uid ?? "guest").utf8)).map { String(format: "%02x", $0) }.joined()
        journalKey = "games.roomCreation.v1." + scope
        if let data = defaults.data(forKey: journalKey), data.count <= 4096,
           let value = try? JSONDecoder().decode(NativeRoomCreationOperation.self, from: data),
           (try? value.draft.payload()) != nil,
           value.inviteCode.map({ (try? NativeGameRoomIntent(input: $0)) != nil }) ?? true { operation = value }
    }

    func refreshCapacity() async {
        guard operation == nil, !isCheckingCapacity, boundary.uid != nil, access.isCurrent(boundary),
              NativeGameHostEnvironment.previewOrigin == nil else { return }
        isCheckingCapacity = true
        defer { isCheckingCapacity = false }
        do {
            let status = try await access.perform(boundary: boundary) { identity in
                try await service.roomCapacityStatus(identity: identity)
            }
            guard access.isCurrent(boundary), !Task.isCancelled else { return }
            capacityStatus = status
        } catch {
            // Silently fall back to standard 4-player room if entitlement check fails.
        }
    }

    func create(_ draft: NativeRoomCreationDraft, consent: Bool = false) async -> NativeGameRoomIntent? {
        guard !isCreating, access.isCurrent(boundary), boundary.uid != nil else { return nil }
        if let code = operation?.inviteCode { return try? NativeGameRoomIntent(input: code) }
        if operation == nil {
            guard (try? draft.payload()) != nil else { error = NativeRoomCreationError.invalidInput.localizedDescription; return nil }
            operation = .init(key: UUID(), draft: draft)
            save()
        }
        guard let operation else { return nil }
        isCreating = true; error = nil; needsConsent = false
        defer { isCreating = false }
        do {
            let room = try await access.perform(boundary: boundary) { identity in
                try await service.create(operation.draft, key: operation.key, identity: identity, consent: consent,
                    isCurrent: { [access, boundary] in await MainActor.run { access.isCurrent(boundary) } })
            }
            self.operation?.inviteCode = room.inviteCode; save()
            return room
        } catch {
            guard access.isCurrent(boundary), !Task.isCancelled else { return nil }
            if operation.draft.roomCapacity == 8, error as? NativeRoomCreationError == .forbidden {
                self.operation = nil
                defaults.removeObject(forKey: journalKey)
                self.error = "无法创建八人房，请确认会员权益和账号状态，或使用标准四人房重试。"
                return nil
            }
            needsConsent = error as? NativeRoomCreationError == .consentRequired
            self.error = (error as? NativeRoomCreationError)?.localizedDescription ?? NativeRoomCreationError.unavailable.localizedDescription
            return nil
        }
    }

    func startAnother() {
        guard !isCreating, operation?.inviteCode != nil, access.isCurrent(boundary) else { return }
        operation = nil; error = nil; needsConsent = false; defaults.removeObject(forKey: journalKey)
    }
    private func save() { if let operation, let data = try? JSONEncoder().encode(operation) { defaults.set(data, forKey: journalKey) } }
}
