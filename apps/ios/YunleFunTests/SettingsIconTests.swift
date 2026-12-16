import SwiftUI
import XCTest
import YunleSupportUI

@MainActor
final class SettingsIconTests: XCTestCase {
    func testProfileIconAppearance() throws {
        let shortcuts = ["tray.fill", "wallet.pass.fill", "square.and.pencil", "hammer.fill"]
        let symbols = ["person.2.fill", "qrcode", "lock.shield", "person.crop.circle",
                       "questionmark.circle", "bubble.left.and.bubble.right.fill", "flag.fill", "info.circle"]
        let colors: [Color] = [.blue, .blue, .teal, .teal, .blue, .blue, .blue, .gray]
        for scheme in [ColorScheme.light, .dark] {
            let content = VStack(spacing: 20) {
                HStack(spacing: 24) {
                    ForEach(0..<4) { index in
                        SettingsIconBadge(systemImage: shortcuts[index],
                                     color: [Color.blue, .teal, .indigo, .blue][index], style: .shortcut)
                    }
                }
                HStack(spacing: 12) {
                    ForEach(symbols.indices, id: \.self) { index in
                        SettingsIconBadge(systemImage: symbols[index], color: colors[index])
                    }
                }
            }
            .padding(20)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 3
            let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
            attachment.name = "Profile-\(scheme)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
