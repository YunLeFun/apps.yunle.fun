import SwiftUI
import YunleSupportUI

struct SupportHubView: View {
    let logs: DiagnosticLogStore
    @ObservedObject var accounts: AccountStore
    @State private var showWebsite = false

    var body: some View {
        Group {
            if #available(iOS 17, *) {
                content.listSectionSpacing(16)
            } else {
                content
            }
        }
        .navigationTitle("支持与反馈")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWebsite) { SupportWebsiteView(accounts: accounts) }
        .onChange(of: accounts.identityGeneration) { _ in showWebsite = false }
    }

    private var content: some View {
        List {
            Section {
                NavigationLink { FeedbackView(logs: logs, accounts: accounts) } label: {
                    SettingsRowLabel("提交反馈", systemImage: "square.and.pencil", color: .blue, subtitle: "反馈问题或提交功能建议")
                }
                .accessibilityIdentifier("support.compose")
            }
            Section("我的记录") {
                NavigationLink { MyFeedbackView(accounts: accounts) } label: {
                    SettingsRowLabel("我的反馈", systemImage: "bubble.left.and.bubble.right.fill", color: .indigo)
                }
                .accessibilityIdentifier("support.tickets")
                if accounts.user != nil {
                    NavigationLink { MyReportsView() } label: {
                        SettingsRowLabel("我的举报", systemImage: "flag.fill", color: .orange)
                    }
                    .accessibilityIdentifier("support.reports")
                }
            }
            Section("更多支持") {
                NavigationLink { DiagnosticToolsView(logs: logs, accounts: accounts) } label: {
                    SettingsRowLabel("诊断与支持", systemImage: "stethoscope", color: .teal, subtitle: "诊断日志、邮件与微信客服")
                }
                .accessibilityIdentifier("support.tools")
                NavigationLink { SupportBoardView(accounts: accounts) } label: {
                    SettingsRowLabel("需求墙与路线图", systemImage: "lightbulb.fill", color: .orange)
                }
                .accessibilityIdentifier("support.board")
                Button { showWebsite = true } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel("完整支持中心", systemImage: "globe", color: .blue)
                        SettingsExternalLinkTrailing()
                    }.frame(minHeight: 44)
                }
                .tint(.primary)
                .accessibilityHint("在应用内网页打开")
                .accessibilityIdentifier("feedback.support-website")
            }
            if accounts.user != nil {
                Section {
                    NavigationLink { SupportManagementView(accounts: accounts) } label: {
                        SettingsRowLabel("反馈管理", systemImage: "person.badge.key", color: .gray)
                    }
                    .accessibilityIdentifier("support.manage")
                }
            }
        }
    }
}
