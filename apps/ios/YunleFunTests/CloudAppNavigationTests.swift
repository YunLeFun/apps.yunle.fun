import UIKit
import XCTest
@testable import YunleFun

@MainActor
final class CloudAppNavigationTests: XCTestCase {
    private let home = ["id": "home", "title": "合集", "icon": "square.stack"]
    private let edit = ["id": "edit", "title": "编辑", "icon": "square.and.pencil"]
    private let help = ["id": "help", "title": "使用说明", "icon": "questionmark.circle"]

    private func payload(_ overrides: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = [
            "version": 1, "title": "聊天记录生成器",
            "tabs": [home, edit], "menu": [help], "selectedTab": "home",
        ]
        return base.merging(overrides) { _, replacement in replacement }
    }

    func testInvalidSchemaOrAmbiguousActionsRejectEntireConfiguration() {
        let invalid: [[String: Any]] = [
            ["version": true], ["version": "1"], ["version": 1.5], ["version": 2],
            ["appearance": NSNull()], ["appearance": true], ["appearance": "auto"],
            ["selectedTab": "missing"], ["selectedTab": "help"], ["selectedTab": NSNull()],
            ["tabs": [home]], ["tabs": [home, home]], ["menu": [help, help]], ["menu": [edit]],
            ["menu": NSNull()], ["menu": [NSNull()]], ["script": "ignored"],
            ["tabs": [home, edit.merging(["path": "/edit"]) { $1 }]],
            ["menu": [help.merging(["code": "open()"]) { $1 }]],
            ["menu": [["id": "help", "title": "帮助"]]],
        ]
        for change in invalid {
            XCTAssertNil(CloudAppNavigation(payload: payload(change)), "\(change)")
        }
        var missingMenu = payload()
        missingMenu.removeValue(forKey: "menu")
        XCTAssertNil(CloudAppNavigation(payload: missingMenu))
    }

    func testOptionalAppearanceFollowsHostByDefault() throws {
        let initial = try XCTUnwrap(CloudAppNavigation(payload: payload()))
        XCTAssertNil(initial.appearance)
        for style in [CloudAppNavigation.Appearance.light, .dark] {
            let value = try XCTUnwrap(CloudAppNavigation(payload: payload(["appearance": style.rawValue])))
            XCTAssertEqual(value.appearance, style)
        }
    }

    func testBoundedNamesLabelsAndItemCounts() {
        let entries = (1...12).map { ["id": "entry-\($0)", "title": "页面 \($0)", "icon": "1.circle"] }
        let tabs = Array(entries.prefix(5)), menu = Array(entries.suffix(6))
        XCTAssertNotNil(CloudAppNavigation(payload: payload(["tabs": tabs, "selectedTab": "entry-1", "menu": menu])))
        XCTAssertNil(CloudAppNavigation(payload: payload(["tabs": Array(entries.prefix(6)), "selectedTab": "entry-1"])))
        XCTAssertNil(CloudAppNavigation(payload: payload(["menu": Array(entries.prefix(7))])))
        for label in ["", "   ", "text ", "a\nb", "a\u{202E}b", "a\u{2067}b", "a\u{200B}b", "https://example.com", "<b>", String(repeating: "页", count: 33)] {
            XCTAssertNil(CloudAppNavigation(payload: payload(["title": label])))
        }
        for change in [
            ["id": "../edit"], ["id": "run()"], ["id": "edit\n"], ["id": String(repeating: "a", count: 33)],
            ["title": String(repeating: "页", count: 13)], ["title": "a\u{0000}b"],
            ["icon": ""], ["icon": "square..stack"], ["icon": "a/b"], ["icon": String(repeating: "a", count: 65)],
        ] {
            let other = edit.merging(change) { $1 }
            XCTAssertNil(CloudAppNavigation(payload: payload(["tabs": [home, other]])), "\(change)")
        }
    }

    func testTabSelectionWaitsForConfirmedRouteAndReusesControls() throws {
        let initial = try XCTUnwrap(CloudAppNavigation(payload: payload()))
        var events: [String] = []
        let controls = CloudAppControls(configuration: initial) { events.append("\($0):\($1)") }
        let bar = controls.tabBar
        let items = try XCTUnwrap(bar.items)
        XCTAssertEqual(items.map(\.title), ["合集", "编辑"])
        XCTAssertTrue(bar.selectedItem === items[0])
        bar.selectedItem = items[1]
        bar.delegate?.tabBar?(bar, didSelect: items[1])
        XCTAssertEqual(events, ["tab:edit"])
        XCTAssertTrue(bar.selectedItem === items[0])
        let confirmed = try XCTUnwrap(CloudAppNavigation(payload: payload(["selectedTab": "edit"])))
        XCTAssertTrue(controls.updateSelection(confirmed))
        XCTAssertTrue(controls.tabBar === bar)
        XCTAssertTrue(bar.selectedItem === items[1])
        XCTAssertTrue(controls.updateSelection(initial))
        XCTAssertTrue(bar.selectedItem === items[0])
        XCTAssertEqual(events, ["tab:edit"], "Programmatic route changes must not trigger navigation")
        let different = try XCTUnwrap(CloudAppNavigation(payload: payload(["menu": []])))
        XCTAssertFalse(controls.updateSelection(different))
        XCTAssertEqual(controls.configuration, initial)
    }

    func testMenuEventsStopWhenControlsAreReplaced() throws {
        let configuration = try XCTUnwrap(CloudAppNavigation(payload: payload()))
        var events: [String] = []
        var controls: CloudAppControls? = CloudAppControls(configuration: configuration) { events.append("\($0):\($1)") }
        let action = try XCTUnwrap(controls?.menuItem?.menu?.children.first as? UIAction)
        XCTAssertEqual(action.title, "使用说明")
        let sender = UIControl()
        sender.sendAction(action)
        XCTAssertEqual(events, ["menu:help"])
        controls = nil
        sender.sendAction(action)
        XCTAssertEqual(events, ["menu:help"])
    }

    func testNoMenuAndUnavailableSymbolFallback() throws {
        let unknown = edit.merging(["icon": "unavailable.cloud.app.symbol"]) { $1 }
        let configuration = try XCTUnwrap(CloudAppNavigation(payload: payload(["tabs": [home, unknown], "menu": []])))
        let controls = CloudAppControls(configuration: configuration) { _, _ in XCTFail("Unexpected event") }
        XCTAssertNil(controls.menuItem)
        XCTAssertNotNil(controls.tabBar.items?.last?.image)
    }
}
