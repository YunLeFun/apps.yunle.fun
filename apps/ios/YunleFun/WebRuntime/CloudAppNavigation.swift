import UIKit

/// Only display settings and opaque action IDs cross the bridge. The page owns its routes.
struct CloudAppNavigation: Equatable {
    enum Appearance: String { case light, dark }

    struct Item: Equatable {
        let id: String
        let title: String
        let icon: String

        fileprivate init?(_ payload: [String: Any], titleLimit: Int) {
            guard payload.count == 3,
                  let id = CloudAppNavigation.identifier(payload["id"]),
                  let title = CloudAppNavigation.label(payload["title"], limit: titleLimit),
                  let icon = CloudAppNavigation.symbol(payload["icon"]) else { return nil }
            self.id = id
            self.title = title
            self.icon = icon
        }

        @MainActor var image: UIImage? {
            // A newer SF Symbol can be unavailable on an older installation.
            UIImage(systemName: icon) ?? UIImage(systemName: "circle")
        }
    }

    let title: String
    let appearance: Appearance?
    let tabs: [Item]
    let menu: [Item]
    let selectedTab: String
    let bars: [CloudAppBar]

    init?(payload: [String: Any]) {
        if let value = payload["appearance"] {
            guard let name = value as? String, let style = Appearance(rawValue: name) else { return nil }
            appearance = style
        } else {
            appearance = nil
        }
        if let value = payload["bars"] {
            guard let entries = value as? [[String: Any]], (1...3).contains(entries.count) else { return nil }
            bars = entries.compactMap(CloudAppBar.init)
            guard bars.count == entries.count, Set(bars.map(\.kind)).count == entries.count else { return nil }
        } else {
            bars = []
        }
        guard payload.count == (appearance == nil ? 5 : 6) + (bars.isEmpty ? 0 : 1),
              let version = payload["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1,
              let title = Self.label(payload["title"], limit: 32),
              let tabs = Self.items(payload["tabs"], count: 2...5, titleLimit: 12),
              let menu = Self.items(payload["menu"], count: 0...6, titleLimit: 32),
              Set((tabs + menu).map(\.id)).count == tabs.count + menu.count,
              let selectedTab = payload["selectedTab"] as? String, selectedTab.utf8.count <= 32,
              tabs.contains(where: { $0.id == selectedTab }) else { return nil }
        self.title = title
        self.tabs = tabs
        self.menu = menu
        self.selectedTab = selectedTab
    }

    private static func items(_ value: Any?, count: ClosedRange<Int>, titleLimit: Int) -> [Item]? {
        guard let entries = value as? [Any], count.contains(entries.count) else { return nil }
        var items = [Item]()
        for entry in entries {
            guard let payload = entry as? [String: Any], let item = Item(payload, titleLimit: titleLimit) else { return nil }
            items.append(item)
        }
        return items
    }

    static func identifier(_ value: Any?) -> String? {
        guard let id = value as? String, id.utf8.count <= 32,
              id.range(of: #"\A[A-Za-z][A-Za-z0-9_-]*\z"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    static func integer(_ value: Any?, in range: ClosedRange<Int> = 0...100) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let result = Int(exactly: number.doubleValue), range.contains(result) else { return nil }
        return result
    }

    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func symbol(_ value: Any?) -> String? {
        guard let icon = value as? String, icon.utf8.count <= 64,
              icon.range(of: #"\A[a-z0-9]+(?:\.[a-z0-9]+)*\z"#, options: .regularExpression) != nil else { return nil }
        return icon
    }

    static func label(_ value: Any?, limit: Int) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= limit * 4, text.count <= limit,
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:<>{}();=`")) == nil,
              !text.unicodeScalars.contains(where: { $0.properties.isDefaultIgnorableCodePoint }) else { return nil }
        return text
    }
}

/// Standard system controls adopt Liquid Glass on iOS 26 and retain native appearances on earlier iOS.
@MainActor
final class CloudAppControls: NSObject, UITabBarDelegate {
    private(set) var configuration: CloudAppNavigation
    private let onEvent: (String, String) -> Void

    init(configuration: CloudAppNavigation, onEvent: @escaping (_ kind: String, _ id: String) -> Void) {
        self.configuration = configuration
        self.onEvent = onEvent
        super.init()
    }

    private(set) lazy var tabBar: UITabBar = {
        let bar = UITabBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.accessibilityIdentifier = "runtime.app-tabs"
        let items = configuration.tabs.enumerated().map { index, entry in
            let item = UITabBarItem(title: entry.title, image: entry.image, tag: index)
            item.accessibilityIdentifier = "runtime.tab.\(entry.id)"
            return item
        }
        bar.items = items
        bar.selectedItem = items.first { configuration.tabs[$0.tag].id == configuration.selectedTab }
        bar.delegate = self
        return bar
    }()

    private(set) lazy var menuItem: UIBarButtonItem? = {
        guard !configuration.menu.isEmpty else { return nil }
        let actions = configuration.menu.map { entry in
            UIAction(title: entry.title, image: entry.image, identifier: UIAction.Identifier("runtime.menu.\(entry.id)")) { [weak self] _ in
                self?.onEvent("menu", entry.id)
            }
        }
        let menu = UIMenu(title: configuration.title, children: actions)
        let button = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal.circle"), menu: menu)
        button.accessibilityIdentifier = "runtime.app-menu"
        button.accessibilityLabel = "应用菜单"
        return button
    }()

    /// Keep the same views and focus when the web router confirms a tab or handles a history change.
    func updateSelection(_ next: CloudAppNavigation) -> Bool {
        guard configuration.title == next.title, configuration.appearance == next.appearance,
              configuration.tabs == next.tabs, configuration.menu == next.menu else { return false }
        configuration = next
        restoreSelection()
        return true
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        guard tabBar === self.tabBar, let index = tabBar.items?.firstIndex(where: { $0 === item }) else { return }
        // A web navigation guard may cancel this request. Wait for a confirmed route before selecting it.
        restoreSelection()
        onEvent("tab", configuration.tabs[index].id)
    }

    private func restoreSelection() {
        guard let index = configuration.tabs.firstIndex(where: { $0.id == configuration.selectedTab }) else { return }
        tabBar.selectedItem = tabBar.items?[index]
    }
}
