import SwiftUI

struct FilterChipOption<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    var systemImage: String? = nil
    var count: Int? = nil
    var accessibilityID: String? = nil
}

struct FilterChipBar<ID: Hashable>: View {
    let options: [FilterChipOption<ID>]
    @Binding var selection: ID
    var accessibilityIdentifierPrefix: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options) { option in
                        let isSelected = selection == option.id
                        Button {
                            guard selection != option.id else { return }
                            selection = option.id
                        } label: {
                            HStack(spacing: 5) {
                                if let systemImage = option.systemImage {
                                    Image(systemName: systemImage)
                                        .font(.caption.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                                Text(option.title)
                                    .font(.subheadline.weight(.semibold))
                                if let count = option.count {
                                    Text("\(count)")
                                        .font(.caption.monospacedDigit().weight(.medium))
                                        .foregroundStyle(isSelected ? Color(uiColor: .systemBackground).opacity(0.9) : Color.secondary)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(isSelected ? Color.primary : Color(uiColor: .secondarySystemGroupedBackground))
                            }
                            .overlay {
                                if !isSelected {
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color(uiColor: .separator).opacity(0.4), lineWidth: 0.75)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .animation(reduceMotion ? nil : Motion.fade, value: isSelected)
                        .buttonStyle(PressableButtonStyle())
                        .id(option.id)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel(accessibilityText(for: option))
                        .accessibilityIdentifier(option.accessibilityID ?? "\(accessibilityIdentifierPrefix ?? "filter").\(String(describing: option.id))")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .onAppear {
                proxy.scrollTo(selection, anchor: .center)
            }
            .onChange(of: selection) { next in
                withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(next, anchor: .center)
                }
            }
        }
        .haptic(.selection, trigger: selection)
    }

    private func accessibilityText(for option: FilterChipOption<ID>) -> String {
        if let count = option.count {
            return "\(option.title)，\(count) 项"
        }
        return option.title
    }
}
