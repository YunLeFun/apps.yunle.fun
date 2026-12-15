import Combine
import CryptoKit
import Foundation

/// A local index of detail visits. Never persist launch URLs, credentials or a HomeConfiguration.
@MainActor
final class BrowsingHistory: ObservableObject {
    struct Visit: Codable, Identifiable, Equatable {
        struct Source: Codable, Hashable {
            let applicationID: String
            let author: String?
        }

        let id: Source
        let name: String
        let date: Date
    }

    private struct State: Codable {
        var enabled = true
        var visits: [Visit] = []
    }

    @Published private var state = State()
    @Published private(set) var error: String?
    private(set) var unreadable = false
    private let directory: URL
    private var file: URL?
    var visits: [Visit] { state.visits }
    var enabled: Bool { state.enabled }

    init(directory: URL) {
        self.directory = directory
    }

    func activate(_ accountID: String?) {
        let key = accountID.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() } ?? "guest"
        let url = directory.appendingPathComponent(key + ".json")
        file = url
        unreadable = false
        error = nil
        do {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        } catch let issue as CocoaError where issue.code == .fileReadNoSuchFile {
            state = State()
        } catch {
            unreadable = true
            state = State(enabled: false)
            self.error = "无法读取本机浏览历史。原记录已保留，可稍后重试。"
        }
    }

    func record(_ app: CloudApplication, at date: Date = Date()) {
        guard enabled, !app.id.isEmpty, app.isUnavailable != true, app.isPublic != false,
              app.accessWorkshopID == nil, app.accessOwnerID == nil,
              app.audience == nil || app.audience == "public" else { return }
        let id = Visit.Source(applicationID: app.id, author: app.personalMarketOwnerLogin)
        var next = state
        next.visits.removeAll { $0.id == id }
        next.visits.insert(Visit(id: id, name: app.name, date: date), at: 0)
        next.visits = Array(next.visits.prefix(100))
        save(next)
    }

    func setEnabled(_ enabled: Bool) {
        save(State(enabled: enabled, visits: visits))
    }

    func remove(_ id: Visit.Source) {
        save(State(enabled: enabled, visits: visits.filter { $0.id != id }))
    }

    func clear() {
        save(State(enabled: enabled), reset: true)
    }

    private func save(_ next: State, reset: Bool = false) {
        guard let file, !unreadable || reset else { return }
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
            unreadable = false
            state = next
            error = nil
        } catch {
            self.error = "未能保存浏览历史更改，请稍后重试。"
        }
    }
}
