import SwiftUI
import UIKit

/// A bounded set of display controls. No URLs, executable actions, or native device access.
struct CloudAppPanel: Equatable {
    struct Choice: Identifiable, Equatable {
        let id: String
        let title: String
    }

    struct Row: Identifiable, Equatable {
        enum Control: Equatable {
            case action(icon: String, selected: Bool)
            case choice([Choice], selected: String?)
            case slider(range: ClosedRange<Int>, step: Int, value: Int)
        }
        let id: String
        let title: String
        let control: Control

        init?(_ entry: [String: Any]) {
            guard let id = CloudAppNavigation.identifier(entry["id"]),
                  let title = CloudAppNavigation.label(entry["title"], limit: 32) else { return nil }
            self.id = id
            self.title = title
            switch entry["kind"] as? String {
            case "action":
                guard entry.count == 5, let icon = CloudAppNavigation.symbol(entry["icon"]),
                      let selected = CloudAppNavigation.boolean(entry["selected"]) else { return nil }
                control = .action(icon: icon, selected: selected)
            case "choice":
                guard Set(entry.keys).isSubset(of: ["kind", "id", "title", "options", "value"]),
                      let items = entry["options"] as? [[String: Any]], (2...4).contains(items.count) else { return nil }
                var options = [Choice]()
                for item in items {
                    guard item.count == 2, let key = CloudAppNavigation.identifier(item["id"]),
                          let name = CloudAppNavigation.label(item["title"], limit: 12),
                          !options.contains(where: { $0.id == key }) else { return nil }
                    options.append(Choice(id: key, title: name))
                }
                let value = entry["value"] as? String
                guard entry["value"] == nil || options.contains(where: { $0.id == value }) else { return nil }
                control = .choice(options, selected: value)
            case "slider":
                guard entry.count == 7, let low = CloudAppNavigation.integer(entry["min"]),
                      let high = CloudAppNavigation.integer(entry["max"]),
                      let step = CloudAppNavigation.integer(entry["step"]),
                      let value = CloudAppNavigation.integer(entry["value"]),
                      low < high, step > 0, (low...high).contains(value),
                      (high - low) % step == 0, (value - low) % step == 0 else { return nil }
                control = .slider(range: low...high, step: step, value: value)
            default:
                return nil
            }
        }
    }

    struct Group: Equatable {
        let title: String?
        let rows: [Row]
    }

    let id: String
    let title: String
    let subtitle: String?
    let preferredHeight: CGFloat?
    let sections: [Group]

    init?(payload: [String: Any]) {
        guard Set(payload.keys).isSubset(of: ["version", "id", "title", "subtitle", "preferredHeight", "sections"]),
              CloudAppNavigation.integer(payload["version"]) == 1,
              let id = CloudAppNavigation.identifier(payload["id"]),
              let title = CloudAppNavigation.label(payload["title"], limit: 32),
              let groups = payload["sections"] as? [[String: Any]], (1...6).contains(groups.count) else { return nil }
        self.id = id
        self.title = title
        if let height = payload["preferredHeight"] {
            guard let value = CloudAppNavigation.integer(height, in: 160...390) else { return nil }
            preferredHeight = CGFloat(value)
        } else {
            preferredHeight = nil
        }
        subtitle = CloudAppNavigation.label(payload["subtitle"], limit: 48)
        guard payload["subtitle"] == nil || subtitle != nil else { return nil }
        var sections = [Group]()
        var ids = Set<String>()
        for group in groups {
            let label = CloudAppNavigation.label(group["title"], limit: 32)
            guard group.count == (label == nil ? 1 : 2),
                  let items = group["rows"] as? [[String: Any]], !items.isEmpty,
                  items.count <= 32 - ids.count else { return nil }
            var rows = [Row]()
            for item in items {
                guard let row = Row(item), ids.insert(row.id).inserted else { return nil }
                rows.append(row)
            }
            sections.append(Group(title: label, rows: rows))
        }
        self.sections = sections
    }
}

struct CloudAppPanelView: View {
    let panel: CloudAppPanel
    let send: ([String: Any]) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var translation: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(panel.sections.indices, id: \.self) { index in
                        let section = panel.sections[index]
                        VStack(alignment: .leading, spacing: 0) {
                            if let title = section.title {
                                Text(title)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.vertical, 4)
                            }
                            ForEach(section.rows) { row in
                                if row.id != section.rows.first?.id { Divider() }
                                control(row)
                                    .frame(minHeight: 48)
                                    .accessibilityIdentifier("runtime.panel.\(row.id)")
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .id(panel.title)
        }
        .modifier(PanelSurface(opaque: reduceTransparency))
        .offset(y: translation)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: translation == 0)
        .accessibilityAction(.escape) { dismiss() }
    }

    private var header: some View {
        VStack(spacing: 0) {
            Capsule().fill(.secondary.opacity(0.5)).frame(width: 36, height: 5).padding(.top, 9)
            HStack(spacing: 8) {
                Text(panel.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let subtitle = panel.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭\(panel.title)")
                .accessibilityIdentifier("runtime.panel.close")
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 8)
            .updating($translation) { value, offset, _ in
                offset = max(0, value.translation.height)
            }
            .onEnded { value in
                if value.translation.height > 72 || (value.translation.height > 24 && value.predictedEndTranslation.height > 120) {
                    dismiss()
                }
            })
    }

    private func dismiss() {
        send(["kind": "dismiss", "panel": panel.id])
    }

    @ViewBuilder private func control(_ row: CloudAppPanel.Row) -> some View {
        switch row.control {
        case let .action(icon, selected):
            Button {
                send(["kind": "action", "panel": panel.id, "id": row.id])
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).frame(width: 24).accessibilityHidden(true)
                    Text(row.title).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark" : "chevron.right")
                        .font(.footnote.bold()).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .accessibilityAddTraits(selected ? .isSelected : [])
        case let .choice(options, selected):
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(row.title).fixedSize()
                    Spacer()
                    picker(row, options, selected).frame(minWidth: 152, idealWidth: 180, maxWidth: 240)
                }
                VStack(alignment: .leading) { Text(row.title); picker(row, options, selected) }
                    .padding(.vertical, 6)
            }
        case let .slider(range, step, value):
            PanelSlider(title: row.title, range: range, step: step, value: value) { value in
                send(["kind": "slider", "panel": panel.id, "id": row.id, "value": value])
            }
        }
    }

    private func picker(_ row: CloudAppPanel.Row, _ options: [CloudAppPanel.Choice], _ selected: String?) -> some View {
        Picker(row.title, selection: Binding(get: { selected }, set: { value in
            if let value {
                send(["kind": "choice", "panel": panel.id, "id": row.id, "value": value])
            }
        })) {
            ForEach(options) { Text($0.title).tag(Optional($0.id)) }
        }
        .pickerStyle(.segmented)
    }
}

private struct PanelSlider: View {
    let title: String
    let range: ClosedRange<Int>
    let step: Int
    let value: Int
    let update: (Int) -> Void
    @State private var dragging: Int?

    var body: some View {
        HStack {
            Text(title)
            Slider(value: Binding(get: { Double(dragging ?? value) }, set: { newValue in
                let level = Int(newValue.rounded())
                if dragging != nil { dragging = level }
                else { update(level) } // VoiceOver adjustments don't require a drag.
            }), in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step)) { editing in
                if editing { dragging = value }
                else if let final = dragging {
                    dragging = nil
                    update(final)
                }
            }
            .accessibilityLabel(title)
            Text("\(dragging ?? value)%").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 48)
        }
    }
}

private struct PanelSurface: ViewModifier {
    let opaque: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if opaque {
            content.background(Color(uiColor: .secondarySystemBackground), in: shape).clipShape(shape)
        } else if #available(iOS 26, *) {
            content.clipShape(shape).glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).clipShape(shape)
        }
    }
}
