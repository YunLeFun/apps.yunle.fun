import XCTest
@testable import YunleFun

@MainActor
final class BrowsingHistoryTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func testRevisitMovesToFrontWithoutChangingHome() {
        let library = HomeLibrary(directory: directory)
        let history = library.browsingHistory
        let app = CloudApplication(id: "one", name: "一")
        library.onUserChange = { XCTFail("Detail views must not schedule home sync") }
        history.record(app)
        history.record(CloudApplication(id: "two", name: "二"))
        history.record(app)
        XCTAssertEqual(history.visits.map(\.name), ["一", "二"])
        XCTAssertTrue(library.snapshot.recentIDs.isEmpty)
        XCTAssertFalse(library.snapshot.hasPendingChanges)
        XCTAssertEqual(HomeLibrary(directory: directory).browsingHistory.visits, history.visits)
    }

    func testHistoryIsExcludedFromBackupAndDoesNotStoreLaunchDetails() throws {
        let history = BrowsingHistory(directory: directory)
        history.activate("test-user")
        history.record(CloudApplication(id: "one", name: "一", websiteUrl: "https://example.com/private"))
        let attributes = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(attributes.isExcludedFromBackup, true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(files.first)
        XCTAssertFalse(file.lastPathComponent.contains("test-user"))
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(contents.contains("example.com"))
        XCTAssertFalse(contents.contains("test-user"))
    }

    func testScopesPauseDeletionAndClear() throws {
        let library = HomeLibrary(directory: directory)
        let history = library.browsingHistory
        let app = CloudApplication(id: "one", name: "一")
        history.record(app)
        history.setEnabled(false)
        library.activateAccount("alice")
        XCTAssertTrue(history.enabled)
        XCTAssertTrue(history.visits.isEmpty)
        history.record(app)
        history.record(CloudApplication(id: "one", name: "作者版本", personalMarketOwnerLogin: "author"))
        XCTAssertEqual(history.visits.count, 2)
        history.remove(try XCTUnwrap(history.visits.first).id)
        XCTAssertEqual(history.visits.map(\.name), ["一"])
        library.activateAccount("bob")
        XCTAssertTrue(history.visits.isEmpty)
        library.activateAccount(nil)
        XCTAssertFalse(history.enabled)
        history.record(CloudApplication(id: "two", name: "二"))
        XCTAssertEqual(history.visits.map(\.name), ["一"])
        history.clear()
        library.activateAccount("alice")
        XCTAssertEqual(history.visits.map(\.name), ["一"])
        library.activateAccount(nil)
        XCTAssertTrue(history.visits.isEmpty)
        XCTAssertFalse(history.enabled)
    }

    func testOnlyLastHundredPublicDetailsAreKept() {
        let history = HomeLibrary(directory: directory).browsingHistory
        for i in 0...100 { history.record(CloudApplication(id: String(i), name: String(i))) }
        history.record(CloudApplication(id: "private", name: "私有", isPublic: false))
        history.record(CloudApplication(id: "workshop", name: "工坊", accessWorkshopID: "workshop"))
        history.record(CloudApplication(id: "owner", name: "预览", accessOwnerID: "owner"))
        history.record(CloudApplication(id: "removed", name: "下架", isUnavailable: true))
        XCTAssertEqual(history.visits.count, 100)
        XCTAssertEqual(history.visits.first?.name, "100")
        XCTAssertEqual(history.visits.last?.name, "1")
    }
}
