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
            VStack(alignment: .leading, spacing: 4) {
                Text(guide.title).font(.headline)
                Text("\(guide.subtitle) · 查看动画演示")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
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
                            Label("查看动画演示", systemImage: "play.circle")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("help.demo.open." + demo.rawValue)
                    }
                    if let action = topic.action {
                        actionButton(action)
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
                Label("反馈与建议", systemImage: "bubble.left.and.bubble.right")
                    .fixedSize(horizontal: false, vertical: true)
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
                    Label("重新显示操作提示", systemImage: "lightbulb")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("help.tips.reset")
            }
        } footer: {
            if let tipsResetNotice {
                Text(tipsResetNotice)
                    .accessibilityIdentifier("help.tips.reset.notice")
            }
        }
    }

    private var documentsSection: some View {
        Section("文档与条款") {
            documentButton("更多帮助文档", url: SupportContactLinks.documents, id: "documents")
            documentButton("隐私政策", url: SupportContactLinks.privacy, id: "privacy")
            documentButton("服务条款", url: SupportContactLinks.terms, id: "terms")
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
                    Label("反馈与建议", systemImage: "bubble.left.and.bubble.right")
                        .fixedSize(horizontal: false, vertical: true)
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
    private func actionButton(_ action: HelpAction) -> some View {
        switch action {
        case .tab(let tab, let title, let id):
            Button(title) { navigateTab(tab) }
                .frame(minHeight: 44)
                .accessibilityIdentifier(id)
        case .settings(let title, let id):
            NavigationLink { SettingsView() } label: {
                Text(title).frame(minHeight: 44)
            }
            .accessibilityIdentifier(id)
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func faq(_ item: HelpFAQItem) -> some View {
        DisclosureGroup {
            explanation(item.answer)
        } label: {
            Text(item.question).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("help.faq." + item.id)
    }

    private func documentButton(_ title: String, url: URL, id: String) -> some View {
        Button { document = Document(url: url) } label: {
            Label(title, systemImage: "arrow.up.right.square")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("help." + id)
    }
}
