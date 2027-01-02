import SwiftUI
import UIKit

/// Edge controls laid out by the host, or a legacy slot reserved by a web page.
struct CloudAppBar: Equatable {
    enum Kind: String { case header, segments, tools }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let icon: String?
        let selected: Bool
        let disabled: Bool
    }

    enum Position: Equatable {
        case top, bottom
        case frame(CGRect)
    }

    let kind: Kind
    let position: Position
    let items: [Item]

    init?(_ payload: [String: Any]) {
        guard payload.count == 3, let name = payload["kind"] as? String, let kind = Kind(rawValue: name),
              let entries = payload["items"] as? [[String: Any]], (1...10).contains(entries.count) else { return nil }
        switch payload["placement"] as? String {
        case "top": position = .top
        case "bottom": position = .bottom
        case nil:
            guard let rect = payload["frame"] as? [String: Any], rect.count == 4,
                  let x = CloudAppNavigation.integer(rect["x"], in: 0...2048),
                  let y = CloudAppNavigation.integer(rect["y"], in: 0...2048),
                  let width = CloudAppNavigation.integer(rect["width"], in: 44...2048),
                  let height = CloudAppNavigation.integer(rect["height"], in: 44...56) else { return nil }
            position = .frame(CGRect(x: x, y: y, width: width, height: height))
        default: return nil
        }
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
            guard (2...4).contains(items.count) else { return nil }
            if case .frame(let frame) = position, frame.width < CGFloat(80 + 44 * (items.count - 1)) { return nil }
        }
        self.kind = kind
        self.items = items
    }

    var titleWidth: CGFloat {
        if case .frame(let frame) = position, frame.width > 620 { return 186 }
        return .infinity
    }
}

/// The only coordinate space here is the WKWebView's bounds. Rotation does not call JavaScript.
struct CloudAppBarLayout {
    private(set) var frames = [CloudAppBar.Kind: CGRect]()
    let panelArea: CGRect
    let fits: Bool

    init(bars: [CloudAppBar], bounds: CGRect, insets: UIEdgeInsets) {
        let safe = bounds.inset(by: insets)
        let edge = safe.insetBy(dx: 12, dy: 0)
        let wide = bounds.width >= 780 && bounds.height <= 540 && edge.width >= 540
        let rowHeight: CGFloat = 46
        let gap: CGFloat = 8
        var top = safe.minY + gap
        var bottom = safe.maxY - gap
        var hasRoom = true
        for bar in bars {
            if case .frame(let frame) = bar.position { frames[bar.kind] = frame }
        }

        // Stable order regardless of component mount order. Only an actual control owns touches.
        for position in [CloudAppBar.Position.top, .bottom] {
            let group = bars.filter { $0.position == position }
            if group.isEmpty { continue }
            let paired = wide && group.contains { $0.kind == .header } && group.contains { $0.kind == .segments }
            let order: [CloudAppBar.Kind] = [.header, .segments, .tools]
            let rows = group.count - (paired ? 1 : 0)
            let extent = CGFloat(rows) * (rowHeight + gap)
            var y = position == .top ? top : bottom - extent + gap
            if position == .top { top += extent } else { bottom -= extent }
            for kind in order {
                guard let bar = group.first(where: { $0.kind == kind }) else { continue }
                let headerWidth = min(340, floor(edge.width * 0.44))
                let width: CGFloat
                let x: CGFloat
                if paired && kind != .tools {
                    width = kind == .header ? headerWidth : edge.width - headerWidth - gap
                    x = kind == .header ? edge.minX : edge.minX + headerWidth + gap
                } else {
                    let ideal = kind == .tools ? CGFloat(bar.items.count) * 48 + 8 : 620
                    width = min(edge.width, ideal)
                    x = wide && kind == .tools ? edge.minX : edge.midX - width / 2
                }
                let minimum = kind == .header ? CGFloat(80 + 44 * (bar.items.count - 1)) : 52
                if width < minimum { hasRoom = false }
                frames[kind] = CGRect(x: x, y: y, width: width, height: rowHeight)
                if !(paired && kind == .header) { y += rowHeight + gap }
            }
        }
        fits = hasRoom && top <= bottom + gap
        panelArea = CGRect(x: safe.minX, y: top, width: safe.width, height: max(0, bottom - top))
    }
}

struct CloudAppBarView: View {
    let bar: CloudAppBar
    let select: (String) -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var characterWidth: CGFloat = 15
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
                .frame(maxWidth: bar.titleWidth, alignment: .leading)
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
            // If labels need to scroll (including larger Dynamic Type), a pan must never also select.
            let canSlide = bar.kind == .segments && width > 44 && bar.items.allSatisfy {
                CGFloat($0.title.count) * characterWidth + 4 <= width
            }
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
