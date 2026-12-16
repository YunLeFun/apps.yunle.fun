@_spi(Host) import YunleFeedback
import Combine
import CryptoKit
import Foundation
import SwiftUI

@MainActor
final class DiagnosticLogStore: ObservableObject {
    // Rotate the buffer itself so late responses cannot enter a new session.
    static private(set) var failures = FeedbackFailures(host: "api.yunle.fun")
    @Published private(set) var entries: [DiagnosticLogEntry] = []
    @Published private(set) var accountID: String?
    @Published private(set) var scopeGeneration = UUID()
    @Published private(set) var storageError: String?
    private let directory: URL
    private let now: () -> Date
    private let deferDiskWrites: Bool
    private let writeQueue: DispatchQueue?
    private let writeGate: WriteGate?
    private var pendingWrite: DispatchWorkItem?
    private var storageBlocked = false
    // Preserve the larger legacy read limit, but bound newly written partitions.
    private static let partitionBudget = 128 * 1024
    private static let maximumFileBytes = 8 * 1024 * 1024

    init(directory: URL? = nil, now: @escaping () -> Date = Date.init, deferDiskWrites: Bool = false) {
        self.directory = (directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DiagnosticLogs", isDirectory: true)).standardizedFileURL
        self.now = now
        self.deferDiskWrites = deferDiskWrites
        if deferDiskWrites {
            self.writeQueue = DispatchQueue(label: "fun.yunle.apps.diagnostic-logs", qos: .utility)
            self.writeGate = WriteGate()
        } else {
            self.writeQueue = nil
            self.writeGate = nil
        }
        activateAccount(nil)
    }

    deinit {
        pendingWrite?.cancel()
        writeGate?.advanceGeneration()
    }

    func activateAccount(_ id: String?) {
        // Publish no old partition while changing the upload boundary. A to B
        // to A invalidates a previously frozen confirmation, even for one UID.
        // Flush the old partition before swapping identities, even inside the debounce window.
        if let pendingWrite {
            writeQueue?.sync {
                if pendingWrite.wait(timeout: .now()) == .timedOut {
                    pendingWrite.perform()
                    pendingWrite.cancel()
                }
            }
        }
        pendingWrite = nil
        writeGate?.advanceGeneration()
        Self.failures = FeedbackFailures(host: "api.yunle.fun")
        entries = []; accountID = id; scopeGeneration = UUID()
        storageError = nil; storageBlocked = false
        do {
            let file = try Self.checkedDirectory(directory, create: false).appendingPathComponent(scopeKey + ".json")
            guard try Self.inspectFile(file) else { return }
            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: file))
            guard envelope.version == 1, envelope.scope == scopeKey else { throw StorageFailure.invalid }
            entries = normalized(envelope.entries, fromDisk: true)
            // Rewrite the strict projection after pruning/redaction; unknown
            // fields from a modified file must not survive on disk.
            persist()
        } catch {
            if Self.isMissing(error) { return }
            storageBlocked = true
            storageError = "无法读取已保存的诊断日志。原文件已保留，新记录暂时仅保存在内存；可清除本地日志后重试。"
        }
    }

    func record(_ level: DiagnosticLogLevel, message: String) {
        let timestamp = now().timeIntervalSince1970 * 1000
        guard timestamp.isFinite else { return }
        let redacted = DiagnosticText.redact(message)
        guard !redacted.isEmpty else { return }
        if let last = entries.last, last.message == redacted, last.level == level,
           timestamp >= last.timestamp, timestamp - last.timestamp < 10_000 { return }
        entries = normalized(entries + [DiagnosticLogEntry(level: level, message: redacted, timestamp: timestamp.rounded(.towardZero))])
        persist()
    }

    func feedbackSnapshot(includeRequests: Bool = false) -> FeedbackDiagnostics? {
        let current = now()
        let end = current.timeIntervalSince1970 * 1000
        let events = select(startTime: end - 900_000, endTime: end)
        return FeedbackDiagnostics(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            events: events.map { .init(code: $0.message, time: Int64($0.timestamp)) }
                + (includeRequests ? Self.failures.events(scope: "www") : []),
            allowed: ["network.request.failed", "app.launched", "account.scope.activated", "feedback.share.storage.unavailable",
                      "game.launch.failed", "game.ready", "runtime.app.unavailable", "runtime.session.opened",
                      "catalog.updated", "catalog.load.failed", "runtime.operation.failed", "app.foregrounded",
                      "home.sync.idle", "home.sync.syncing", "home.sync.failed", "home.sync.conflict"],
            now: current)
    }

    func clear() {
        pendingWrite?.cancel()
        pendingWrite = nil
        writeGate?.advanceGeneration()
        writeQueue?.sync {}
        Self.failures = FeedbackFailures(host: "api.yunle.fun")
        entries = []; scopeGeneration = UUID()
        do {
            let file = try Self.checkedDirectory(directory, create: false).appendingPathComponent(scopeKey + ".json")
            // Removing our own leaf symlink does not follow or erase its target.
            if try leafExists(file) { try FileManager.default.removeItem(at: file) }
            storageBlocked = false; storageError = nil
        } catch {
            if Self.isMissing(error) { storageBlocked = false; storageError = nil; return }
            storageBlocked = true
            storageError = "本次会话的诊断日志已清空，但未能清除已保存的文件，重新启动后可能再次出现。请稍后重试清除。"
        }
    }

    /// A pure projection suitable for SwiftUI body and frozen confirmations.
    /// Expiration here never publishes state or performs a disk write.
    func select(startTime: Double, endTime: Double) -> [DiagnosticLogEntry] {
        guard startTime.isFinite, endTime.isFinite, startTime <= endTime else { return [] }
        return normalized(entries).filter { $0.timestamp >= startTime && $0.timestamp <= endTime }
    }

    private var scopeKey: String {
        guard let accountID else { return "guest" }
        return "account-" + SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func normalized(_ values: [DiagnosticLogEntry], fromDisk: Bool = false) -> [DiagnosticLogEntry] {
        let current = now().timeIntervalSince1970 * 1000
        guard current.isFinite else { return [] }
        let earliest = current - DiagnosticLimits.retentionMilliseconds
        let latest = current + DiagnosticLimits.futureClockSkewMilliseconds
        let sorted = Array(values.enumerated().compactMap { index, entry -> (Int, DiagnosticLogEntry)? in
            guard entry.timestamp.isFinite else { return nil }
            let timestamp = entry.timestamp.rounded(.towardZero)
            guard timestamp >= earliest, timestamp <= latest else { return nil }
            let message = fromDisk ? DiagnosticText.redact(entry.message) : entry.message
            guard !message.isEmpty else { return nil }
            return (index, DiagnosticLogEntry(level: entry.level, message: message, timestamp: timestamp))
        }.sorted { left, right in
            left.1.timestamp == right.1.timestamp ? left.0 < right.0 : left.1.timestamp < right.1.timestamp
        }.suffix(DiagnosticLimits.maximumEntries).map(\.1))
        // Account for JSON escaping only when the worst-case size would exceed the budget.
        let remaining = Self.partitionBudget - 256
        if sorted.reduce(0, { $0 + 96 + $1.message.utf8.count * 6 }) <= remaining { return sorted }
        let encoder = JSONEncoder()
        var bytes = 0
        for (index, entry) in sorted.enumerated().reversed() {
            guard let data = try? encoder.encode(entry) else { return [] }
            bytes += data.count + 1
            if bytes > remaining { return Array(sorted.dropFirst(index + 1)) }
        }
        return sorted
    }

    private func persist() {
        guard !storageBlocked else { return }
        guard deferDiskWrites, let writeQueue, let writeGate else {
            do {
                try Self.writeEnvelope(entries: entries, scopeKey: scopeKey, directory: directory)
                storageError = nil
            } catch {
                storageError = "诊断日志暂未保存到此设备。本次会话的记录仍保留在内存中，可稍后重试。"
            }
            return
        }
        pendingWrite?.cancel()
        let snapshotEntries = entries
        let scope = scopeKey
        let dir = directory
        let token = writeGate.nextWrite()
        let work = DispatchWorkItem { [weak self] in
            guard writeGate.isCurrent(generation: token.generation, sequence: token.sequence) else { return }
            do {
                try Self.writeEnvelope(entries: snapshotEntries, scopeKey: scope, directory: dir)
                Task { @MainActor [weak self] in
                    guard let self, self.writeGate?.isCurrent(generation: token.generation, sequence: token.sequence) == true else { return }
                    if self.storageError != nil { self.storageError = nil }
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, self.writeGate?.isCurrent(generation: token.generation, sequence: token.sequence) == true else { return }
                    self.storageError = "诊断日志暂未保存到此设备。本次会话的记录仍保留在内存中，可稍后重试。"
                }
            }
        }
        pendingWrite = work
        writeQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private nonisolated static func writeEnvelope(entries: [DiagnosticLogEntry], scopeKey: String, directory: URL) throws {
        let file = try checkedDirectory(directory, create: true).appendingPathComponent(scopeKey + ".json")
        _ = try inspectFile(file)
        let data = try JSONEncoder().encode(Envelope(version: 1, scope: scopeKey, entries: entries))
        guard data.count <= partitionBudget else { throw StorageFailure.invalid }
        try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    /// Resolve the system-managed home prefix once, then refuse symbolic links
    /// in every app-controlled component, including a missing leaf's parents.
    private nonisolated static func checkedDirectory(_ directory: URL, create: Bool) throws -> URL {
        let requested = directory.pathComponents
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
        let homeParts = home.pathComponents
        let insideHome = requested.starts(with: homeParts)
        var current = insideHome ? home.resolvingSymlinksInPath() : URL(fileURLWithPath: "/", isDirectory: true)
        let parts = insideHome ? Array(requested.dropFirst(homeParts.count)) : Array(requested.dropFirst())
        for part in parts {
            current.appendPathComponent(part, isDirectory: true)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: current.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw StorageFailure.invalid }
            } catch {
                guard isMissing(error), create else { throw error }
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
        }
        return current
    }

    @discardableResult
    private nonisolated static func inspectFile(_ file: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  size.int64Value >= 0, size.int64Value <= Int64(maximumFileBytes) else { throw StorageFailure.invalid }
            return true
        } catch {
            if isMissing(error) { return false }
            throw error
        }
    }

    private func leafExists(_ file: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let type = attributes[.type] as? FileAttributeType,
                  type == .typeRegular || type == .typeSymbolicLink else { throw StorageFailure.invalid }
            return true
        } catch {
            if Self.isMissing(error) { return false }
            throw error
        }
    }

    private nonisolated static func isMissing(_ error: Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    }
    private struct Envelope: Codable {
        let version: Int
        let scope: String
        let entries: [DiagnosticLogEntry]
    }
    private enum StorageFailure: Error { case invalid }
    private final class WriteGate: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var sequence: UInt64 = 0

        func advanceGeneration() {
            lock.lock(); defer { lock.unlock() }
            generation &+= 1
            sequence &+= 1
        }

        func nextWrite() -> (generation: UInt64, sequence: UInt64) {
            lock.lock(); defer { lock.unlock() }
            sequence &+= 1
            return (generation, sequence)
        }

        func isCurrent(generation: UInt64, sequence: UInt64) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return self.generation == generation && self.sequence == sequence
        }
    }
}

private struct DiagnosticLogStoreKey: EnvironmentKey {
    static let defaultValue: DiagnosticLogStore? = nil
}

extension EnvironmentValues {
    var diagnosticLogStore: DiagnosticLogStore? {
        get { self[DiagnosticLogStoreKey.self] }
        set { self[DiagnosticLogStoreKey.self] = newValue }
    }
}
