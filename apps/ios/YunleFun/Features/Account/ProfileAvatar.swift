import ImageIO
import PhotosUI
import SwiftUI

struct ProfileAvatar: View {
    let user: AccountUser
    let size: CGFloat

    var body: some View {
        AvatarImage(user: user)
            .id([user.id, user.picture ?? ""])
            .font(.system(size: size * 0.4, weight: .medium))
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct AvatarImage: View {
    let user: AccountUser
    @State private var image: UIImage?
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0)
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration, delegate: AuthRedirectPolicy(), delegateQueue: nil)
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(user.displayName.prefix(1))).foregroundStyle(Color.accentColor)
            }
        }
        .task {
            guard image == nil, let url = user.avatarURL.flatMap({ PublicAccountProfile.displayURL($0.absoluteString) }),
                  let (data, response) = try? await Self.session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 4 * 1024 * 1024 else { return }
            image = await AvatarSource.decode(data, maxSize: 256)
        }
    }
}

struct AvatarPicker: View {
    let user: AccountUser
    @Binding var jpeg: Data?
    @Binding var loading: Bool
    @State private var selection: PhotosPickerItem?
    @State private var source: AvatarSource?
    @State private var failed = false

    var body: some View {
        Section {
            PhotosPicker(selection: $selection, matching: .images) {
                HStack(spacing: 16) {
                    if let jpeg, let image = UIImage(data: jpeg) {
                        Image(uiImage: image).resizable().frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    } else {
                        ProfileAvatar(user: user, size: 72)
                    }
                    Label("更换头像", systemImage: "photo")
                    if loading { Spacer(); ProgressView() }
                }
                .padding(.vertical, 4)
            }
            .disabled(loading)
            .accessibilityIdentifier("profile.avatar")
            if jpeg != nil { Button("撤销头像更改") { jpeg = nil } }
            if failed { Text("无法读取照片，请重新选择。").foregroundStyle(.red) }
        } footer: {
            Text("头像、昵称、用户名和简介会公开显示。")
        }
        .task(id: selection) {
            guard let item = selection else { return }
            loading = true
            failed = false
            defer { selection = nil; loading = false }
            guard let bytes = try? await item.loadTransferable(type: Data.self),
                  let image = await AvatarSource.decode(bytes) else { failed = true; return }
            source = AvatarSource(image: image)
        }
        .sheet(item: $source) { source in
            AvatarCrop(image: source.image) { jpeg = $0; failed = $0 == nil }
        }
    }
}

struct AvatarSource: Identifiable {
    let id = UUID()
    let image: UIImage

    static func decode(_ bytes: Data, maxSize: Int = 1536) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    // Offsets are fractions of the square preview, independent of screen size.
    func frame(zoom: CGFloat, offset: CGSize) -> CGRect {
        let factor = zoom / min(image.size.width, image.size.height)
        let width = image.size.width * factor
        let height = image.size.height * factor
        return CGRect(x: min(0, max(1 - width, (1 - width) / 2 + offset.width)),
                      y: min(0, max(1 - height, (1 - height) / 2 + offset.height)),
                      width: width, height: height)
    }

    func jpeg(zoom: CGFloat, offset: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format)
        return renderer.jpegData(withCompressionQuality: 0.88) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            image.draw(in: frame(zoom: zoom, offset: offset).applying(CGAffineTransform(scaleX: 512, y: 512)))
        }
    }
}

private struct AvatarCrop: View {
    let image: UIImage
    let completion: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    let delta = CGSize(width: offset.width + drag.width / max(side, 1),
                                       height: offset.height + drag.height / max(side, 1))
                    let rect = AvatarSource(image: image).frame(zoom: zoom, offset: delta)
                    Image(uiImage: image).resizable()
                        .frame(width: rect.width * side, height: rect.height * side)
                        .offset(x: rect.minX * side, y: rect.minY * side)
                        .frame(width: side, height: side, alignment: .topLeading)
                        .clipped().contentShape(Rectangle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                let end = CGSize(width: offset.width + value.translation.width / max(side, 1),
                                                 height: offset.height + value.translation.height / max(side, 1))
                                let final = AvatarSource(image: image).frame(zoom: zoom, offset: end)
                                offset = CGSize(width: final.midX - 0.5, height: final.midY - 0.5)
                            })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("头像预览")
                }
                Text("拖动照片调整位置").foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: $zoom, in: 1...3).accessibilityLabel("缩放")
                    Image(systemName: "plus.magnifyingglass")
                }
                Button("重置") { zoom = 1; offset = .zero }
            }
            .padding()
            .navigationTitle("裁剪头像").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用") {
                        completion(AvatarSource(image: image).jpeg(zoom: zoom, offset: offset))
                        dismiss()
                    }
                }
            }
        }
    }
}
