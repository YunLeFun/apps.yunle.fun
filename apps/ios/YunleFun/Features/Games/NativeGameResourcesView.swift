import SwiftUI

struct NativeGameResourcePreparation: Identifiable {
    let id = UUID()
    let game: NativeGame
    let profileID: UUID
    let boundary: AccountRequestBoundary
}

struct NativeGameResourcesView: View {
    let selection: NativeGameResourcePreparation
    @ObservedObject var cache: NativeGameResourceCache
    var startLanHost: ((NativeGame) -> Void)? = nil
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @AppStorage("applicationCache.wifiOnly") private var wifiOnly = true
    private var isCurrent: Bool {
        selection.boundary == AccountRequestBoundary(uid: accounts.user?.id, generation: accounts.identityGeneration)
    }
    private var entry: NativeGameResourceCacheEntry? {
        cache.entry(gameID: selection.game.gameId, profileID: selection.profileID)
    }
    private var isOfflineReady: Bool {
        cache.hasOfflineBundle(gameID: selection.game.gameId)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        GameArtworkIcon(game: selection.game, size: 52)
                        Text(selection.game.name).font(.headline)
                    }
                    if isOfflineReady {
                        Label("已离线缓存 · 断网可玩", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(Color.green)
                    }
                    if let entry {
                        if selection.game.resourceVersion == nil || selection.game.resourceVersion == entry.version {
                            Label("资源已准备", systemImage: "checkmark.circle")
                        } else {
                            Label("可准备新版本资源", systemImage: "arrow.triangle.2.circlepath")
                        }
                        LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))
                        LabeledContent("资源数", value: String(entry.resourceCount))
                        Text(entry.preparedAt, style: .relative).font(.footnote).foregroundStyle(.secondary)
                    } else { Text("下载离线游戏包到本机后，飞行模式冷启动和断网局域网派对都能直接开玩。") }
                } footer: { Text("离线游戏包保存在本机独立空间，支持断网冷启动与局域网手机扫码；在线联机房间仍需联网。") }
                if isOfflineReady, selection.game.gameId == "chaos-athletics", let startLanHost {
                    Section {
                        Button {
                            dismiss()
                            startLanHost(selection.game)
                        } label: {
                            Label("启动离线局域网大屏（手机扫码）", systemImage: "qrcode")
                        }
                        .accessibilityIdentifier("games.resources.lan-host")
                    } footer: { Text("将 iPad 与朋友手机连到同一 Wi-Fi 或个人热点，手机扫码即可免登录直连。") }
                }
                Section {
                    if cache.isBusy {
                        if cache.downloadingGameID == selection.game.gameId {
                            ProgressView(value: cache.progress) { Text("正在下载离线游戏包") }
                            Button("取消下载") { cache.cancel() }
                        } else { Text("正在准备其他游戏的资源。") }
                    } else if let raw = selection.game.resourceManifestURL, let manifest = URL(string: raw) {
                        Button(isOfflineReady ? "更新离线游戏包" : "下载离线游戏包") {
                            guard isCurrent else { return }
                            cache.download(manifestURL: manifest, gameID: selection.game.gameId,
                                           profileID: selection.profileID, wifiOnly: wifiOnly)
                        }
                        .disabled(!isCurrent)
                        .accessibilityIdentifier("games.resources.prepare")
                    }
                    Toggle("仅在 Wi-Fi 下准备", isOn: $wifiOnly)
                        .onChange(of: wifiOnly) { _ in cache.cancel() }
                } footer: { Text("单款最多准备 25 MB，已登记资源合计最多 200 MB。") }
                if let error = cache.error {
                    Section { Text(error).foregroundStyle(.secondary).accessibilityIdentifier("games.resources.error") }
                }
                if cache.hasResources(profileID: selection.profileID) {
                    Section {
                        Button("清理游戏资源缓存", role: .destructive) { confirmClear = true }
                            .disabled(!isCurrent || cache.isClearing)
                    } footer: { Text("同一游戏空间的资源一起清理，游戏存档和登录会保留。") }
                }
            }
            .navigationTitle("游戏资源").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("清理这个游戏空间的资源缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清理资源缓存", role: .destructive) {
                    guard isCurrent else { return }
                    Task { await cache.clear(profileID: selection.profileID) }
                }
            } message: { Text("共享此空间的其他游戏资源也会清理。账号、登录和游戏存档都会保留。") }
        }
    }
}
