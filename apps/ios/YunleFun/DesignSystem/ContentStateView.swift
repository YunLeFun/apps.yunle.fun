import SwiftUI

/// A quiet system indicator shared by page overlays and toolbar items.
/// Fast requests finish before it appears; cancellation never leaves it visible.
struct LoadingIndicator: View {
    var isLoading = true
    var label = "正在载入"
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .opacity(isLoading && isVisible ? 1 : 0)
            .accessibilityLabel(Text(label))
            .accessibilityHidden(!isLoading || !isVisible)
            .allowsHitTesting(false)
            .task(id: isLoading) {
                isVisible = false
                guard isLoading else { return }
                do { try await Task.sleep(nanoseconds: 200_000_000) }
                catch { return }
                guard !Task.isCancelled else { return }
                isVisible = true
            }
    }
}

/// Use in a section or a standalone loading branch. Lists use loadingOverlay instead.
struct LoadingPlaceholder: View {
    let label: String

    var body: some View {
        LoadingIndicator(label: label)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

private struct PageLoadingModifier: ViewModifier {
    let isLoading: Bool
    let label: String
    let identifier: String?
    let refresh: (@MainActor () async -> Void)?
    @State private var isRefreshing = false

    func body(content: Content) -> some View {
        let page = content.overlay(alignment: .center) {
            if isLoading && !isRefreshing {
                LoadingIndicator(label: label)
                    .accessibilityIdentifier(identifier ?? "page.loading")
            }
        }
        if let refresh {
            page.yunleRefreshable {
                isRefreshing = true
                defer { isRefreshing = false }
                await refresh()
            }
        } else {
            page
        }
    }
}

extension View {
    /// Keep existing content (including a loaded empty state) visible during refresh.
    /// Pass pull-to-refresh here so only the system refresh control is shown.
    func loadingOverlay(_ isLoading: Bool, hasContent: Bool = false, label: String = "正在载入",
                        identifier: String? = nil, refresh: (@MainActor () async -> Void)? = nil) -> some View {
        modifier(PageLoadingModifier(isLoading: isLoading && !hasContent, label: label,
                                     identifier: identifier, refresh: refresh))
    }
}

struct ContentStateView: View {
    let title: String
    let systemImage: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        if #available(iOS 17, *) {
            // The system view keeps spacing, type and symbol rendering in step
            // with each OS release.
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(message)
            } actions: {
                if let actionTitle, let action {
                    actionButton(actionTitle, action)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            legacy
        }
    }

    private func actionButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .foregroundStyle(Color(uiColor: .systemBackground))
                .background(Color.primary, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var legacy: some View {
        VStack(spacing: 16) {
            Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let actionTitle, let action {
                actionButton(actionTitle, action)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

struct CatalogStatusView: View {
    @EnvironmentObject private var catalog: CatalogStore

    var body: some View {
        if catalog.isCached && catalog.error != nil {
            Label("暂时无法更新，显示已保存的目录", systemImage: "clock.arrow.circlepath")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

#if DEBUG
#Preview("首次载入") {
    NavigationStack {
        List { EmptyView() }
            .loadingOverlay(true, label: "正在载入好友")
            .navigationTitle("我的好友")
    }
}

#Preview("保留内容并静默刷新") {
    List {
        Label("云友", systemImage: "person.crop.circle")
        Section("局部加载") { LoadingPlaceholder(label: "正在读取资料") }
    }
    .loadingOverlay(true, hasContent: true)
}
#endif
