import SwiftUI
import UIKit

/// Compact controls for a space the page has already reserved in its viewport.
struct CloudAppBar: Equatable {
    enum Kind: String { case header, segments, tools }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let icon: String?
        let selected: Bool
        let disabled: Bool
    }

    let kind: Kind
    let frame: CGRect
    let items: [Item]

    init?(_ payload: [String: Any]) {
        guard payload.count == 3, let name = payload["kind"] as? String, let kind = Kind(rawValue: name),
              let rect = payload["frame"] as? [String: Any], rect.count == 4,
              let x = CloudAppNavigation.integer(rect["x"], in: 0...2048),
              let y = CloudAppNavigation.integer(rect["y"], in: 0...2048),
              let width = CloudAppNavigation.integer(rect["width"], in: 44...2048),
              let height = CloudAppNavigation.integer(rect["height"], in: 44...56),
              let entries = payload["items"] as? [[String: Any]], (1...10).contains(entries.count) else { return nil }
        var items = [Item]()
        for entry in entries {
            guard let id = CloudAppNavigation.identifier(entry["id"]), !items.contains(where: { $0.id == id }),
                  let title = CloudAppNavigation.label(entry["title"], limit: kind == .segments ? 12 : 32),
                  let selected = CloudAppNavigation.boolean(entry["selected"]) else { return nil }
            switch kind {
            case .segments:
                guard entry.count == 3 else { return nil }
                items.append(Item(id: id, title: title, icon: nil, selected: selected, disabled: false))
            case .header, .tools:
                guard entry.count == 5, let icon = CloudAppNavigation.symbol(entry["icon"]),
                      let disabled = CloudAppNavigation.boolean(entry["disabled"]) else { return nil }
                items.append(Item(id: id, title: title, icon: icon, selected: selected, disabled: disabled))
            }
        }
        if kind == .segments {
            guard items.count >= 2, items.filter(\.selected).count == 1 else { return nil }
        } else if kind == .header {
            guard (2...4).contains(items.count), width >= 80 + 44 * (items.count - 1) else { return nil }
        }
        self.kind = kind
        self.frame = CGRect(x: x, y: y, width: width, height: height)
        self.items = items
    }
}

struct CloudAppBarView: View {
    let bar: CloudAppBar
    let select: (String) -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    @GestureState private var hovered: String?

    var body: some View {
        if bar.kind == .header, let primary = bar.items.first {
            HStack(spacing: 8) {
                Button { select(primary.id) } label: {
                    HStack(spacing: 4) {
                        Text(primary.title).font(.subheadline.bold()).lineLimit(1).truncationMode(.head)
                        Image(systemName: primary.icon ?? "chevron.down").font(.caption.bold())
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(primary.disabled)
                .accessibilityIdentifier("runtime.header.\(primary.id)")
                .frame(maxWidth: bar.frame.width > 620 ? 186 : .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ForEach(bar.items.dropFirst()) { item in
                        Button { select(item.id) } label: {
                            label(item).frame(width: 44, height: 44).contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(item.selected ? Color.accentColor : .primary)
                        .disabled(item.disabled)
                        .accessibilityLabel(item.title)
                        .accessibilityIdentifier("runtime.header.\(item.id)")
                    }
                }
                .modifier(BarSurface(opaque: opaque))
            }
        } else {
            strip
        }
    }

    private var strip: some View {
        GeometryReader { geometry in
            let width = max(44, (geometry.size.width - 8) / CGFloat(bar.items.count))
            let canSlide = bar.kind == .segments && width > 44 && bar.items.allSatisfy { $0.title.count <= 3 }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(bar.items) { item in
                            let highlighted = hovered.map { $0 == item.id } ?? item.selected
                            Button { select(item.id) } label: {
                                label(item)
                                    .frame(minWidth: width, minHeight: 44)
                                    .contentShape(Rectangle())
                                    .background {
                                        if highlighted {
                                            Capsule().fill(Color(uiColor: .tertiarySystemBackground).opacity(0.88))
                                                .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                                                .padding(.vertical, 2)
                                                .matchedGeometryEffect(id: bar.kind == .segments ? "selection" : item.id, in: selection)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(highlighted ? Color.accentColor : .primary)
                            .accessibilityLabel(item.title)
                            .accessibilityAddTraits(item.selected ? .isSelected : [])
                            .accessibilityIdentifier("runtime.\(bar.kind.rawValue).\(item.id)")
                            .disabled(item.disabled)
                            .id(item.id)
                        }
                    }
                    .frame(minHeight: geometry.size.height)
                    .padding(.horizontal, 4)
                    .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84), value: bar.items)
                    .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.88), value: hovered)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 8)
                    .updating($hovered) { value, current, _ in
                        current = target(value, width: width)
                    }
                    .onEnded { value in
                        if let id = target(value, width: width) { select(id) }
                    }, including: canSlide ? .all : .subviews)
                .onAppear { revealSelection(proxy) }
                .onChange(of: bar.items) { _ in revealSelection(proxy) }
            }
        }
        .clipShape(Capsule())
        .modifier(BarSurface(opaque: opaque))
    }

    private func target(_ gesture: DragGesture.Value, width: CGFloat) -> String? {
        guard abs(gesture.translation.width) > abs(gesture.translation.height),
              abs(gesture.translation.height) < 44 else { return nil }
        let index = Int((gesture.location.x - 4) / width)
        return bar.items[max(0, min(index, bar.items.count - 1))].id
    }

    @ViewBuilder
    private func label(_ item: CloudAppBar.Item) -> some View {
        if let icon = item.icon {
            Image(systemName: UIImage(systemName: icon) == nil ? "circle" : icon)
                .font(.title3.weight(.medium))
        } else {
            Text(item.title).font(.subheadline.weight(item.selected ? .bold : .medium))
                .fixedSize(horizontal: true, vertical: false).padding(.horizontal, 2)
        }
    }

    private func revealSelection(_ proxy: ScrollViewProxy) {
        if bar.kind == .segments, let item = bar.items.first(where: \.selected) {
            proxy.scrollTo(item.id, anchor: .center)
        }
    }
}

private struct BarSurface: ViewModifier {
    let opaque: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if opaque {
            content.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        } else if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
