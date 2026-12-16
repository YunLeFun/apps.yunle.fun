import SwiftUI

struct BrowsingHistoryView: View {
    @ObservedObject var history: BrowsingHistory
    @EnvironmentObject private var catalog: CatalogStore
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                Toggle("记录浏览历史", isOn: Binding(get: { history.enabled }, set: history.setEnabled))
                    .disabled(history.unreadable)
            } footer: {
                Text("仅在本机保存最近浏览的 100 个公开云应用详情。游客和各账号分别记录，关闭后保留已有记录。")
            }
            if let error = history.error {
                Text(error).foregroundStyle(.secondary)
            }
            if history.visits.isEmpty && !history.unreadable {
                ContentStateView(title: "暂无浏览历史", systemImage: "clock",
                                 message: history.enabled ? "看过的应用详情会显示在这里。" : "已暂停记录浏览历史。")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(history.visits) { visit in
                        let app = visit.id.author == nil ? catalog.applications.first { $0.id == visit.id.applicationID } : nil
                        NavigationLink {
                            if let app {
                                ApplicationDetailView(application: app)
                            } else if let author = visit.id.author {
                                AuthorHistoryDetail(login: author, applicationID: visit.id.applicationID)
                            } else {
                                ContentStateView(title: "暂时无法打开", systemImage: "square.dashed",
                                                 message: "请刷新应用目录后重试，应用也可能已下架。")
                            }
                        } label: {
                            HStack(spacing: 12) {
                                if let app {
                                    ApplicationIcon(application: app, size: 42)
                                } else {
                                    Image(systemName: "square.dashed").frame(width: 42, height: 42).foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app?.name ?? visit.name).font(.headline)
                                    if let author = visit.id.author { Text("作者版本 · @\(author)").font(.subheadline) }
                                    Text(visit.date, format: .dateTime.year().month().day().hour().minute())
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 3)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { history.remove(visit.id) }
                        }
                    }
                }
            }
        }
        .navigationTitle("浏览历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { confirmClear = true }
                    .disabled(history.visits.isEmpty && !history.unreadable)
                    .confirmationDialog("清空本机浏览历史？", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("清空浏览历史", role: .destructive) { history.clear() }
                    } message: { Text("仅删除当前身份的浏览记录，不影响云居的最近使用。") }
            }
        }
    }
}

private struct AuthorHistoryDetail: View {
    let login: String
    let applicationID: String
    @State private var application: CloudApplication?
    @State private var failed = false

    var body: some View {
        Group {
            if let application {
                ApplicationDetailView(application: application)
            } else if failed {
                ContentStateView(title: "暂时无法打开", systemImage: "person.crop.circle",
                                 message: "请稍后重试，作者也可能已取消公开此应用。")
            } else {
                LoadingPlaceholder(label: "正在加载作者版本")
            }
        }
        .task {
            guard application == nil else { return }
            do {
                let profile = try await DeveloperProfileService().profile(login: login)
                try Task.checkCancellation()
                application = profile.items.first { $0.id == applicationID }
                failed = application == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
