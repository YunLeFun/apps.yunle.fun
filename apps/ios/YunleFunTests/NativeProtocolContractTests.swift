import XCTest
@testable import YunleFun

final class NativeProtocolContractTests: XCTestCase {
    func testNavigationContractMatchesSharedFixtures() throws {
        let valid: [String: Any] = [
            "version": 1,
            "title": "云之彼端",
            "appearance": "light",
            "selectedTab": "home",
            "tabs": [
                ["id": "home", "title": "家园", "icon": "house"],
                ["id": "lights", "title": "灯光", "icon": "lightbulb"],
            ],
            "menu": [
                ["id": "ha", "title": "连接 Home Assistant", "icon": "link"],
            ],
        ]
        XCTAssertNotNil(CloudAppNavigation(payload: valid))

        let tooFewTabs: [String: Any] = [
            "version": 1,
            "title": "家园",
            "selectedTab": "home",
            "tabs": [["id": "home", "title": "家园", "icon": "house"]],
            "menu": [],
        ]
        XCTAssertNil(CloudAppNavigation(payload: tooFewTabs))

        let duplicateAcrossTabsAndMenu: [String: Any] = [
            "version": 1,
            "title": "家园",
            "selectedTab": "home",
            "tabs": [
                ["id": "home", "title": "家园", "icon": "house"],
                ["id": "lights", "title": "灯光", "icon": "lightbulb"],
            ],
            "menu": [["id": "home", "title": "重复", "icon": "circle"]],
        ]
        XCTAssertNil(CloudAppNavigation(payload: duplicateAcrossTabsAndMenu))

        let urlInTitle: [String: Any] = [
            "version": 1,
            "title": "https://evil.example",
            "selectedTab": "home",
            "tabs": [
                ["id": "home", "title": "家园", "icon": "house"],
                ["id": "lights", "title": "灯光", "icon": "lightbulb"],
            ],
            "menu": [],
        ]
        XCTAssertNil(CloudAppNavigation(payload: urlInTitle))
    }

    func testBarPositionIsEitherAnEdgeOrALegacyFrame() throws {
        let items: [[String: Any]] = [
            ["id": "all", "title": "全屋", "selected": true],
            ["id": "den", "title": "书房", "selected": false],
        ]
        func parse(_ position: [String: Any]) -> CloudAppBar? {
            var payload = position
            payload["kind"] = "segments"
            payload["items"] = items
            return CloudAppBar(payload)
        }
        let rect = ["x": 12, "y": 50, "width": 352, "height": 48]
        XCTAssertEqual(parse(["placement": "top"])?.position, .top)
        XCTAssertEqual(parse(["placement": "bottom"])?.position, .bottom)
        XCTAssertEqual(parse(["frame": rect])?.position, .frame(CGRect(x: 12, y: 50, width: 352, height: 48)))
        XCTAssertNil(parse([:]))
        XCTAssertNil(parse(["placement": "middle"]))
        XCTAssertNil(parse(["placement": true]))
        XCTAssertNil(parse(["placement": "top", "frame": rect]))
        XCTAssertNil(parse(["placement": "bottom", "url": "https://example.org"]))
    }

    func testPanelContractMatchesSharedFixtures() throws {
        let validPanel: [String: Any] = [
            "version": 1,
            "id": "lights",
            "title": "分区灯光",
            "subtitle": "模拟模式",
            "preferredHeight": 280,
            "sections": [
                [
                    "title": "快捷控制",
                    "rows": [
                        ["kind": "action", "id": "reset", "title": "恢复默认", "icon": "arrow.counterclockwise", "selected": false],
                        [
                            "kind": "choice",
                            "id": "mode",
                            "title": "模式",
                            "options": [
                                ["id": "auto", "title": "自动"],
                                ["id": "on", "title": "全开"],
                            ],
                            "value": "auto",
                        ],
                        ["kind": "slider", "id": "level", "title": "亮度", "min": 10, "max": 100, "step": 5, "value": 75],
                    ],
                ],
            ],
        ]
        XCTAssertNotNil(CloudAppPanel(payload: validPanel))

        let sliderOffStep: [String: Any] = [
            "version": 1,
            "id": "lights",
            "title": "灯光",
            "sections": [
                ["rows": [["kind": "slider", "id": "level", "title": "亮度", "min": 0, "max": 100, "step": 5, "value": 7]]],
            ],
        ]
        XCTAssertNil(CloudAppPanel(payload: sliderOffStep))

        let heightOutOfRange: [String: Any] = [
            "version": 1,
            "id": "lights",
            "title": "灯光",
            "preferredHeight": 120,
            "sections": [
                ["rows": [["kind": "action", "id": "a", "title": "测试", "icon": "circle", "selected": false]]],
            ],
        ]
        XCTAssertNil(CloudAppPanel(payload: heightOutOfRange))
    }

    func testActionSheetContractMatchesSharedFixtures() throws {
        let validSheet: [String: Any] = [
            "version": 1,
            "title": "洗衣机操作",
            "message": "请选择要执行的操作",
            "cancelTitle": "取消",
            "actions": [
                ["id": "soakDry", "title": "一键浸泡 + 烘干", "icon": "washer", "destructive": false, "disabled": false],
                ["id": "unbind", "title": "解除绑定", "icon": "trash", "destructive": true, "disabled": false],
            ],
        ]
        let parsed = try XCTUnwrap(CloudAppActionSheet(payload: validSheet))
        XCTAssertEqual(parsed.actions.count, 2)
        XCTAssertTrue(parsed.actions[1].destructive)

        let empty: [String: Any] = ["version": 1, "title": "空菜单", "actions": []]
        XCTAssertNil(CloudAppActionSheet(payload: empty))

        let duplicate: [String: Any] = [
            "version": 1,
            "title": "重复项",
            "actions": [
                ["id": "dup", "title": "一", "destructive": false, "disabled": false],
                ["id": "dup", "title": "二", "destructive": false, "disabled": false],
            ],
        ]
        XCTAssertNil(CloudAppActionSheet(payload: duplicate))

        let tooMany = (1...9).map { ["id": "a\($0)", "title": "\($0)", "destructive": false, "disabled": false] }
        XCTAssertNil(CloudAppActionSheet(payload: ["version": 1, "title": "过多操作", "actions": tooMany]))

        let unsafeCancel: [String: Any] = [
            "version": 1,
            "title": "操作",
            "cancelTitle": "bad/label",
            "actions": [["id": "ok", "title": "确认", "destructive": false, "disabled": false]],
        ]
        XCTAssertNil(CloudAppActionSheet(payload: unsafeCancel))
    }

    func testConfirmDialogContractMatchesSharedFixtures() throws {
        let withMessage: [String: Any] = [
            "version": 1,
            "title": "清除 HA 连接",
            "message": "确定清除本机保存的 Home Assistant 地址与令牌？",
            "confirmTitle": "确认清除",
            "cancelTitle": "取消",
            "destructive": true,
        ]
        let parsed = try XCTUnwrap(CloudAppConfirmDialog(payload: withMessage))
        XCTAssertTrue(parsed.destructive)
        XCTAssertEqual(parsed.confirmTitle, "确认清除")

        let minimal: [String: Any] = [
            "version": 1,
            "title": "启用远程控制",
            "confirmTitle": "确定",
            "destructive": false,
        ]
        XCTAssertNotNil(CloudAppConfirmDialog(payload: minimal))

        XCTAssertNil(CloudAppConfirmDialog(payload: ["version": 1, "title": "标题", "confirmTitle": "", "destructive": false]))
        XCTAssertNil(CloudAppConfirmDialog(payload: ["version": 1, "title": "标题", "confirmTitle": "<script>", "destructive": false]))
        XCTAssertNil(CloudAppConfirmDialog(payload: ["version": 1, "title": "标题", "message": "第一行\n第二行", "confirmTitle": "确定", "destructive": false]))
    }

    func testBridgeAdvertisesExpectedOverlayScriptMethods() {
        XCTAssertTrue(YunleHostBridgeScript.source.contains("showActionSheet"))
        XCTAssertTrue(YunleHostBridgeScript.source.contains("showConfirm"))
    }
}
