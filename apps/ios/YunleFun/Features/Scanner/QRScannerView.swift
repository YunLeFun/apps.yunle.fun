import PhotosUI
import SafariServices
import SwiftUI

struct QRScannerView: View {
    let purpose: ScanPurpose
    var onRoom: ((NativeGameRoomIntent) -> Void)? = nil
    var onRoute: ((HomeRoute) -> Void)? = nil
    var initialImage: UIImage? = nil
    @State private var path: [NativeDestination] = []
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack(path: $path) {
            QRScannerContent(purpose: purpose, onRoom: onRoom, onRoute: onRoute, initialImage: initialImage, navigate: { path.append($0) })
                .navigationDestination(for: NativeDestination.self) { NativeDestinationView(destination: $0) }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
    }
}
private struct QRScannerContent: View {
    let onRoute: ((HomeRoute) -> Void)?
    let initialImage: UIImage?
    @State private var consumedImage = false
    let navigate: (NativeDestination) -> Void
    let onRoom: ((NativeGameRoomIntent) -> Void)?
    let purpose: ScanPurpose
    @StateObject private var model: QRScannerModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var catalog: CatalogStore
    @State private var pickingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var website: ScanWebsite?
    @AccessibilityFocusState private var resultFocused: Bool
    init(purpose: ScanPurpose, onRoom: ((NativeGameRoomIntent) -> Void)?, onRoute: ((HomeRoute) -> Void)?,
         initialImage: UIImage?, navigate: @escaping (NativeDestination) -> Void) {
        self.initialImage = initialImage
        self.onRoute = onRoute
        self.navigate = navigate
        self.onRoom = onRoom
        self.purpose = purpose; _model = StateObject(wrappedValue: QRScannerModel(purpose: purpose))
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var manual = false
    @State private var pendingEntry: String?

    private var showingResults: Bool { !model.candidates.isEmpty }

    @ViewBuilder private var scanner: some View {
        if showingResults {
            List {
                Section(model.candidates.count > 1 ? "识别到多个二维码，请选择" : "识别结果") {
                    if model.candidates.count > 1 && !model.positions.isEmpty {
                        GeometryReader { proxy in
                            ForEach(Array(model.candidates.enumerated()), id: \.element.id) { index, candidate in
                                if let point = model.positions[candidate.payload] {
                                    Button { model.choose(candidate) } label: {
                                        Text("\(index + 1)").bold().frame(width: 44, height: 44)
                                            .background(.blue, in: Circle()).foregroundStyle(.white)
                                    }.buttonStyle(.plain).accessibilityLabel("选择第 \(index + 1) 个二维码")
                                    .position(x: 22 + point.x * max(0, proxy.size.width - 44),
                                              y: 22 + point.y * (proxy.size.height - 44))
                                }
                            }
                        }.frame(height: 190).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                    }
                    ForEach(Array(model.candidates.enumerated()), id: \.element.id) { index, candidate in
                        HStack {
                            if model.candidates.count > 1 { Text("\(index + 1)").bold().foregroundStyle(.blue) }
                            result(candidate)
                        }
                    }
                }.accessibilityFocused($resultFocused)
                if initialImage == nil {
                    Section { Button("继续扫描") { model.continueScanning() }.accessibilityIdentifier("scanner.continue") }
                    Section { photoButton }
                }
            }
        } else if initialImage != nil {
            if let issue = model.issue { Label(issue, systemImage: "qrcode") }
            else { ProgressView("正在识别图片") }
        } else {
            ZStack {
                LinearGradient(colors: [Color.indigo.opacity(0.22), .cyan.opacity(0.12), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(.black).ignoresSafeArea()
                if let session = model.previewSession {
                    CameraPreview(session: session) { model.previewRotation = $0 }
                        .ignoresSafeArea().accessibilityHidden(true)
                        .opacity(model.cameraState == .running || manual || pickingPhoto ? 1 : 0)
                }
                if model.cameraState == .running || (manual && model.previewSession != nil) {
                    viewfinder
                } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 62, weight: .light))
                                .foregroundStyle(.cyan).accessibilityHidden(true)
                            if model.isReadingPhoto {
                                ProgressView("正在识别图片").accessibilityIdentifier("scanner.photo.progress")
                            } else {
                                cameraStatus.labelStyle(.titleOnly)
                            }
                        }
                        .font(.headline).multilineTextAlignment(.center)
                        .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                        .padding(24).frame(maxWidth: .infinity)
                    }
                    .modifier(ScannerCentering())
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 14) {
                    if model.lowLight && model.torchAvailable && !model.torchOn {
                        Button("光线较暗，打开照明") { model.toggleTorch() }.buttonStyle(.bordered)
                    }
                    if let issue = model.issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.footnote).accessibilityFocused($resultFocused)
                    }
                    if model.cameraState == .running && !typeSize.isAccessibilitySize {
                        Text(scanHint).font(.subheadline).multilineTextAlignment(.center)
                    }
                    if #available(iOS 26, *) {
                        GlassEffectContainer(spacing: 12) { tools }
                    } else { tools }
                }
                .padding(.horizontal, 16).padding(.vertical, 18)
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .environment(\.colorScheme, .dark)
        }
    }

    private var viewfinder: some View {
        GeometryReader { proxy in
            let side = max(0, min(340, proxy.size.width * 0.76, proxy.size.height * 0.84))
            let radius = min(side * 0.1, 30)
            let frame = RoundedRectangle(cornerRadius: radius, style: .circular)
            ZStack {
                LinearGradient(colors: [.black.opacity(0.68), .black.opacity(0.32), .black.opacity(0.78)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .overlay(frame.frame(width: side, height: side).blendMode(.destinationOut))
                    .compositingGroup()
                ZStack {
                    frame.stroke(.white.opacity(0.32), lineWidth: 1)
                    ForEach(0..<4) { corner in
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: radius * 1.6))
                            path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: side, y: 0), radius: radius)
                            path.addLine(to: CGPoint(x: radius * 1.6, y: 0))
                        }
                        .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(Double(corner) * 90))
                    }
                    if !reduceMotion && model.cameraState == .running {
                        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                            let phase = context.date.timeIntervalSinceReferenceDate * 2
                            Capsule().fill(LinearGradient(colors: [.clear, .cyan, .white, .cyan, .clear],
                                                          startPoint: .leading, endPoint: .trailing))
                                .frame(height: 2).shadow(color: .cyan, radius: 5)
                                .offset(y: CGFloat(sin(phase)) * side * 0.42)
                        }
                    }
                }
                .frame(width: side, height: side)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func pickPhoto() {
        photoItem = nil
        model.beginInput()
        pickingPhoto = true
    }

    @ViewBuilder private var photoMenuItems: some View {
        Button(action: pickPhoto) { Label("从相册选择", systemImage: "photo") }
        Button {
            model.readPhoto {
                guard let data = UIPasteboard.general.data(forPasteboardType: "public.png")
                        ?? UIPasteboard.general.data(forPasteboardType: "public.jpeg")
                        ?? UIPasteboard.general.image?.pngData() else { throw ScanImageError.invalidImage }
                return data
            }
        } label: { Label("识别剪贴板图片", systemImage: "doc.on.clipboard") }
    }

    private var photoButton: some View {
        Menu {
            photoMenuItems
        } label: {
            Label("相册", systemImage: "photo.on.rectangle")
        } primaryAction: {
            pickPhoto()
        }
        .accessibilityHint("长按可识别剪贴板图片")
        .accessibilityLabel("从相册选择").disabled(model.isReadingPhoto).accessibilityIdentifier("scanner.photos")
    }

    private var photoToolButton: some View {
        Button(action: pickPhoto) {
            Label("相册", systemImage: "photo.on.rectangle")
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            if !model.isReadingPhoto {
                photoMenuItems
            }
        }
        .accessibilityHint("长按可识别剪贴板图片")
        .accessibilityLabel("从相册选择").disabled(model.isReadingPhoto).accessibilityIdentifier("scanner.photos")
    }

    private var tools: some View {
        HStack(alignment: .top, spacing: 20) {
            Button {
                if purpose == .room || purpose == .friend { dismiss() }
                else { model.beginInput(); manual = true }
            } label: { Label("输入", systemImage: "keyboard") }
            .accessibilityLabel("手动输入").accessibilityIdentifier("scanner.manual")
            .disabled(model.isReadingPhoto)
            if model.torchAvailable {
                Button { model.toggleTorch() } label: {
                    Label(model.torchOn ? "关灯" : "照明", systemImage: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                }
                .foregroundStyle(model.torchOn ? Color.yellow : .white)
                .accessibilityLabel(model.torchOn ? "关闭手电筒" : "打开手电筒")
                .accessibilityIdentifier("scanner.torch")
            }
            photoToolButton
        }
        .labelStyle(ScannerToolLabel()).buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    var body: some View {
        scanner
        .navigationTitle(scannerTitle).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $manual, onDismiss: {
            // Let the keyboard and sheet finish dismissing before routing or restarting capture.
            if let pendingEntry {
                self.pendingEntry = nil
                model.readEntry(pendingEntry)
            } else {
                model.cancelInput()
            }
        }) {
            ScannerEntryView(prompt: purpose == .workshop ? "工坊编号或链接" : "房间号或链接") {
                pendingEntry = $0
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickingPhoto) { presented in
            if !presented && photoItem == nil { model.cancelInput() }
        }
        .onChange(of: photoItem) { selected in
            guard let selected else { return }
            model.readPhoto {
                guard let data = try await selected.loadTransferable(type: Data.self) else { throw ScanImageError.invalidImage }
                return data
            }
        }
        .sheet(item: $website) { SafariView(url: $0.url) }
        .onAppear {
            if let initialImage, !consumedImage {
                consumedImage = true
                model.beginInput()
                model.appear()
                model.readPhoto {
                    guard let data = initialImage.pngData() else { throw ScanImageError.invalidImage }
                    return data
                }
            } else { model.sceneIsActive(scenePhase == .active); model.appear() }
        }
        .task { if purpose == .general { await catalog.load() } }
        .onDisappear { model.disappear() }
        .onChange(of: scenePhase) { if initialImage == nil { model.sceneIsActive($0 == .active) } }
        .onChange(of: model.candidates) { candidates in
            guard !candidates.isEmpty else { return }
            resultFocused = true
            guard candidates.count == 1, initialImage == nil else { return }
            switch candidates[0].result {
            case .room(let room): onRoom?(room)
            case .route(let route): onRoute?(route)
            case .website(let url):
                if let onRoute, let matched = NativeLink.publicApplicationMatch(for: url, in: catalog.applications) {
                    onRoute(.applicationLaunch(matched.intent))
                } else {
                    return
                }
            case .destination(let destination): navigate(destination)
            default: return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        .onChange(of: model.issue) { if $0 != nil { resultFocused = true } }
    }
    private var scannerTitle: String {
        switch purpose {
        case .general: return "扫一扫"
        case .room: return "扫码加入房间"
        case .workshop: return "扫描工坊二维码"
        case .friend: return "扫码添加好友"
        }
    }

    private var scanHint: String {
        switch purpose {
        case .friend: return "对准个人二维码，查看对方的公开资料。"
        case .room: return "对准房间二维码，识别后自动进入。"
        case .workshop: return "对准工坊二维码，或从相册选择图片。"
        case .general: return "对准二维码，云乐坊链接将自动打开。"
        }
    }

    @ViewBuilder private var cameraStatus: some View {
        switch model.cameraState {
        case .permissionRequired:
            Label("使用相机扫描二维码", systemImage: "qrcode.viewfinder")
            Button("启用相机") { Task { await model.enableCamera() } }.accessibilityIdentifier("scanner.camera.enable")
        case .checking: ProgressView("正在准备相机")
        case .denied:
            Label("尚未允许相机访问", systemImage: "camera")
            Text("可在设置中允许相机访问，也可以从相册选择二维码。").foregroundStyle(.secondary)
            Button("前往设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
        case .restricted:
            Label("相机访问受到系统限制", systemImage: "camera")
            Text("你仍可以从相册识别二维码。").foregroundStyle(.secondary)
        case .unavailable:
            Label("当前设备没有可用的相机", systemImage: "camera")
                .accessibilityIdentifier("scanner.camera.unavailable")
            Text("可从相册选择图片或手动输入。").font(.body).foregroundStyle(.secondary)
        case .interrupted:
            Label("相机暂时被其他功能占用", systemImage: "pause.circle")
            Button("重新扫描") { model.continueScanning() }
        case .failed:
            Label("暂时无法启动相机", systemImage: "camera")
            Button("重试") { model.continueScanning() }
        case .paused:
            if model.candidates.isEmpty && !model.isReadingPhoto {
                Label("相机已暂停", systemImage: "pause.circle")
                Button("继续扫描") { model.continueScanning() }
            } else { Label("已暂停扫描", systemImage: "qrcode") }
        case .running: EmptyView()
        }
    }
    @ViewBuilder private func result(_ candidate: ScanCandidate) -> some View {
        switch candidate.result {
        case .destination(let destination):
            NavigationLink(value: destination) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(destinationLabel(destination), systemImage: "arrow.up.right")
                    Text(candidate.payload).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }.accessibilityIdentifier("scanner.result.destination")
        case .room(let room):
            Button { onRoom?(room) } label: {
                Label(candidate.title, systemImage: "gamecontroller")
            }.accessibilityIdentifier("scanner.result.room")
        case .route(let route):
            if case .applicationLaunch(let intent) = route {
                let matchedApp = NativeLink.publicApplicationForLaunch(key: intent.applicationKey, in: catalog.applications)
                VStack(alignment: .leading, spacing: 8) {
                    Label(matchedApp?.name ?? "云应用", systemImage: "square.grid.2x2").font(.headline)
                    Text(intent.relativePath).font(.footnote).foregroundStyle(.secondary)
                    if intent.fragment != nil {
                        Label("含页面配对参数（已隐藏）", systemImage: "lock.shield")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let onRoute {
                        Button("在云乐坊中打开「\(matchedApp?.name ?? "云应用")」") {
                            onRoute(.applicationLaunch(intent))
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("scanner.result.applicationLaunch")
                    }
                }
            } else {
                Button { onRoute?(route) } label: {
                    Label(candidate.title, systemImage: "arrow.up.right")
                }
            }
        case .website(let url):
            VStack(alignment: .leading, spacing: 8) {
                Label(candidate.title, systemImage: "globe").font(.headline)
                Text(NativeLink.redactedDisplayURL(url)).font(.footnote).textSelection(.enabled)
                if url.fragment != nil {
                    Label("含页面配对参数（已隐藏）", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let onRoute, let matched = NativeLink.publicApplicationMatch(for: url, in: catalog.applications) {
                    Button("在云乐坊中打开「\(matched.application.name)」") {
                        onRoute(.applicationLaunch(matched.intent))
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("scanner.result.applicationLaunch")
                }
                if let application = NativeLink.publicApplication(websiteURL: url, in: catalog.applications) {
                    NavigationLink(value: NativeDestination.application(application.publicKey)) {
                        Label("在云乐坊中查看 \(application.name)", systemImage: "square.grid.2x2")
                    }.accessibilityIdentifier("scanner.result.application")
                }
                Button("使用浏览器打开") { website = ScanWebsite(url: url) }.accessibilityIdentifier("scanner.result.website")
            }
        case .text(let text):
            VStack(alignment: .leading, spacing: 8) {
                Label("文本", systemImage: "text.alignleft").font(.headline)
                Text(text).textSelection(.enabled)
                Button("复制文本") { UIPasteboard.general.string = text }.buttonStyle(.borderless)
                ShareLink(item: text) { Label("分享文本", systemImage: "square.and.arrow.up") }
            }
        case .unsupportedWorkshop:
            Label("未识别到工坊链接，请扫描云乐坊个人工坊二维码。", systemImage: "exclamationmark.triangle")
        case .unsupportedLink:
            Label(purpose == .friend ? "请扫描云乐坊个人二维码。" : purpose == .room ? "这不是云乐坊房间邀请，请重新扫描。" : "无法打开此二维码中的链接。可以重新扫描其他二维码。", systemImage: "exclamationmark.triangle")
        }
    }
    private func destinationLabel(_ destination: NativeDestination) -> String {
        switch destination { case .user: return "查看个人主页"; case .workshop: return "打开个人工坊"; case .application: return "查看云应用"; case .developer: return "查看作者主页" }
    }
}
private struct ScannerEntryView: View {
    let prompt: String
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entry = ""
    @FocusState private var focused: Bool

    private var value: String { entry.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                TextField(prompt, text: $entry)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .accessibilityIdentifier("scanner.entry")
            }
            .navigationTitle("手动输入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("scanner.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("识别", action: submit).disabled(value.isEmpty)
                        .accessibilityIdentifier("scanner.submit")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.height(200), .large])
        .presentationDragIndicator(.visible)
    }

    private func submit() {
        guard !value.isEmpty else { return }
        onSubmit(value)
        dismiss()
    }
}

private struct ScannerToolLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 5) {
            let icon = configuration.icon
                .font(.title2.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 56, height: 56)
            if #available(iOS 26, *) {
                icon.glassEffect(.regular.interactive(), in: Circle())
            } else {
                icon.background(.thinMaterial, in: Circle())
            }
            configuration.title.font(.caption).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(minWidth: 64).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ScannerCentering: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.defaultScrollAnchor(.center, for: .alignment) }
        else { content.padding(.top, 24) }
    }
}

private struct ScanWebsite: Identifiable { let id = UUID(); let url: URL }
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct NativeDestinationView: View {
    let destination: NativeDestination
    var body: some View {
        switch destination {
        case .user(let id): SocialProfileView(identifier: id)
        case .workshop(let id): PublicWorkshopView(id: id)
        case .application(let key): LinkedApplicationView(key: key)
        case .developer(let login): DeveloperApplicationsView(login: login)
        }
    }
}
private struct LinkedApplicationView: View {
    let key: String
    @EnvironmentObject private var catalog: CatalogStore
    var body: some View {
        Group {
            if let app = NativeLink.publicApplication(key: key, in: catalog.applications) { ApplicationDetailView(application: app) }
            else if catalog.isLoading { LoadingPlaceholder(label: "正在载入应用") }
            else if let error = catalog.error {
                ContentStateView(title: "暂时无法载入应用", systemImage: "wifi.exclamationmark", message: error,
                                 actionTitle: "重试", action: { Task { await catalog.load() } })
            } else {
                ContentStateView(title: "未找到这个公开应用", systemImage: "square.grid.2x2", message: "应用可能已停止公开，请确认链接后再试。")
            }
        }
        .navigationTitle(NativeLink.publicApplication(key: key, in: catalog.applications)?.name ?? "云应用").navigationBarTitleDisplayMode(.inline)
        .task { await catalog.load() }
    }
}

private struct ImageRecognition: ViewModifier {
    let image: UIImage?
    @Environment(\.openHomeRoute) private var openRoute
    @State private var presented = false
    @State private var pending: HomeRoute?

    func body(content: Content) -> some View {
        content.contextMenu {
            Button { presented = true } label: {
                Label("识别图中二维码", systemImage: "viewfinder")
            }.disabled(image == nil)
        }
        .fullScreenCover(isPresented: $presented, onDismiss: {
            if let pending { self.pending = nil; openRoute(pending) }
        }) {
            QRScannerView(purpose: .general, onRoom: { pending = .link($0.url); presented = false },
                          onRoute: { pending = $0; presented = false }, initialImage: image)
        }
    }
}

extension View {
    func recognizeQR(_ image: UIImage?) -> some View { modifier(ImageRecognition(image: image)) }
}
