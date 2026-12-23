import SwiftUI

struct NativeRoomCreationView: View {
    @ObservedObject private var accounts: AccountStore
    @StateObject private var model: NativeRoomCreationStore
    @State private var draft: NativeRoomCreationDraft
    @State private var request: Task<Void, Never>?
    let games: [NativeGame]
    let initialGameID: String?
    let onCreated: (NativeGameRoomIntent) -> Void
    @Environment(\.dismiss) private var dismiss

    init(accounts: AccountStore, games: [NativeGame], gameID: String?, service: NativeRoomCreating = NativeRoomCreationService(),
         onCreated: @escaping (NativeGameRoomIntent) -> Void) {
        self.accounts = accounts; self.games = games; self.onCreated = onCreated
        let model = NativeRoomCreationStore(accounts: accounts, service: service)
        _model = StateObject(wrappedValue: model)
        initialGameID = games.first { $0.gameId == gameID && $0.supportsRoomCreation }?.gameId
        _draft = State(initialValue: model.operation?.draft ?? .init(gameID: initialGameID))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let code = model.operation?.inviteCode {
                    previousRoom(code)
                } else {
                    Section {
                        gameSelection
                        if draft.gameID == "chaos-athletics" {
                            Picker("参赛人数", selection: Binding(
                                get: { draft.raceLimit ?? (draft.automaticCapacity == 8 ? .eight : .four) },
                                set: { draft.raceLimit = $0 }
                            )) {
                                ForEach(NativeRoomCreationDraft.RaceLimit.allCases, id: \.self) { limit in
                                    Text("2–\(limit.rawValue) 人").tag(limit)
                                }
                            }.pickerStyle(.segmented).accessibilityIdentifier("games.create.raceLimit")
                        }
                        capacityRow
                    } footer: {
                        if draft.gameID == "chaos-athletics" {
                            Text("超过 4 人需房主开通八人房会员权益。进房后可关闭 AI 补位，按实际人数开赛。")
                        } else if draft.roomCapacity == 8 {
                            Text("已自动开启 8 人大房权益，进房后可随时切换游戏与桌型。")
                        } else if model.capacityStatus?.isUnavailable == true {
                            Text("会员权益核验暂时失败，当前默认创建标准 4 人房。")
                        } else {
                            Text("最多 4 人同房；会员自动解锁 8 人大房。")
                        }
                    }.disabled(model.operation != nil || model.isCreating)
                    Section {
                        Toggle(isOn: $draft.isPublic) {
                            Label("公开房间", systemImage: draft.isPublic ? "globe" : "lock.fill")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("games.create.public")
                        if !draft.isPublic {
                            Toggle(isOn: $draft.allowGuestJoin) {
                                Label("好友免登录", systemImage: "person.badge.key")
                                    .foregroundStyle(.primary)
                            }
                            .accessibilityIdentifier("games.create.guestJoin")
                        }
                    } footer: {
                        if draft.isPublic {
                            Text("房间会显示在公开房间列表，其他玩家可以直接加入。")
                        } else if draft.allowGuestJoin {
                            Text("仅凭房间号或邀请链接加入；开启免登录后，好友扫码或点链接可直接进房。")
                        } else {
                            Text("仅凭房间号或邀请链接加入，不显示在公开房间列表。")
                        }
                    }.disabled(model.operation != nil || model.isCreating)
                    .onChange(of: draft.isPublic) { isPublic in
                        if isPublic { draft.allowGuestJoin = false }
                    }
                    creationActions
                }
            }
            .navigationTitle("创建房间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { request?.cancel(); dismiss() }
                        .foregroundStyle(.primary)
                }
            }
            .interactiveDismissDisabled(model.isCreating)
            .task { await probeCapacity() }
            .onDisappear { request?.cancel() }
        }
    }

    private var capacityRow: some View {
        LabeledContent("房间规格") {
            HStack(spacing: 6) {
                if model.isCheckingCapacity {
                    ProgressView().scaleEffect(0.75)
                }
                if draft.roomCapacity == 8 {
                    Label("8 人大房", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("标准 4 人房")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func probeCapacity() async {
        guard accounts.user?.isUsable == true, model.operation == nil else { return }
        await model.refreshCapacity()
        guard model.operation == nil, let status = model.capacityStatus else { return }
        draft.automaticCapacity = status.maxCapacity == 8 ? 8 : 4
    }

    private var selectedGame: NativeGame? {
        games.first { $0.gameId == draft.gameID }
    }

    @ViewBuilder private var gameSelection: some View {
        let choices = games.filter(\.supportsRoomCreation)
        let summary = RoomGameLabel(game: selectedGame, gameID: draft.gameID)
        if choices.isEmpty || model.operation != nil {
            summary
        } else {
            NavigationLink {
                RoomGamePicker(games: choices, selection: $draft.gameID)
            } label: {
                summary
                Text(draft.gameID == nil ? "选择" : "切换")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .accessibilityIdentifier("games.create.game")
        }
    }

    private func previousRoom(_ code: String) -> some View {
        Group {
            Section("上次创建的房间") {
                RoomGameLabel(game: selectedGame, gameID: draft.gameID)
                LabeledContent(draft.isPublic ? "公开房间" : "私密房间") {
                    Text(code).font(.title2.monospaced().bold()).foregroundStyle(.primary).textSelection(.enabled)
                }
            }
            Group {
                if #available(iOS 26, *) {
                    GlassEffectContainer(spacing: 12) { previousRoomActions }
                } else {
                    previousRoomActions
                }
            }
            .controlSize(.large)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private var previousRoomActions: some View {
        VStack(spacing: 12) {
            Button { submit() } label: {
                Text("进入已创建的房间").font(.headline).frame(maxWidth: .infinity)
            }
            .roomActionStyle(prominent: true)
            .accessibilityIdentifier("games.create.enter")

            Button {
                model.startAnother()
                draft = .init(gameID: initialGameID)
            } label: {
                Label("创建另一个房间", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .roomActionStyle(prominent: false)
        }
    }

    private var creationActions: some View {
        VStack(spacing: 12) {
            if let error = model.error {
                Text(error).foregroundStyle(.red).accessibilityIdentifier("games.create.error")
            }
            Button { submit(consent: model.needsConsent) } label: {
                HStack {
                    if model.isCreating {
                        ProgressView().tint(.white)
                        Text("正在创建房间…")
                    } else {
                        Text(model.needsConsent ? "允许使用当前账号并创建" : model.operation == nil ? "创建并进入房间" : "重试创建")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .roomActionStyle(prominent: true)
            .controlSize(.large)
            .disabled(model.isCreating)
            .accessibilityIdentifier("games.create.submit")
            Text(model.operation == nil ? "使用当前云乐坊账号创建房间。" : "为避免重复创房，重试将使用原来的游戏和公开设置。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func submit(consent: Bool = false) {
        guard request == nil else { return }
        request = Task {
            defer { request = nil }
            guard let room = await model.create(draft, consent: consent), !Task.isCancelled else { return }
            onCreated(room); dismiss()
        }
    }
}

private extension View {
    @ViewBuilder
    func roomActionStyle(prominent: Bool) -> some View {
        if #available(iOS 26, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass).foregroundStyle(.primary) }
        } else {
            if prominent { buttonStyle(.borderedProminent) }
            else { buttonStyle(.bordered).tint(.secondary) }
        }
    }
}

private extension NativeGame {
    var supportsRoomCreation: Bool {
        isPlayable && mode(id: "online")?.available == true && NativeRoomCreationDraft.rulesets[gameId] != nil
    }
}

private struct RoomGameLabel: View {
    let game: NativeGame?
    let gameID: String?

    var body: some View {
        HStack(spacing: 12) {
            if let game {
                GameArtworkIcon(game: game, size: 52)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "gamecontroller.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, height: 52)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            Text(game?.name ?? gameID ?? "先开房，再选游戏")
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

private struct RoomGamePicker: View {
    let games: [NativeGame]
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            option(nil)
            Section("联机游戏") {
                ForEach(games) { game in option(game) }
            }
        }
        .navigationTitle("选择游戏")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ game: NativeGame?) -> some View {
        Button {
            selection = game?.gameId
            dismiss()
        } label: {
            HStack {
                RoomGameLabel(game: game, gameID: game?.gameId)
                if selection == game?.gameId {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == game?.gameId ? .isSelected : [])
        .accessibilityIdentifier("games.create.option.\(game?.gameId ?? "later")")
    }
}
