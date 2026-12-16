import SwiftUI
import UIKit
import YunleSupportUI

struct HelpView: View {
    let logs: DiagnosticLogStore
    let accounts: AccountStore
    let navigateTab: (AppTab) -> Void
    @State private var document: Document?
    @State private var query = ""
    @State private var tipsResetNotice: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    private struct Document: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    init(logs: DiagnosticLogStore, accounts: AccountStore, navigateTab: @escaping (AppTab) -> Void) {
        self.logs = logs
        self.accounts = accounts
        self.navigateTab = navigateTab
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if #available(iOS 17, *) {
            content.listSectionSpacing(16)
        } else {
            content
        }
    }

    private var content: some View {
        List {
            if trimmedQuery.isEmpty {
                visualGuidesSection
                guideTopicsSection(HelpCatalog.guideTopics)
                faqSection(HelpCatalog.faqs)
                supportSection
                documentsSection
            } else {
                searchResultsSections
            }
        }
        .navigationTitle("帮助")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(dynamicTypeSize.isAccessibilitySize ? "搜索帮助" : "搜索帮助与常见问题"))
        .sheet(item: $document) { SafariView(url: $0.url) }
    }

    @ViewBuilder
    private var visualGuidesSection: some View {
        Section {
            if dynamicTypeSize.isAccessibilitySize {
                ForEach(HelpCatalog.visualGuides) { guide in
                    visualGuideRow(guide)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(HelpCatalog.visualGuides) { guide in
                            visualGuideCard(guide)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        } header: {
            Text("动画上手指南")
        } footer: {
            Text("轻点卡片查看分步动画演示，支持暂停和逐帧查看。")
        }
    }

    private func visualGuideCard(_ guide: HelpVisualGuide) -> some View {
        NavigationLink {
            HelpGuideDetailView(initialGuide: guide, navigateTab: navigateTab)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SettingsIconBadge(systemImage: guide.systemImage, color: guide.tint.color)
                    Spacer(minLength: 0)
                    Label("看演示", systemImage: "play.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(guide.tint.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            guide.tint.color.opacity(colorScheme == .dark ? 0.22 : 0.12),
                            in: Capsule()
                        )
                }
                Text(guide.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(guide.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(width: 204, alignment: .leading)
            .frame(minHeight: 112, alignment: .topLeading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(guide.title)，\(guide.subtitle)，查看动画演示")
        .accessibilityIdentifier("help.visual." + guide.id)
    }

    private func visualGuideRow(_ guide: HelpVisualGuide) -> some View {
        NavigationLink {
            HelpGuideDetailView(initialGuide: guide, navigateTab: navigateTab)
        } label: {
            SettingsRowLabel(
                guide.title,
                systemImage: guide.systemImage,
                color: guide.tint.color,
                subtitle: "\(guide.subtitle) · 查看动画演示"
            )
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("help.visual." + guide.id)
    }

    private func guideTopicsSection(_ topics: [HelpGuideTopic]) -> some View {
        Section("操作指南") {
            ForEach(topics) { topic in
                DisclosureGroup {
                    explanation(topic.body)
                    if let demo = topic.demo {
                        NavigationLink {
                            HelpGuideDetailView(initialGuide: HelpCatalog.visualGuide(for: demo), navigateTab: navigateTab)
                        } label: {
                            inlineActionLabel("查看动画演示", systemImage: "play.circle.fill", color: topic.tint.color)
                        }
                        .accessibilityIdentifier("help.demo.open." + demo.rawValue)
                    }
                    if let action = topic.action {
                        actionButton(action, tint: topic.tint.color)
                    }
                } label: {
                    SettingsRowLabel(topic.title, systemImage: topic.systemImage, color: topic.tint.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(topic.accessibilityID)
                }
            }
        }
    }

    private func faqSection(_ items: [HelpFAQItem]) -> some View {
        Section("常见问题") {
            ForEach(items) { item in
                faq(item)
            }
        }
    }

    private var supportSection: some View {
        Section {
            NavigationLink { FeedbackView(logs: logs, accounts: accounts) } label: {
                SettingsRowLabel(
                    "反馈与建议",
                    systemImage: "bubble.left.and.bubble.right.fill",
                    color: .blue,
                    subtitle: "提交问题或功能建议"
                )
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("help.feedback")

            if ContextualTipsCoordinator.isSupported {
                Button {
                    let outcome = ContextualTipsCoordinator.resetAllTips()
                    let message = outcome.noticeMessage
                    tipsResetNotice = message
                    UIAccessibility.post(notification: .announcement, argument: message)
                } label: {
                    SettingsRowLabel(
                        "重新显示操作提示",
                        systemImage: "lightbulb.fill",
                        color: .orange,
                        subtitle: "在云居与工坊再次展示新手提示"
                    )
                    .frame(minHeight: 44)
                }
                .tint(.primary)
                .accessibilityIdentifier("help.tips.reset")
            }
        } header: {
            Text("支持与提示")
        } footer: {
            if let tipsResetNotice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(tipsResetNotice)
                        .accessibilityIdentifier("help.tips.reset.notice")
                }
            }
        }
    }

    private var documentsSection: some View {
        Section("文档与条款") {
            ForEach(HelpCatalog.documents) { item in
                documentButton(item)
            }
        }
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        let result = HelpCatalog.filter(query: trimmedQuery)
        if result.isEmpty {
            Section {
                ContentStateView(
                    title: "没有找到相关帮助",
                    systemImage: "magnifyingglass",
                    message: "换个关键词试试，或直接向我们反馈遇到的问题。"
                )
                .accessibilityIdentifier("help.search.empty")
                NavigationLink { FeedbackView(logs: logs, accounts: accounts) } label: {
                    SettingsRowLabel(
                        "反馈与建议",
                        systemImage: "bubble.left.and.bubble.right.fill",
                        color: .blue,
                        subtitle: "提交问题或功能建议"
                    )
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("help.search.feedback")
            }
        } else {
            if !result.visualGuides.isEmpty {
                Section("动画上手指南") {
                    ForEach(result.visualGuides) { guide in
                        visualGuideRow(guide)
                    }
                }
            }
            if !result.guideTopics.isEmpty {
                guideTopicsSection(result.guideTopics)
            }
            if !result.faqs.isEmpty {
                faqSection(result.faqs)
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: HelpAction, tint: Color) -> some View {
        switch action {
        case .tab(let tab, let title, let id):
            Button { navigateTab(tab) } label: {
                HStack(spacing: 10) {
                    inlineActionLabel(title, systemImage: action.systemImage, color: tint)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .tint(.primary)
            .accessibilityIdentifier(id)
        case .settings(let title, let id):
            NavigationLink { SettingsView() } label: {
                inlineActionLabel(title, systemImage: action.systemImage, color: tint)
            }
            .accessibilityIdentifier(id)
        case .feedback(let title, let id):
            NavigationLink { FeedbackView(logs: logs, accounts: accounts) } label: {
                inlineActionLabel(title, systemImage: action.systemImage, color: tint)
            }
            .accessibilityIdentifier(id)
        }
    }

    private func inlineActionLabel(_ title: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 10) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(width: 22, alignment: .center)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44, alignment: .leading)
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 2)
    }

    private func faq(_ item: HelpFAQItem) -> some View {
        DisclosureGroup {
            explanation(item.answer)
            if let action = item.action {
                actionButton(action, tint: item.tint.color)
            }
        } label: {
            HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    FAQIconBadge(systemImage: item.systemImage, color: item.tint.color)
                }
                Text(item.question)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("help.faq." + item.id)
    }

    private func documentButton(_ item: HelpDocumentItem) -> some View {
        Button { document = Document(url: item.url) } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(
                    item.title,
                    systemImage: item.systemImage,
                    color: item.tint.color,
                    subtitle: item.subtitle
                )
                SettingsExternalLinkTrailing()
            }
            .frame(minHeight: 44)
        }
        .tint(.primary)
        .accessibilityHint("在应用内网页打开")
        .accessibilityIdentifier("help." + item.id)
    }
}

private struct FAQIconBadge: View {
    let systemImage: String
    let color: Color

    @ScaledMetric(wrappedValue: SettingsIconBadge.Metrics.containerSize, relativeTo: .body)
    private var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cornerRadius = size * SettingsIconBadge.Metrics.cornerRadius / SettingsIconBadge.Metrics.containerSize
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Image(systemName: systemImage)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(colorScheme == .dark ? 0.22 : 0.12), in: shape)
            .overlay(
                shape.strokeBorder(color.opacity(colorScheme == .dark ? 0.28 : 0.16), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}
