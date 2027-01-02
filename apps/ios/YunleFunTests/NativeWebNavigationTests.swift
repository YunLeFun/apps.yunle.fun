import Darwin
import Network
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import YunleFun

@MainActor
final class NativeWebNavigationTests: XCTestCase {
    func testHostBridgeOffersExternalSessionsWithoutIssuingCodes() {
        XCTAssertFalse(YunleHostBridgeScript.source.contains("authorize:"))
        XCTAssertTrue(YunleHostBridgeScript.source.contains("openAuthSession:"))
    }

    func testGameInteractionSwitchesApplyIndependentlyWithoutReloading() async throws {
        let fixture = try await Fixture(gameInteractions: true)
        defer { fixture.close() }
        _ = try await fixture.webView.callAsyncJavaScript("""
            window.gameProgress = 'still-playing';
            const frame = document.createElement('iframe');
            frame.id = 'game-policy-frame';
            frame.srcdoc = '<html><body><p style="user-select:text;-webkit-user-select:text">棋盘</p></body></html>';
            const loaded = new Promise(resolve => frame.onload = resolve);
            document.body.appendChild(frame);
            await loaded;
            """, arguments: [:], in: nil, contentWorld: .page)
        let scriptCount = fixture.webView.configuration.userContentController.userScripts.count
        let cases = [WebGameInteractionSettings(allowsPageBounce: true, allowsLongPress: false),
                     WebGameInteractionSettings(allowsPageBounce: false, allowsLongPress: true),
                     WebGameInteractionSettings(allowsDoubleTapZoom: true),
                     WebGameInteractionSettings(allowsPageBounce: true, allowsLongPress: true, allowsDoubleTapZoom: true),
                     WebGameInteractionSettings()]
        for settings in cases {
            fixture.browser.gameInteractionSettings = settings
            let state = try await fixture.interactionState()
            XCTAssertEqual(fixture.webView.scrollView.bounces, settings.allowsPageBounce)
            XCTAssertEqual(fixture.webView.allowsLinkPreview, settings.allowsLongPress)
            XCTAssertEqual(state["boardSelection"] as? String, settings.allowsLongPress ? "text" : "none")
            XCTAssertEqual(state["boardCallout"] as? String, settings.allowsLongPress ? "default" : "none")
            XCTAssertEqual(state["overscroll"] as? String, settings.allowsPageBounce ? "auto" : "none")
            XCTAssertEqual(state["inputValue"] as? String, "ABC234")
            XCTAssertEqual(state["rootTouchAction"] as? String, settings.allowsDoubleTapZoom ? "auto" : "manipulation")
            XCTAssertEqual(state["captionTouchAction"] as? String, settings.allowsDoubleTapZoom ? "auto" : "manipulation")
            XCTAssertEqual(state["boardTouchAction"] as? String, "none", "A game can still handle its own board gestures")
            XCTAssertEqual(state["captionDoubleTapPrevented"] as? Bool, !settings.allowsDoubleTapZoom)
            XCTAssertEqual(state["captionDblClickPrevented"] as? Bool, !settings.allowsDoubleTapZoom)
            XCTAssertEqual(state["buttonDoubleTapPrevented"] as? Bool, false)
            let frameState = try await fixture.webView.callAsyncJavaScript("""
                const frame = document.getElementById('game-policy-frame');
                const expectedSelection = allowsLongPress ? 'text' : 'none';
                const expectedTouch = allowsDoubleTapZoom ? 'auto' : 'manipulation';
                let state;
                for (let attempt = 0; attempt < 50; attempt++) {
                  const win = frame.contentWindow;
                  const doc = frame.contentDocument;
                  const paragraph = doc.querySelector('p');
                  state = [win.getComputedStyle(paragraph).webkitUserSelect,
                           win.getComputedStyle(doc.documentElement).touchAction,
                           win.getComputedStyle(paragraph).touchAction];
                  if (state[0] === expectedSelection && state[1] === expectedTouch && state[2] === expectedTouch) break;
                  await new Promise(resolve => setTimeout(resolve, 20));
                }
                return state;
                """, arguments: ["allowsLongPress": settings.allowsLongPress, "allowsDoubleTapZoom": settings.allowsDoubleTapZoom], in: nil, contentWorld: .page)
            XCTAssertEqual(frameState as? [String], [
                settings.allowsLongPress ? "text" : "none",
                settings.allowsDoubleTapZoom ? "auto" : "manipulation",
                settings.allowsDoubleTapZoom ? "auto" : "manipulation",
            ])
            let progress = try await fixture.webView.evaluateJavaScript("window.gameProgress")
            XCTAssertEqual(progress as? String, "still-playing")
            XCTAssertEqual(fixture.webView.configuration.userContentController.userScripts.count, scriptCount)
            _ = try await fixture.environment()
        }
        fixture.browser.gameInteractionSettings = WebGameInteractionSettings(allowsPageBounce: true, allowsLongPress: true, allowsDoubleTapZoom: true)
        try await fixture.load(title: "enabled")
        let enabled = try await fixture.interactionState()
        XCTAssertEqual(enabled["rootTouchAction"] as? String, "auto")
        XCTAssertEqual(enabled["captionTouchAction"] as? String, "auto")
        XCTAssertEqual(enabled["captionDoubleTapPrevented"] as? Bool, false)
        XCTAssertEqual(enabled["boardSelection"] as? String, "text")
        XCTAssertEqual(enabled["overscroll"] as? String, "auto")
    }

    func testGameInteractionPolicyPreservesScrollingAndEditingAcrossNavigation() async throws {
        let fixture = try await Fixture(gameInteractions: true)
        defer { fixture.close() }
        XCTAssertFalse(fixture.webView.scrollView.bounces)
        XCTAssertFalse(fixture.webView.scrollView.alwaysBounceVertical)
        XCTAssertFalse(fixture.webView.allowsLinkPreview)
        XCTAssertTrue(fixture.webView.scrollView.isScrollEnabled)
        XCTAssertTrue(fixture.webView.configuration.preferences.isTextInteractionEnabled)

        for title in ["first", "second"] {
            if title != "first" { try await fixture.load(title: title) }
            let state = try await fixture.interactionState()
            XCTAssertEqual(state["rootTouchAction"] as? String, "manipulation")
            XCTAssertEqual(state["captionTouchAction"] as? String, "manipulation")
            XCTAssertEqual(state["captionDoubleTapPrevented"] as? Bool, true)
            XCTAssertEqual(state["captionDblClickPrevented"] as? Bool, true)
            XCTAssertEqual(state["buttonDoubleTapPrevented"] as? Bool, false)
            XCTAssertEqual(state["boardSelection"] as? String, "none")
            XCTAssertEqual(state["boardCallout"] as? String, "none")
            XCTAssertEqual(state["overscroll"] as? String, "none")
            XCTAssertEqual(state["imageDrag"] as? String, "none")
            XCTAssertEqual(state["editableSelections"] as? [String], ["text", "text", "text", "text"])
            XCTAssertEqual(state["inputCallout"] as? String, "default")
            XCTAssertEqual(state["inputValue"] as? String, "ABC234")
            XCTAssertEqual(state["selectedText"] as? String, "ABC")
            XCTAssertGreaterThan(try XCTUnwrap(state["scrollY"] as? Double), 0, "\(title): \(state)")
        }
    }

    func testOrdinaryWebApplicationKeepsBrowserInteractions() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        XCTAssertTrue(fixture.webView.scrollView.bounces)
        XCTAssertTrue(fixture.webView.allowsLinkPreview)
        let state = try await fixture.interactionState()
        XCTAssertEqual(state["rootTouchAction"] as? String, "auto")
        XCTAssertEqual(state["captionTouchAction"] as? String, "auto")
        XCTAssertEqual(state["captionDoubleTapPrevented"] as? Bool, false)
        XCTAssertEqual(state["captionDblClickPrevented"] as? Bool, false)
        XCTAssertEqual(state["buttonDoubleTapPrevented"] as? Bool, false)
        XCTAssertEqual(state["boardSelection"] as? String, "text")
        XCTAssertEqual(state["boardCallout"] as? String, "default")
        XCTAssertEqual(state["overscroll"] as? String, "auto")
        XCTAssertEqual(state["inputValue"] as? String, "ABC234")
        XCTAssertGreaterThan(try XCTUnwrap(state["scrollY"] as? Double), 0)
    }

    func testCloudAppNavigationBridgeAndDocumentLifetime() async throws {
        let launch = try XCTUnwrap(URL(string: "https://chat.yunyoujun.cn/user"))
        let fixture = try await Fixture(baseURL: launch)
        defer { fixture.close() }
        fixture.browser.url = launch
        let web = fixture.webView
        let initialFrame = web.frame
        let installed = try await web.callAsyncJavaScript("""
            if (!await window.ylf.canIUse('setAppNavigation')) return false;
            window.events = [];
            window.addEventListener('ylf:navigation', e => {
              window.events.push(e.detail.kind + ':' + e.detail.id);
            });
            window.options = {
              version: 1, title: '聊天记录生成器', selectedTab: 'edit', appearance: 'dark',
              tabs: [
                {id: 'library', title: '合集', icon: 'square.stack'},
                {id: 'edit', title: '编辑', icon: 'square.and.pencil'},
                {id: 'random', title: '随机', icon: 'shuffle'},
                {id: 'settings', title: '设置', icon: 'gearshape'}
              ],
              menu: [{id: 'help', title: '使用说明', icon: 'questionmark.circle'}]
            };
            return await window.ylf.setAppNavigation(window.options);
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(installed as? Bool, true)
        XCTAssertEqual(fixture.navigation.navigationBar.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(fixture.browser.preferredStatusBarStyle, .lightContent)
        let bar = try XCTUnwrap(fixture.browser.view.subviews.compactMap { $0 as? UITabBar }.first)
        XCTAssertEqual(bar.selectedItem?.title, "编辑")
        XCTAssertEqual(fixture.browser.navigationItem.title, "聊天记录生成器")
        XCTAssertGreaterThan(bar.bounds.height, 42)
        XCTAssertEqual(web.frame.maxY, bar.frame.minY, accuracy: 1)
        XCTAssertLessThan(web.bounds.height, initialFrame.height)
        if #available(iOS 26, *) {
            let background = try XCTUnwrap(web.superview)
            let mask = try XCTUnwrap(background.mask)
            XCTAssertEqual(mask.frame.minY, web.frame.minY, accuracy: 1)
            XCTAssertEqual(mask.frame.maxY, background.bounds.maxY, accuracy: 1)
        }
        let actions = try XCTUnwrap(fixture.browser.navigationItem.rightBarButtonItems)
        XCTAssertEqual(actions.first?.accessibilityIdentifier, "runtime.more")
        let help = try XCTUnwrap(actions.last?.menu?.children.first as? UIAction)
        capture(fixture, "cloud-app-navigation")
        bar.delegate?.tabBar?(bar, didSelect: try XCTUnwrap(bar.items?.first))
        UIControl().sendAction(help)
        let events = try await web.evaluateJavaScript("window.events")
        XCTAssertEqual(events as? [String], ["tab:library", "menu:help"])
        let synced = try await web.callAsyncJavaScript("""
            history.pushState({}, '', '/');
            return await window.ylf.setAppNavigation({...window.options, selectedTab: 'library'});
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(synced as? Bool, true)
        XCTAssertEqual(bar.selectedItem?.title, "合集")
        let rejected = try await web.callAsyncJavaScript("""
            return await window.ylf.setAppNavigation({...window.options, selectedTab: 'unknown'});
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(rejected as? Bool, false)
        XCTAssertEqual(bar.selectedItem?.title, "合集")
        _ = try await web.callAsyncJavaScript("return await window.ylf.setAppNavigation(null)", in: nil, contentWorld: .page)
        XCTAssertNil(bar.superview)
        XCTAssertEqual(fixture.navigation.navigationBar.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(fixture.browser.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(web.frame.maxY, initialFrame.maxY, accuracy: 1)
        if #available(iOS 26, *) {
            let background = try XCTUnwrap(web.superview)
            let mask = try XCTUnwrap(background.mask)
            XCTAssertEqual(mask.frame, web.frame)
        }
        XCTAssertEqual(fixture.browser.navigationItem.title, "云应用")
        _ = try await web.callAsyncJavaScript("return await window.ylf.setAppNavigation(window.options)", in: nil, contentWorld: .page)
        try await fixture.load(title: "another", baseURL: URL(string: "https://play.yunle.fun/"))
        XCTAssertFalse(fixture.browser.view.subviews.contains { $0 is UITabBar })
        XCTAssertEqual(fixture.browser.navigationItem.rightBarButtonItems?.count, 1)
        let mayInstall = try await web.callAsyncJavaScript("return await window.ylf.canIUse('setAppNavigation')", in: nil, contentWorld: .page)
        XCTAssertEqual(mayInstall as? Bool, false, "Another trusted origin must not inherit the launch origin's controls")
    }

    func testSemanticBarGeometryAdaptsToSafeAreaAndRotation() throws {
        let actions = ["房间", "收藏", "编辑", "账号"].enumerated().map { index, title in
            ["id": "item\(index)", "title": title, "icon": "house", "disabled": false, "selected": false] as [String: Any]
        }
        let header = try XCTUnwrap(CloudAppBar(["kind": "header", "placement": "top", "items": actions]))
        let rooms = try XCTUnwrap(CloudAppBar(["kind": "segments", "placement": "top", "items": [
            ["id": "all", "title": "全屋", "selected": true], ["id": "one", "title": "主卧", "selected": false]
        ]]))
        let tools = try XCTUnwrap(CloudAppBar(["kind": "tools", "placement": "bottom", "items": actions]))
        let bars = [tools, rooms, header]
        for (width, height, inset) in [(320, 440, 0), (393, 668, 0), (667, 238, 21), (852, 275, 59), (1024, 780, 0)] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let insets = UIEdgeInsets(top: 6, left: CGFloat(inset), bottom: 12, right: CGFloat(inset))
            let layout = CloudAppBarLayout(bars: bars, bounds: bounds, insets: insets)
            XCTAssertTrue(layout.fits)
            XCTAssertEqual(layout.frames, CloudAppBarLayout(bars: bars.reversed(), bounds: bounds, insets: insets).frames)
            let title = try XCTUnwrap(layout.frames[.header])
            let segments = try XCTUnwrap(layout.frames[.segments])
            let toolbar = try XCTUnwrap(layout.frames[.tools])
            for frame in [title, segments, toolbar] {
                XCTAssertTrue(bounds.inset(by: insets).contains(frame))
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertFalse(frame.intersects(layout.panelArea))
            }
            XCTAssertFalse(title.intersects(segments))
            XCTAssertGreaterThan(toolbar.minY, segments.maxY)
            if width == 852 {
                XCTAssertEqual(title.minY, segments.minY)
                XCTAssertLessThan(title.maxX, segments.minX)
            } else {
                XCTAssertLessThan(title.maxY, segments.minY)
            }
        }
        XCTAssertFalse(CloudAppBarLayout(bars: bars, bounds: CGRect(x: 0, y: 0, width: 180, height: 150), insets: .zero).fits)
    }

    func testSemanticBarsAreNegotiatedHitTestedAndReused() async throws {
        let launch = try XCTUnwrap(URL(string: "https://home.yunle.fun/"))
        let fixture = try await Fixture(baseURL: launch)
        defer { fixture.close() }
        fixture.browser.url = launch
        let web = fixture.webView
        let result = try await web.callAsyncJavaScript("""
            window.actions = [];
            window.addEventListener('ylf:navigation', e => actions.push(e.detail.id));
            window.rooms = { kind:'segments', placement:'top', items:[
              {id:'all',title:'全屋',selected:true},{id:'main',title:'主卧',selected:false}
            ] };
            window.tools = {kind:'tools', placement:'bottom', items:[
              {id:'day',title:'白天',icon:'sun.max',disabled:false,selected:false}
            ] };
            window.install = bar => ylf.setAppNavigation({
              version:1, title:'云之彼端', selectedTab:'home', menu:[],
              tabs:[{id:'home',title:'家园',icon:'house'},{id:'devices',title:'设备',icon:'switch.2'}],
              bars:[tools, bar]
            });
            return [
              (await ylf.getEnv()).capabilities.includes('native.bar.placement'),
              await install(rooms),
              await install({...rooms,placement:'center'}),
              await install({...rooms,frame:{x:1,y:2,width:300,height:44}}),
              await install({...rooms,placement:null})
            ];
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(result as? [Bool], [true, true, false, false, false])
        let hosts = fixture.browser.children.compactMap { $0 as? UIHostingController<CloudAppBarView> }
        let rooms = try XCTUnwrap(hosts.first(where: { $0.rootView.bar.kind == .segments }))
        let tools = try XCTUnwrap(hosts.first(where: { $0.rootView.bar.kind == .tools }))
        for host in [rooms, tools] {
            XCTAssertTrue(web.frame.contains(host.view.frame))
            let point = CGPoint(x: host.view.frame.midX, y: host.view.frame.midY)
            let hit = try XCTUnwrap(fixture.browser.view.hitTest(point, with: nil))
            XCTAssertTrue(hit === host.view || hit.isDescendant(of: host.view))
        }
        let middle = CGPoint(x: web.frame.midX, y: web.frame.midY)
        let scene = try XCTUnwrap(fixture.browser.view.hitTest(middle, with: nil))
        XCTAssertTrue(scene === web || scene.isDescendant(of: web))
        let stale = rooms.rootView
        _ = try await web.callAsyncJavaScript("""
            return await install({...rooms,items:rooms.items.map(i=>({...i,selected:!i.selected}))})
            """, in: nil, contentWorld: .page)
        XCTAssertTrue(rooms.parent === fixture.browser && tools.parent === fixture.browser)
        stale.select("main")
        rooms.rootView.select("all")
        tools.rootView.select("day")
        let received = try await web.evaluateJavaScript("window.actions")
        XCTAssertEqual(received as? [String], ["all", "day"])
        capture(fixture, "semantic-bars")
        try await fixture.load(title: "next")
        XCTAssertNil(rooms.parent)
        XCTAssertNil(tools.parent)
    }

    func testAppBarsAreBoundedAndBelongToTheCurrentDocument() async throws {
        let launch = try XCTUnwrap(URL(string: "https://home.yunle.fun/"))
        let fixture = try await Fixture(baseURL: launch)
        defer { fixture.close() }
        fixture.browser.url = launch
        let web = fixture.webView
        let accepted = try await web.callAsyncJavaScript("""
            window.actions = [];
            window.addEventListener('ylf:navigation', e => actions.push(e.detail.kind + ':' + e.detail.id));
            window.config = {
              version: 1, title: '云之彼端', selectedTab: 'home', menu: [],
              tabs: [{id:'home',title:'家园',icon:'house'}, {id:'devices',title:'设备',icon:'switch.2'}]
            };
            window.rooms = {
              kind: 'segments', frame: {x: 12, y: 60, width: 245, height: 46},
              items: [{id:'all',title:'全屋',selected:true}, {id:'one',title:'主卧',selected:false}]
            };
            window.tools = {
              kind: 'tools', frame: {x: 12, y: 130, width: 200, height: 50},
              items: [{id:'day',title:'白天',icon:'sun.max',selected:false,disabled:false},
                      {id:'cloud',title:'小云',icon:'cloud',selected:false,disabled:true}]
            };
            const install = (...bars) => ylf.setAppNavigation({...config, bars});
            return [
              await install(rooms, tools),
              await install(rooms, rooms),
              await install({...rooms, items:[rooms.items[1],rooms.items[1]]}),
              await install({...rooms, items:rooms.items.map(item => ({...item,selected:true}))}),
              await install({...tools, frame:{...tools.frame,height:800}}),
              await install({...tools, frame:{...tools.frame,y:-10}}),
              await install({...tools, items:[{...tools.items[0],url:'https://example.org'}]})
            ];
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(accepted as? [Bool], [true, false, false, false, false, false, false])
        let hosts = fixture.browser.children.compactMap { $0 as? UIHostingController<CloudAppBarView> }
        XCTAssertEqual(hosts.count, 2)
        let rooms = try XCTUnwrap(hosts.first(where: { $0.rootView.bar.kind == .segments }))
        let tools = try XCTUnwrap(hosts.first(where: { $0.rootView.bar.kind == .tools }))
        XCTAssertTrue(web.frame.contains(rooms.view.frame))
        XCTAssertEqual(rooms.view.frame.minY - web.frame.minY, 60, accuracy: 1)
        let scenePoint = CGPoint(x: web.frame.midX, y: web.frame.midY)
        let sceneHit = try XCTUnwrap(fixture.browser.view.hitTest(scenePoint, with: nil))
        XCTAssertTrue(sceneHit === web || sceneHit.isDescendant(of: web))
        let tabPoint = CGPoint(x: rooms.view.frame.midX, y: rooms.view.frame.midY)
        let tabHit = try XCTUnwrap(fixture.browser.view.hitTest(tabPoint, with: nil))
        XCTAssertTrue(tabHit === rooms.view || tabHit.isDescendant(of: rooms.view))
        rooms.rootView.select("one")
        tools.rootView.select("cloud")
        tools.rootView.select("day")
        tools.rootView.select("one")
        let received = try await web.evaluateJavaScript("window.actions")
        XCTAssertEqual(received as? [String], ["segments:one", "tools:day"])
        _ = try await web.callAsyncJavaScript("return await ylf.setAppNavigation({...config, bars:[rooms]})",
                                              in: nil, contentWorld: .page)
        XCTAssertNil(tools.parent)
        XCTAssertTrue(rooms.parent === fixture.browser)
        tools.rootView.select("day")
        let count = try await web.evaluateJavaScript("window.actions.length")
        XCTAssertEqual(count as? Int, 2)
        try await fixture.load(title: "next", baseURL: launch)
        XCTAssertNil(rooms.parent)
    }

    func testAppPanelAllowsOnlyBoundedControls() {
        let choice: [String: Any] = [
            "kind": "choice", "id": "mode", "title": "模式", "value": "auto",
            "options": [["id": "auto", "title": "自动"], ["id": "on", "title": "开"]],
        ]
        let slider: [String: Any] = [
            "kind": "slider", "id": "level", "title": "亮度", "min": 10, "max": 100, "step": 5, "value": 85,
        ]
        let action: [String: Any] = [
            "kind": "action", "id": "lamp", "title": "台灯", "icon": "lightbulb", "selected": false,
        ]
        func parse(_ rows: [[String: Any]], version: Any = 1, height: Any? = nil) -> CloudAppPanel? {
            var payload: [String: Any] = ["id": "lights", "version": version, "title": "分区灯光",
                                          "sections": [["title": "全屋", "rows": rows] as [String: Any]]]
            payload["preferredHeight"] = height
            return CloudAppPanel(payload: payload)
        }
        XCTAssertNotNil(parse([choice, slider, action]))
        XCTAssertNotNil(parse([choice.filter { $0.key != "value" }]))
        XCTAssertEqual(parse([action], height: 198)?.preferredHeight, 198)
        XCTAssertNil(parse([action], height: 400))
        XCTAssertNil(parse([action], height: 50))
        XCTAssertNil(parse([slider], version: true))
        XCTAssertNil(parse([]))
        XCTAssertNil(parse([choice, choice]))
        XCTAssertNil(parse([choice.merging(["value": "missing"]) { $1 }]))
        XCTAssertNil(parse([action.merging(["url": "https://example.com"]) { $1 }]))
        XCTAssertNil(parse([action.merging(["icon": "bad/icon"]) { $1 }]))
        XCTAssertNil(parse([action.merging(["selected": 1]) { $1 }]))
        XCTAssertNil(parse([action.merging(["title": "网页\n操作"]) { $1 }]))
        for badValue: Any in [13, 0, 70.5, false, 105, "50"] as [Any] {
            XCTAssertNil(parse([slider.merging(["value": badValue]) { $1 }]))
        }
        XCTAssertNil(parse([slider.merging(["step": 0]) { $1 }]))
        XCTAssertNil(parse((0...32).map { index in action.merging(["id": "row\(index)"]) { $1 } }))
    }

    func testAppPanelIsScopedToCurrentTabAndWebDocument() async throws {
        let launch = try XCTUnwrap(URL(string: "https://home.yunle.fun/"))
        let fixture = try await Fixture(baseURL: launch)
        defer { fixture.close() }
        fixture.browser.url = launch
        let web = fixture.webView
        let state = try await web.callAsyncJavaScript("""
            window.events = [];
            window.addEventListener('ylf:panel', e => window.events.push(e.detail));
            window.navigationConfig = {
              version: 1, title: '云之彼端', selectedTab: 'lights', menu: [],
              tabs: [{id:'home', title:'家园', icon:'house'}, {id:'lights', title:'灯光', icon:'lightbulb'}]
            };
            window.panelConfig = {
              version: 1, id: 'lights', title: '分区灯光', subtitle: '模拟 · 8 盏亮起',
              sections: [{rows: [
                {kind:'choice', id:'preset', title:'全屋', options:[{id:'auto',title:'跟随昼夜'},
                 {id:'on',title:'全开'}, {id:'off',title:'全关'}], value:'on'},
                {kind:'slider', id:'brightness', title:'亮度', min:10, max:100, step:5, value:85},
                {kind:'action', id:'lamp', title:'床头灯', icon:'lightbulb', selected:false}
              ]}]
            };
            return [
              await ylf.canIUse('setAppPanel'),
              await ylf.setAppPanel(panelConfig),
              await ylf.setAppNavigation(navigationConfig),
              await ylf.setAppPanel({...panelConfig, id:'home'}),
              await ylf.setAppPanel(panelConfig),
              await ylf.setAppPanel({...panelConfig, extra:'invalid'})
            ];
            """, in: nil, contentWorld: .page)
        XCTAssertEqual(state as? [Bool], [true, false, true, false, true, false])
        let host = try XCTUnwrap(fixture.browser.children.compactMap { $0 as? UIHostingController<CloudAppPanelView> }.first)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(web.frame.contains(host.view.frame))
        XCTAssertGreaterThan(host.view.bounds.height, 100)
        let first = host.rootView
        first.send(["kind": "slider", "id": "brightness", "value": 60, "panel": "lights"])
        let value = try await web.evaluateJavaScript("window.events[0]?.value")
        XCTAssertEqual(value as? Int, 60)
        capture(fixture, "cloud-app-native-panel")
        _ = try await web.callAsyncJavaScript("""
            panelConfig.sections[0].rows[1].value = 60;
            return await ylf.setAppPanel(panelConfig);
            """, in: nil, contentWorld: .page)
        XCTAssertTrue(host.parent === fixture.browser)
        XCTAssertNotEqual(first.panel, host.rootView.panel)
        first.send(["kind": "dismiss", "panel": "lights"])
        _ = try await web.callAsyncJavaScript("""
            return await ylf.setAppNavigation({...navigationConfig, selectedTab:'home'});
            """, in: nil, contentWorld: .page)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(host.parent)
        host.rootView.send(["kind": "dismiss", "panel": "lights"])
        let events = try await web.evaluateJavaScript("window.events.length")
        XCTAssertEqual(events as? Int, 1)
        _ = try await web.callAsyncJavaScript("""
            await ylf.setAppNavigation(navigationConfig);
            await ylf.setAppPanel(panelConfig);
            return await ylf.setAppPanel(null);
            """, in: nil, contentWorld: .page)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(fixture.browser.children.contains { $0 is UIHostingController<CloudAppPanelView> })
        _ = try await web.callAsyncJavaScript("return await ylf.setAppPanel(panelConfig)", in: nil, contentWorld: .page)
        try await fixture.load(title: "next", baseURL: URL(string: "https://play.yunle.fun/"))
        XCTAssertFalse(fixture.browser.children.contains { $0 is UIHostingController<CloudAppPanelView> })
        let supported = try await web.callAsyncJavaScript("return await ylf.canIUse('setAppPanel')", in: nil, contentWorld: .page)
        XCTAssertEqual(supported as? Bool, false)
    }

    func testSystemBarReservesViewportAndUpdatesTitle() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let env = try await fixture.environment()
        XCTAssertEqual(env["titleBarVisible"] as? Bool, true)
        XCTAssertFalse(fixture.navigation.isNavigationBarHidden)
        XCTAssertTrue(fixture.browser.view.subviews.first { $0.accessibilityIdentifier == "runtime.floating-controls" }?.accessibilityElementsHidden == true)
        let rect = try XCTUnwrap(env["capsuleRect"] as? [String: Double])
        XCTAssertLessThanOrEqual(try XCTUnwrap(rect["y"]) + XCTUnwrap(rect["height"]), 1)
        XCTAssertEqual(try XCTUnwrap((env["safeAreaInsets"] as? [String: Double])?["top"]), 0, accuracy: 1)
        fixture.browser.customTitle = "已更新的应用名称"
        XCTAssertEqual(fixture.browser.navigationItem.title, "已更新的应用名称")
        capture(fixture, "native-navigation-light")
    }

    func testHideAndShowReplyWithFinalGeometryAndKeepPageTappable() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let hidden = try await fixture.environment(after: "await window.ylf.hideTitleBar();")
        XCTAssertTrue(fixture.navigation.isNavigationBarHidden)
        XCTAssertFalse(try XCTUnwrap(fixture.browser.view.subviews.first { $0.accessibilityIdentifier == "runtime.floating-controls" }).accessibilityElementsHidden)
        XCTAssertEqual(hidden["titleBarVisible"] as? Bool, false)
        XCTAssertEqual(fixture.webView.frame.minY, 0, accuracy: 1)
        if #available(iOS 26, *) {
            XCTAssertNil(fixture.webView.superview?.mask, "The old title bar must not clip the full-screen page")
        }
        let rect = try XCTUnwrap(hidden["capsuleRect"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(rect["width"]), 44, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(rect["height"]), 44, accuracy: 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rect["y"]), 0)
        let point = CGPoint(x: fixture.browser.view.bounds.midX, y: try XCTUnwrap(rect["y"]) + 22)
        let hit = try XCTUnwrap(fixture.browser.view.hitTest(point, with: nil))
        XCTAssertTrue(hit === fixture.webView || hit.isDescendant(of: fixture.webView), "The effect container must not block touches between floating controls")
        capture(fixture, "native-navigation-hidden")
        let shown = try await fixture.environment(after: "await window.ylf.showTitleBar();")
        XCTAssertEqual(shown["titleBarVisible"] as? Bool, true)
        XCTAssertFalse(fixture.navigation.isNavigationBarHidden)
        XCTAssertGreaterThan(fixture.webView.frame.minY, 0)
        if #available(iOS 26, *) {
            let mask = try XCTUnwrap(fixture.webView.superview?.mask)
            XCTAssertEqual(mask.frame, fixture.webView.frame)
        }
        let shownRect = try XCTUnwrap(shown["capsuleRect"] as? [String: Double])
        XCTAssertLessThanOrEqual(try XCTUnwrap(shownRect["y"]) + XCTUnwrap(shownRect["height"]), 1)
    }

    func testSystemBackTracksRealWebHistory() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        try await fixture.load(title: "second")
        XCTAssertTrue(fixture.webView.canGoBack)
        let back = try XCTUnwrap(fixture.browser.navigationItem.leftBarButtonItems?.first { $0.accessibilityLabel == "返回网页" })
        XCTAssertNotNil(back.action)
        _ = (back.target as? NSObject)?.perform(try XCTUnwrap(back.action))
        try await fixture.waitForTitle("first")
        XCTAssertFalse(fixture.webView.canGoBack)
        XCTAssertFalse(fixture.browser.navigationItem.leftBarButtonItems?.contains { $0.accessibilityLabel == "返回网页" } ?? false)
    }

    func testImmersiveGameButtonsFlankPageAndTrackHistoryAndAppearance() async throws {
        let cabinet = try XCTUnwrap(URL(string: "https://play.yunle.fun/games/pachinko/local"))
        let fixture = try await Fixture(baseURL: cabinet)
        defer { fixture.close() }
        let env = try await fixture.environment(after: "await window.ylf.hideTitleBar();")
        let view = try XCTUnwrap(fixture.browser.view)
        let rect = try XCTUnwrap(env["capsuleRect"] as? [String: CGFloat])
        XCTAssertEqual(try XCTUnwrap(rect["width"]), 44, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(rect["height"]), 44, accuracy: 1)
        let moreX = try XCTUnwrap(rect["x"]) + 22
        let y = try XCTUnwrap(rect["y"]) + 22
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let minimizeX = safe.minX + 12 + 22
        let backX = minimizeX + 44 + 6
        func hit(_ x: CGFloat) -> UIView? { view.hitTest(CGPoint(x: x, y: y), with: nil) }
        XCTAssertEqual(moreX, safe.maxX - 12 - 22, accuracy: 1)
        XCTAssertEqual(hit(moreX)?.accessibilityIdentifier, "runtime.more")
        XCTAssertEqual(hit(minimizeX)?.accessibilityIdentifier, "runtime.minimize")
        XCTAssertTrue(hit(backX)?.isDescendant(of: fixture.webView) == true)
        XCTAssertTrue(hit(safe.midX)?.isDescendant(of: fixture.webView) == true)
        XCTAssertEqual(fixture.browser.preferredStatusBarStyle, .lightContent)
        let darkPage = try await fixture.webView.evaluateJavaScript("matchMedia('(prefers-color-scheme:dark)').matches")
        XCTAssertEqual(darkPage as? Bool, true)

        _ = try await fixture.webView.evaluateJavaScript("history.pushState({}, '', '/games/gomoku/local')")
        let appearanceRestored = NSPredicate { _, _ in fixture.browser.preferredStatusBarStyle == .default }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: appearanceRestored, object: nil)], timeout: 5)
        XCTAssertEqual(fixture.webView.overrideUserInterfaceStyle, .unspecified)

        // WebKit does not keep loadHTMLString in back history. Visit two real URLs.
        try await fixture.load(title: "rules")
        try await fixture.load(title: "board")
        XCTAssertTrue(fixture.webView.canGoBack)
        let back = try XCTUnwrap(hit(backX) as? UIButton)
        XCTAssertEqual(back.accessibilityIdentifier, "runtime.back")
        back.sendActions(for: .touchUpInside)
        try await fixture.waitForTitle("rules")
        let restored = try await fixture.environment(after: "await window.ylf.showTitleBar();")
        XCTAssertEqual(restored["titleBarVisible"] as? Bool, true)
        XCTAssertFalse(fixture.navigation.isNavigationBarHidden)
    }

    func testDarkNavigationWithLongTitleAndAccessibilityTraits() async throws {
        let fixture = try await Fixture(dark: true)
        defer { fixture.close() }
        fixture.browser.customTitle = "一个具有很长中文名称的云应用与辅助功能验证"
        if #available(iOS 17, *) {
            fixture.navigation.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        }
        fixture.navigation.view.layoutIfNeeded()
        XCTAssertNotNil(fixture.browser.navigationItem.titleMenuProvider)
        XCTAssertTrue(fixture.browser.navigationItem.leftBarButtonItems?.contains { $0.accessibilityLabel == "收起应用" } == true)
        XCTAssertEqual(fixture.browser.navigationItem.rightBarButtonItem?.accessibilityLabel, "更多操作")
        capture(fixture, "native-navigation-dark-accessibility")
    }

    func testGameRetryAfterActualWebContentExitRemountsPageAndPreservesStorage() async throws {
        #if targetEnvironment(simulator)
        let server = try RetryHTTPServer()
        try await server.start()
        defer { server.stop() }
        let fixture = try await RetryFixture(url: XCTUnwrap(server.url))
        defer { fixture.close() }
        let original = try await fixture.mountedDocument()
        let store = fixture.webView.configuration.websiteDataStore
        let marker = UUID().uuidString
        try await fixture.seedStorage(marker)
        try await fixture.acceptInput()

        // The PID comes from this test-owned, non-persistent WKWebView only.
        // Never select an unrelated process by name, age or simulator-wide list.
        XCTAssertFalse(store.isPersistent)
        guard fixture.webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let number = fixture.webView.value(forKey: "_webProcessIdentifier") as? NSNumber else {
            throw XCTSkip("This Simulator WebKit does not expose its owned process identifier")
        }
        let terminatedPID = number.int32Value
        guard terminatedPID > 1, terminatedPID != getpid() else { throw RetryFixture.Failure.invalidProcess }
        XCTAssertEqual(kill(terminatedPID, SIGKILL), 0)
        let retry = try await fixture.waitForRetry()
        retry.sendActions(for: .touchUpInside)
        let restored = try await fixture.mountedDocument(differentFrom: original["documentID"] as? String)
        XCTAssertFalse(fixture.failureVisible)
        XCTAssertTrue(fixture.webView.configuration.websiteDataStore === store)
        XCTAssertEqual(restored["context"] as? [String: String], original["context"] as? [String: String])
        XCTAssertEqual(restored["path"] as? String, original["path"] as? String)
        XCTAssertNotEqual((fixture.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, terminatedPID)
        try await fixture.assertStorage(marker)
        try await fixture.acceptInput()
        let evidence: [String: Any] = [
            "kind": "native-game-retry-loopback-real-webcontent-exit",
            "actualSIGKILL": true, "sameWKWebViewAndStore": true,
            "remountedNonemptyDocument": true, "contextAndStoragePreserved": true,
            "restoredNavigationType": restored["navigationType"] ?? NSNull(),
            "scope": "Owned loopback document and real native retry button; this does not replace the production-game empty-document reproduction and final two-account verification.",
        ]
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]), uniformTypeIdentifier: "public.json")
        attachment.name = "native-game-retry-webcontent-exit"; attachment.lifetime = .keepAlways; add(attachment)
        #else
        throw XCTSkip("Only a Simulator-owned WebContent process may be terminated by this test")
        #endif
    }

    func testGameRetryCanLoadOriginalURLAfterFirstNavigationNeverCommits() async throws {
        let server = try RetryHTTPServer(rejectConnections: true)
        try await server.start()
        defer { server.stop() }
        let fixture = try await RetryFixture(url: XCTUnwrap(server.url), expectingNavigationFailure: true)
        defer { fixture.close() }
        let retry = try await fixture.waitForRetry()
        XCTAssertNil(fixture.webView.url, "The failed first provisional navigation must have no committed document to reload")
        XCTAssertNil(fixture.webView.backForwardList.currentItem)
        server.allowRequests()
        retry.sendActions(for: .touchUpInside)
        _ = try await fixture.mountedDocument()
        XCTAssertFalse(fixture.failureVisible)
        try await fixture.acceptInput()
    }

    func testGameRetryAfterWebContentExitRevalidatesCachedNotFoundDocument() async throws {
        #if targetEnvironment(simulator)
        guard #available(iOS 17, *) else { throw XCTSkip("The production game uses a named persistent WebKit store") }
        let profile = UUID()
        do {
            try await exerciseCachedNotFoundRetry(profile: profile)
        } catch {
            try await removeOwnedRetryProfile(profile)
            throw error
        }
        try await removeOwnedRetryProfile(profile)
        #else
        throw XCTSkip("Only a Simulator-owned WebContent process may be terminated")
        #endif
    }

    func testGameRetryAfterWebContentExitKeepsCurrentSPARoomDestination() async throws {
        #if targetEnvironment(simulator)
        let server = try RetryHTTPServer()
        try await server.start()
        defer { server.stop() }
        let fixture = try await RetryFixture(url: XCTUnwrap(server.url))
        defer { fixture.close() }
        _ = try await fixture.webView.evaluateJavaScript("document.getElementById('join-room').click()")
        let original = try await fixture.mountedDocument()
        XCTAssertEqual(original["path"] as? String, "/room/retry-fixture")
        let marker = UUID().uuidString
        try await fixture.seedStorage(marker)
        guard fixture.webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let number = fixture.webView.value(forKey: "_webProcessIdentifier") as? NSNumber,
              number.int32Value > 1, number.int32Value != getpid() else { throw RetryFixture.Failure.invalidProcess }
        XCTAssertEqual(kill(number.int32Value, SIGKILL), 0)
        let retry = try await fixture.waitForRetry()
        retry.sendActions(for: .touchUpInside)
        let restored = try await fixture.mountedDocument(differentFrom: original["documentID"] as? String)
        XCTAssertEqual(restored["path"] as? String, original["path"] as? String,
                       "Recovery must keep the current SPA room rather than reopening the original game entry")
        XCTAssertEqual(restored["context"] as? [String: String], original["context"] as? [String: String])
        try await fixture.assertStorage(marker)
        try await fixture.acceptInput()
        #else
        throw XCTSkip("Only a Simulator-owned WebContent process may be terminated")
        #endif
    }

    @available(iOS 17, *)
    private func removeOwnedRetryProfile(_ profile: UUID) async throws {
        // WebKit releases a dismissed window's store on a later run-loop turn.
        for attempt in 0..<10 {
            do { try await WKWebsiteDataStore.remove(forIdentifier: profile); return }
            catch {
                guard attempt < 9, (error as NSError).domain == "WKWebSiteDataStore",
                      (error as NSError).code == 1 else { throw error }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    @available(iOS 17, *)
    private func exerciseCachedNotFoundRetry(profile: UUID) async throws {
        let server = try RetryHTTPServer(revalidatingNotFound: true)
        try await server.start()
        defer { server.stop() }
        let fixture = try await RetryFixture(url: XCTUnwrap(server.url), store: WKWebsiteDataStore(forIdentifier: profile))
        defer { fixture.close() }
        let original = try await fixture.mountedDocument()
        let marker = UUID().uuidString
        try await fixture.seedStorage(marker)
        guard fixture.webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let number = fixture.webView.value(forKey: "_webProcessIdentifier") as? NSNumber,
              number.int32Value > 1, number.int32Value != getpid() else { throw RetryFixture.Failure.invalidProcess }
        XCTAssertEqual(kill(number.int32Value, SIGKILL), 0)
        let retry = try await fixture.waitForRetry()
        retry.sendActions(for: .touchUpInside)
        defer {
            print("NATIVE_RETRY_CACHED404 conditional-304=\(server.revalidationCount) owned-profile=\(profile)")
            let evidence = XCTAttachment(string: "HTTP 404 entity, public,max-age=0,must-revalidate, ETag; conditional 304 responses: \(server.revalidationCount); test-owned profile: \(profile)")
            evidence.name = "native-retry-cached-404"; evidence.lifetime = .keepAlways; add(evidence)
        }
        let restored = try await fixture.mountedDocument(differentFrom: original["documentID"] as? String)
        XCTAssertEqual(restored["path"] as? String, original["path"] as? String)
        XCTAssertFalse(fixture.failureVisible)
        try await fixture.assertStorage(marker)
        try await fixture.acceptInput()
    }

    @MainActor
    func testUniversalLaunchLoadingShowsForAllAppsAndShowsRetryOnNonGameFailure() async throws {
        let server = try RetryHTTPServer(rejectConnections: true)
        try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(server.url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        let browser = WebViewController()
        browser.usesSystemNavigationBar = true
        browser.customTitle = "测试云应用"
        browser.appInfo = WebAppInfo(id: "app-test", slug: "app-test", name: "测试云应用", emoji: "🧪", logo: "", themeColor: "#007AFF", description: "", category: "", developer: "", developerName: "")
        browser.url = url
        let navigation = UINavigationController(rootViewController: browser)
        navigation.modalPresentationStyle = .fullScreen
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.present(navigation, animated: false)
        defer {
            browser.cancelPendingAuthorizations()
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        func find(_ id: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == id { return view }
            for child in view.subviews {
                if let match = find(id, in: child) { return match }
            }
            return nil
        }

        XCTAssertNotNil(find("web.launch-loading", in: browser.view), "Non-game apps must show universal loading overlay before first frame")
        // A cold WebContent process can take longer than the network failure itself on CI.
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            if find("games.loading-failure", in: browser.view) != nil,
               find("web.launch-loading", in: browser.view) == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(find("games.loading-failure", in: browser.view), "Non-game apps must recover with the retry screen on navigation failure")
        XCTAssertNil(find("web.launch-loading", in: browser.view))
    }

    func testLandscapeDismissAnimatorRotationAnglesAndResolvedOrientation() {
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .landscapeRight, to: .portrait), .pi / 2, accuracy: 0.0001)
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .landscapeLeft, to: .portrait), -.pi / 2, accuracy: 0.0001)
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .landscapeRight, to: .landscapeRight), 0, accuracy: 0.0001)
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .landscapeLeft, to: .landscapeLeft), 0, accuracy: 0.0001)
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .landscapeRight, to: .landscapeLeft), .pi, accuracy: 0.0001)
        XCTAssertEqual(LandscapeDismissAnimator.rotationAngle(from: .portrait, to: .portrait), 0, accuracy: 0.0001)

        let portraitBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let landscapeBounds = CGRect(x: 0, y: 0, width: 852, height: 393)
        XCTAssertEqual(
            LandscapeDismissAnimator.resolvedFinalOrientation(
                containerBounds: portraitBounds,
                sceneOrientation: .landscapeRight,
                initialOrientation: .landscapeRight
            ),
            .portrait
        )
        XCTAssertEqual(
            LandscapeDismissAnimator.resolvedFinalOrientation(
                containerBounds: portraitBounds,
                sceneOrientation: .portrait,
                initialOrientation: .landscapeRight
            ),
            .portrait
        )
        XCTAssertEqual(
            LandscapeDismissAnimator.resolvedFinalOrientation(
                containerBounds: landscapeBounds,
                sceneOrientation: .landscapeLeft,
                initialOrientation: .landscapeLeft
            ),
            .landscapeLeft
        )
        XCTAssertEqual(
            LandscapeDismissAnimator.resolvedFinalOrientation(
                containerBounds: landscapeBounds,
                sceneOrientation: .portrait,
                initialOrientation: .landscapeRight
            ),
            .landscapeRight
        )

        let landscapeSize = CGSize(width: 852, height: 393)
        let crossTarget = LandscapeDismissAnimator.targetTransform(
            initialTransform: CGAffineTransform(rotationAngle: .pi / 2),
            rotation: .pi / 2,
            initialSize: landscapeSize
        )
        XCTAssertEqual(crossTarget.tx, 0, accuracy: 0.0001)
        XCTAssertEqual(crossTarget.ty, 0, accuracy: 0.01)
        let crossCenter = CGPoint.zero.applying(crossTarget)
        XCTAssertEqual(crossCenter.x, 0, accuracy: 0.0001)
        XCTAssertEqual(crossCenter.y, crossTarget.ty, accuracy: 0.0001)

        let sameTarget = LandscapeDismissAnimator.targetTransform(
            initialTransform: .identity,
            rotation: 0,
            initialSize: landscapeSize
        )
        XCTAssertEqual(sameTarget.tx, 0, accuracy: 0.0001)
        XCTAssertEqual(sameTarget.ty, 15.72, accuracy: 0.01)
    }

    func testNativeMinimizeDismissesImmediatelyWithoutSnapshotDelayAndGuardsReentry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        let browser = WebViewController()
        browser.usesSystemNavigationBar = true
        browser.customTitle = "测试收起"
        let navigation = NativeWebNavigationController(rootViewController: browser)
        navigation.modalPresentationStyle = .fullScreen
        window.rootViewController = root
        window.makeKeyAndVisible()
        let animationsWereEnabled = UIView.areAnimationsEnabled
        defer {
            browser.cancelPendingAuthorizations()
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            UIView.setAnimationsEnabled(animationsWereEnabled)
        }
        UIView.setAnimationsEnabled(false)
        let presented = XCTestExpectation(description: "navigation presented")
        root.present(navigation, animated: false) { presented.fulfill() }
        await fulfillment(of: [presented], timeout: 5)

        var minimizeCount = 0
        browser.onMinimize = { minimizeCount += 1 }
        let start = ProcessInfo.processInfo.systemUptime
        _ = browser.perform(NSSelectorFromString("minimizeTapped"))
        _ = browser.perform(NSSelectorFromString("minimizeTapped"))
        let elapsed = ProcessInfo.processInfo.systemUptime - start

        XCTAssertEqual(minimizeCount, 1)
        XCTAssertLessThan(elapsed, 0.2)

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, root.presentedViewController != nil || browser.viewIfLoaded?.window != nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertNil(root.presentedViewController)
        XCTAssertNil(browser.viewIfLoaded?.window)
    }

    func testLandscapeNavigationControllerSelectsCustomDismissAnimatorAndRestoresViewForReuse() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousOrientation = scene.interfaceOrientation
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        let animationsWereEnabled = UIView.areAnimationsEnabled

        let portraitBrowser = WebViewController()
        portraitBrowser.usesSystemNavigationBar = true
        portraitBrowser.preferredGameOrientation = "portrait"
        let portraitNavigation = NativeWebNavigationController(rootViewController: portraitBrowser)
        portraitNavigation.modalPresentationStyle = .fullScreen

        let landscapeBrowser = WebViewController()
        landscapeBrowser.usesSystemNavigationBar = true
        landscapeBrowser.preferredGameOrientation = "landscape"
        let landscapeNavigation = NativeWebNavigationController(rootViewController: landscapeBrowser)
        landscapeNavigation.modalPresentationStyle = .fullScreen

        defer {
            portraitBrowser.cancelPendingAuthorizations()
            landscapeBrowser.cancelPendingAuthorizations()
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            UIView.setAnimationsEnabled(animationsWereEnabled)
            if previousOrientation != .unknown, scene.interfaceOrientation != previousOrientation {
                let mask = UIInterfaceOrientationMask(rawValue: 1 << previousOrientation.rawValue)
                previous?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            }
        }

        UIView.setAnimationsEnabled(true)

        // Portrait browser in a portrait scene keeps standard UIKit dismissal.
        let portraitPresented = XCTestExpectation(description: "portrait navigation presented")
        root.present(portraitNavigation, animated: false) { portraitPresented.fulfill() }
        await fulfillment(of: [portraitPresented], timeout: 5)
        XCTAssertTrue(portraitNavigation.transitioningDelegate === portraitNavigation)
        XCTAssertNil(portraitNavigation.animationController(forPresented: portraitNavigation, presenting: root, source: root))
        if scene.interfaceOrientation.isPortrait {
            portraitNavigation.prepareDismissTransition()
            XCTAssertNil(portraitNavigation.animationController(forDismissed: portraitNavigation))
        }
        let portraitDismissed = XCTestExpectation(description: "portrait navigation dismissed")
        root.dismiss(animated: false) { portraitDismissed.fulfill() }
        await fulfillment(of: [portraitDismissed], timeout: 5)

        // Landscape game selects custom dismiss animator unless animations are disabled or a nested sheet is active.
        let landscapePresented = XCTestExpectation(description: "landscape navigation presented")
        root.present(landscapeNavigation, animated: true) { landscapePresented.fulfill() }
        await fulfillment(of: [landscapePresented], timeout: 5)
        XCTAssertTrue(landscapeNavigation.transitioningDelegate === landscapeNavigation)
        XCTAssertTrue(landscapeNavigation.animationController(forPresented: landscapeNavigation, presenting: root, source: root) is LandscapePresentAnimator)

        landscapeNavigation.prepareDismissTransition()
        XCTAssertTrue(landscapeNavigation.animationController(forDismissed: landscapeNavigation) is LandscapeDismissAnimator)

        UIView.setAnimationsEnabled(false)
        XCTAssertNil(landscapeNavigation.animationController(forDismissed: landscapeNavigation))
        XCTAssertNil(landscapeNavigation.animationController(forPresented: landscapeNavigation, presenting: root, source: root))
        UIView.setAnimationsEnabled(true)

        let nestedSheet = UIViewController()
        nestedSheet.modalPresentationStyle = .pageSheet
        let sheetPresented = XCTestExpectation(description: "nested sheet presented")
        landscapeBrowser.present(nestedSheet, animated: false) { sheetPresented.fulfill() }
        await fulfillment(of: [sheetPresented], timeout: 5)
        landscapeNavigation.prepareDismissTransition()
        XCTAssertNil(landscapeNavigation.animationController(forDismissed: landscapeNavigation))
        let sheetDismissed = XCTestExpectation(description: "nested sheet dismissed")
        landscapeBrowser.dismiss(animated: false) { sheetDismissed.fulfill() }
        await fulfillment(of: [sheetDismissed], timeout: 5)

        // Run an actual animated dismissal and verify view restoration and reuse.
        var minimized = false
        landscapeBrowser.onMinimize = { minimized = true }
        _ = landscapeBrowser.perform(NSSelectorFromString("minimizeTapped"))
        XCTAssertTrue(minimized)

        let dismissDeadline = Date().addingTimeInterval(5)
        while Date() < dismissDeadline,
              root.presentedViewController != nil || landscapeBrowser.viewIfLoaded?.window != nil || landscapeNavigation.isBeingDismissed {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertNil(root.presentedViewController)
        XCTAssertNil(landscapeBrowser.viewIfLoaded?.window)
        XCTAssertFalse(landscapeNavigation.view.isHidden)
        XCTAssertEqual(landscapeNavigation.view.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(landscapeNavigation.view.transform, .identity)

        let represented = XCTestExpectation(description: "landscape navigation re-presented")
        root.present(landscapeNavigation, animated: true) { represented.fulfill() }
        await fulfillment(of: [represented], timeout: 5)
        XCTAssertTrue(root.presentedViewController === landscapeNavigation)
        XCTAssertTrue(landscapeBrowser.viewIfLoaded?.window === window)
        XCTAssertFalse(landscapeNavigation.view.isHidden)
        XCTAssertEqual(landscapeNavigation.view.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(landscapeNavigation.view.transform, .identity)

        if previousOrientation != .unknown, scene.interfaceOrientation != previousOrientation {
            let finalDismiss = XCTestExpectation(description: "final dismiss for orientation restore")
            root.dismiss(animated: false) { finalDismiss.fulfill() }
            await fulfillment(of: [finalDismiss], timeout: 5)
            let mask = UIInterfaceOrientationMask(rawValue: 1 << previousOrientation.rawValue)
            previous?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            let orientDeadline = Date().addingTimeInterval(5)
            while Date() < orientDeadline, scene.interfaceOrientation != previousOrientation {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private func capture(_ fixture: Fixture, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: fixture.navigation.view.bounds).image { _ in
            fixture.navigation.view.drawHierarchy(in: fixture.navigation.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor
    private final class Fixture {
        let window: UIWindow
        let previous: UIWindow?
        let root = UIViewController()
        let browser = WebViewController()
        let navigation: UINavigationController
        let webView: WKWebView

        init(dark: Bool = false, gameInteractions: Bool = false, baseURL: URL? = nil) async throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            browser.usesSystemNavigationBar = true
            browser.usesGameInteractionPolicy = gameInteractions
            browser.customTitle = "云应用"
            browser.appInfo = WebAppInfo(id: "fixture", slug: "fixture", name: "云应用", emoji: "", logo: "", themeColor: "#007AFF", description: "", category: "", developer: "", developerName: "")
            navigation = UINavigationController(rootViewController: browser)
            navigation.modalPresentationStyle = .fullScreen
            window.rootViewController = root; window.makeKeyAndVisible()
            root.present(navigation, animated: false)
            webView = try XCTUnwrap(browser.view.fixtureWebViews.first)
            try await load(title: "first", baseURL: baseURL)
        }

        func load(title: String, baseURL: URL? = nil) async throws {
            let html = "<html><head><meta charset='utf-8'><title>\(title)</title><meta name='viewport' content='width=device-width,initial-scale=1'></head><body style='background:#dceeff'><h1>原生导航验证</h1><button>网页仍可交互</button></body></html>"
            if let baseURL {
                webView.loadHTMLString(html, baseURL: baseURL)
            } else {
                let dataURL = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
                webView.load(URLRequest(url: try XCTUnwrap(URL(string: dataURL))))
            }
            try await waitForTitle(title)
        }

        func waitForTitle(_ title: String) async throws {
            for _ in 0..<100 {
                if (try? await webView.evaluateJavaScript("document.title")) as? String == title {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    return
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTFail("The actual WebKit document did not finish loading")
        }

        func environment(after script: String = "") async throws -> [String: Any] {
            let result = try await webView.callAsyncJavaScript(script + "return await window.ylf.getEnv();", arguments: [:], in: nil, contentWorld: .page)
            return try XCTUnwrap(result as? [String: Any])
        }

        func interactionState() async throws -> [String: Any] {
            let result = try await webView.callAsyncJavaScript("""
                const host = document.createElement('section');
                document.getElementById('interaction-fixture')?.remove();
                host.id = 'interaction-fixture';
                host.innerHTML = `<div id="board" style="touch-action:none;user-select:text;-webkit-user-select:text">棋盘文字</div>
                  <p id="caption">说明文字</p>
                  <button id="tap-btn" type="button">操作</button>
                  <input id="room"><textarea id="chat"></textarea>
                  <div id="editor" contenteditable="true"><span id="editor-child">昵称</span></div>
                  <img id="piece"><div style="height:300vh"></div>`;
                document.body.appendChild(host);
                // Measure scrolling before keyboard focus/blur can restore its own offset.
                await new Promise(resolve => requestAnimationFrame(resolve));
                window.scrollTo(0, 100);
                await new Promise(resolve => requestAnimationFrame(resolve));
                const scrollY = window.scrollY;
                const scrollHeight = document.scrollingElement.scrollHeight;
                const clientHeight = document.scrollingElement.clientHeight;
                window.scrollTo(0, 0);
                const input = document.getElementById('room');
                input.focus();
                document.execCommand('insertText', false, 'ABC234');
                input.setSelectionRange(0, 3);
                const selectedText = input.value.slice(input.selectionStart, input.selectionEnd);
                input.blur();
                const doubleTapPrevented = target => {
                  const makeTouchEvent = (type, touches, changedTouches) => {
                    const ev = new Event(type, { bubbles: true, cancelable: true });
                    Object.defineProperty(ev, 'touches', { value: touches });
                    Object.defineProperty(ev, 'changedTouches', { value: changedTouches });
                    return ev;
                  };
                  const point = { clientX: 20, clientY: 20 };
                  target.dispatchEvent(makeTouchEvent('touchstart', [point], [point]));
                  target.dispatchEvent(makeTouchEvent('touchend', [], [point]));
                  target.dispatchEvent(makeTouchEvent('touchstart', [point], [point]));
                  const secondEnd = makeTouchEvent('touchend', [], [point]);
                  target.dispatchEvent(secondEnd);
                  return secondEnd.defaultPrevented;
                };
                const dblClickPrevented = target => !target.dispatchEvent(new MouseEvent('dblclick', { bubbles: true, cancelable: true }));
                const caption = document.getElementById('caption');
                const tapBtn = document.getElementById('tap-btn');
                const captionDoubleTapPrevented = doubleTapPrevented(caption);
                const captionDblClickPrevented = dblClickPrevented(caption);
                const buttonDoubleTapPrevented = doubleTapPrevented(tapBtn);
                const style = id => getComputedStyle(document.getElementById(id));
                return {
                  rootTouchAction: getComputedStyle(document.documentElement).touchAction,
                  captionTouchAction: style('caption').touchAction,
                  boardTouchAction: style('board').touchAction,
                  boardSelection: style('board').webkitUserSelect,
                  boardCallout: style('board').webkitTouchCallout,
                  overscroll: getComputedStyle(document.documentElement).overscrollBehaviorY,
                  imageDrag: style('piece').webkitUserDrag,
                  editableSelections: ['room', 'chat', 'editor', 'editor-child'].map(id => style(id).webkitUserSelect),
                  inputCallout: style('room').webkitTouchCallout,
                  captionDoubleTapPrevented, captionDblClickPrevented, buttonDoubleTapPrevented,
                  inputValue: input.value, selectedText, scrollY, scrollHeight, clientHeight
                };
                """, arguments: [:], in: nil, contentWorld: .page)
            return try XCTUnwrap(result as? [String: Any])
        }

        func close() { browser.cancelPendingAuthorizations(); root.dismiss(animated: false); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }

    @MainActor
    private final class RetryFixture {
        let window: UIWindow
        let previous: UIWindow?
        let root = UIViewController()
        let browser = WebViewController()
        let navigation: UINavigationController
        let webView: WKWebView

        init(url: URL, expectingNavigationFailure: Bool = false, store: WKWebsiteDataStore? = nil) async throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            browser.usesSystemNavigationBar = true
            browser.onGameLifecycleMessage = { _, _ in }
            browser.websiteDataStore = store ?? .nonPersistent()
            browser.url = url
            navigation = UINavigationController(rootViewController: browser)
            navigation.modalPresentationStyle = .fullScreen
            window.rootViewController = root; window.makeKeyAndVisible()
            root.present(navigation, animated: false)
            webView = try XCTUnwrap(browser.view.fixtureWebViews.first)
            if !expectingNavigationFailure { _ = try await mountedDocument() }
        }

        var failureVisible: Bool { Self.find(in: browser.view) { $0.accessibilityIdentifier == "games.loading-failure" ? $0 : nil } != nil }

        func waitForRetry() async throws -> UIButton {
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                if let button = Self.find(in: browser.view, match: { view in
                    view.accessibilityIdentifier == "games.loading-retry" ? view as? UIButton : nil
                }) { return button }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw Failure.missingRetry
        }

        func mountedDocument(differentFrom oldID: String? = nil) async throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                let state = try? await WebStoragePageFixture.evaluate(in: webView, script: """
                    const root = document.getElementById('retry-game');
                    const query = new URL(location.href).searchParams;
                    return {mounted: root?.dataset.mounted === 'true', documentID: root?.dataset.documentId || '',
                      childCount: root?.childElementCount || 0, path: location.pathname,
                      context: Object.fromEntries(['ylfLaunchId','ylfGameId','ylfMode'].map(key => [key,query.get(key) || ''])),
                      navigationType: performance.getEntriesByType('navigation')[0]?.type || null};
                    """) as? [String: Any]
                if let state, state["mounted"] as? Bool == true, (state["childCount"] as? Int ?? 0) > 0,
                   let id = state["documentID"] as? String, !id.isEmpty, id != oldID { return state }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw Failure.emptyDocument
        }

        func seedStorage(_ marker: String) async throws {
            _ = try await WebStoragePageFixture.evaluate(in: webView, script: """
                localStorage.setItem('native-retry', marker);
                document.cookie = 'native_retry=' + marker + '; Path=/; SameSite=Lax';
                const database = await new Promise((resolve, reject) => {
                  const request = indexedDB.open('native-retry',1);
                  request.onupgradeneeded = () => request.result.createObjectStore('markers');
                  request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error);
                });
                try { await new Promise((resolve,reject) => {
                  const transaction = database.transaction('markers','readwrite');
                  transaction.objectStore('markers').put(marker,'draft');
                  transaction.oncomplete = () => resolve(); transaction.onerror = transaction.onabort = () => reject(transaction.error);
                }); } finally { database.close(); }
                return true;
                """, arguments: ["marker": marker])
        }

        func assertStorage(_ marker: String) async throws {
            let state = try await WebStoragePageFixture.evaluate(in: webView, script: """
                const database = await new Promise((resolve,reject) => {
                  const request = indexedDB.open('native-retry',1);
                  request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error);
                });
                try {
                  const value = await new Promise((resolve,reject) => {
                    const transaction = database.transaction('markers','readonly');
                    const request = transaction.objectStore('markers').get('draft');
                    transaction.oncomplete = () => resolve(request.result || '');
                    transaction.onerror = transaction.onabort = () => reject(transaction.error);
                  });
                  return {cookie: document.cookie.includes('native_retry=' + marker),
                    localStorage: localStorage.getItem('native-retry'), indexedDB: value};
                } finally { database.close(); }
                """, arguments: ["marker": marker]) as? [String: Any]
            XCTAssertEqual(state?["cookie"] as? Bool, true)
            XCTAssertEqual(state?["localStorage"] as? String, marker)
            XCTAssertEqual(state?["indexedDB"] as? String, marker)
        }

        func acceptInput() async throws {
            let accepted = try await WebStoragePageFixture.evaluate(in: webView, script: """
                const output = document.getElementById('moves');
                const before = Number(output.textContent);
                document.getElementById('move').click();
                return Number(output.textContent) === before + 1;
                """) as? Bool
            XCTAssertEqual(accepted, true, "The remounted page must process its actual input handler")
        }

        func close() {
            webView.stopLoading(); browser.cancelPendingAuthorizations()
            root.dismiss(animated: false); window.isHidden = true
            window.rootViewController = nil; previous?.makeKey()
        }

        private static func find<T: UIView>(in view: UIView, match: (UIView) -> T?) -> T? {
            if let result = match(view) { return result }
            for child in view.subviews { if let result = find(in: child, match: match) { return result } }
            return nil
        }
        enum Failure: Error { case missingRetry, emptyDocument, invalidProcess }
    }
}

/// Fixed synthetic content only. No credentials, application files or external
/// service is reachable through this loopback-only, system-assigned listener.
private final class RetryHTTPServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "native-web-retry-fixture")
    private var connections: [UUID: NWConnection] = [:]
    private var rejectConnections: Bool
    private let revalidatingNotFound: Bool
    private var revalidations = 0
    var revalidationCount: Int { queue.sync { revalidations } }
    var url: URL? { listener.port.flatMap { URL(string: "http://127.0.0.1:\($0.rawValue)/fixture?ylfLaunchId=retry-fixture&ylfGameId=room&ylfMode=online") } }

    init(rejectConnections: Bool = false, revalidatingNotFound: Bool = false) throws {
        self.rejectConnections = rejectConnections
        self.revalidatingNotFound = revalidatingNotFound
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        let readiness = RetryListenerReadiness()
        listener.stateUpdateHandler = { readiness.receive($0) }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
        guard await XCTWaiter.fulfillment(of: [readiness.ready], timeout: 5) == .completed else { throw Failure.listenerTimedOut }
        try XCTUnwrap(readiness.result).get()
    }

    func allowRequests() { queue.sync { rejectConnections = false } }
    func stop() {
        queue.sync {
            listener.cancel()
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        if rejectConnections { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: queue)
        receive(connection, id: id, request: Data())
    }

    private func receive(_ connection: NWConnection, id: UUID, request: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            let bytes = request + (data ?? Data())
            guard bytes.count <= 65_536 else { self.finish(connection, id: id); return }
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete || error != nil { self.finish(connection, id: id) }
                else { self.receive(connection, id: id, request: bytes) }
                return
            }
            let body = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>native-retry-fixture</title></head>
                <body><main id="retry-game"><h1>Retry fixture</h1><button id="move">Move</button><output id="moves">0</output><button id="join-room">Join room</button></main>
                <script>
                const root = document.getElementById('retry-game');
                root.dataset.documentId = crypto.randomUUID();
                document.getElementById('move').addEventListener('click', () => {
                  const output = document.getElementById('moves'); output.textContent = String(Number(output.textContent) + 1);
                });
                document.getElementById('join-room').addEventListener('click', () => {
                  const room = new URL(location.href); room.pathname = '/room/retry-fixture';
                  history.pushState({room: 'retry-fixture'}, '', room);
                });
                root.dataset.mounted = 'true';
                </script></body></html>
                """
            let conditional = self.revalidatingNotFound && String(decoding: bytes, as: UTF8.self).lowercased()
                .contains("if-none-match: \"native-retry-fixture-v1\"")
            if conditional { self.revalidations += 1 }
            let status = conditional ? "304 Not Modified" : self.revalidatingNotFound ? "404 Not Found" : "200 OK"
            let cache = self.revalidatingNotFound ? "public,max-age=0,must-revalidate\r\nETag: \"native-retry-fixture-v1\"" : "no-store"
            let entity = conditional ? "" : body
            let length = conditional ? "" : "Content-Length: \(entity.utf8.count)\r\n"
            let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: \(cache)\r\nContent-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; base-uri 'none'\r\n\(length)Connection: close\r\n\r\n"
            connection.send(content: Data((header + entity).utf8), completion: .contentProcessed { [weak self] _ in self?.finish(connection, id: id) })
        }
    }

    private func finish(_ connection: NWConnection, id: UUID) { connection.cancel(); connections.removeValue(forKey: id) }
    enum Failure: Error { case listenerTimedOut }
}

private final class RetryListenerReadiness: @unchecked Sendable {
    let ready = XCTestExpectation(description: "Native retry HTTP fixture is listening")
    private let lock = NSLock()
    private var outcome: Result<Void, NWError>?
    var result: Result<Void, NWError>? { lock.lock(); defer { lock.unlock() }; return outcome }
    func receive(_ state: NWListener.State) {
        let next: Result<Void, NWError>
        switch state {
        case .ready: next = .success(())
        case .failed(let error): next = .failure(error)
        default: return
        }
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = next; lock.unlock(); ready.fulfill()
    }
}
