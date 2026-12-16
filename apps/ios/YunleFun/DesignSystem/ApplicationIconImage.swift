import SwiftUI

/// Every icon observes the same manifest, so an update also refreshes already visible rows and details.
struct CatalogApplicationIconImage<Fallback: View>: View {
    let application: CloudApplication
    let pixelSize: Int
    var pipeline: ApplicationImagePipeline = .shared
    @ObservedObject var catalog: CatalogIconStore = .shared
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var fallback: () -> Fallback

    var body: some View {
        ApplicationIconImage(candidates: application.iconCandidates(dark: colorScheme == .dark, downloaded: catalog.assets, websites: catalog.websiteIcons),
                             pixelSize: pixelSize, pipeline: pipeline, isUnavailable: application.isUnavailable == true, fallback: fallback)
    }
}

struct CatalogIconUpdates: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    func body(content: Content) -> some View {
        content.task(id: scenePhase) {
            guard scenePhase == .active,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  Bundle.main.bundleIdentifier?.hasSuffix(".tests-host") != true else { return }
            await CatalogIconStore.shared.refreshWhileActive()
        }
    }
}

struct ApplicationIconImage<Fallback: View>: View {
    let candidates: [ApplicationIconCandidate]
    let pixelSize: Int
    var pipeline: ApplicationImagePipeline = .shared
    var isUnavailable = false
    @ViewBuilder var fallback: () -> Fallback
    @State private var loaded: LoadedApplicationIcon?
    @State private var finishedKey: Request?
    @State private var showsLoadingSpinner = false
    private struct Request: Hashable { let candidates: [ApplicationIconCandidate]; let pixels: Int }
    private var key: Request { Request(candidates: candidates, pixels: pixelSize) }
    private static func isCompatible(_ icon: LoadedApplicationIcon, with candidates: [ApplicationIconCandidate]) -> Bool {
        candidates.contains { $0.url == icon.candidate.url && $0.role == icon.candidate.role }
    }
    private var displayedIcon: LoadedApplicationIcon? {
        if let loaded, Self.isCompatible(loaded, with: candidates) { return loaded }
        return pipeline.cachedIcon(candidates, pixelSize: pixelSize)
    }
    private var placeholderFill: Color {
        #if os(macOS)
        Color(nsColor: .quaternaryLabelColor)
        #else
        Color(uiColor: .tertiarySystemFill)
        #endif
    }
    var body: some View {
        Group {
            if let loaded = displayedIcon {
                Image(decorative: loaded.bitmap.image, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(loaded.candidate.role == .appIcon ? Color.clear : placeholderFill)
                    .modifier(ApplicationIconAvailabilityStyle(isUnavailable: isUnavailable))
            } else if !candidates.isEmpty && finishedKey != key {
                ZStack {
                    placeholderFill
                    if showsLoadingSpinner {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { fallback() }
        }
        .task(id: key) {
            let request = key
            showsLoadingSpinner = false
            let warm = pipeline.cachedIcon(request.candidates, pixelSize: request.pixels)
            if let warm, warm.candidate == request.candidates.first {
                if finishedKey != request || loaded?.candidate != warm.candidate || loaded?.bitmap.image !== warm.bitmap.image {
                    loaded = warm
                    finishedKey = request
                }
                return
            }
            if let warm { loaded = warm }
            var hadArtwork = warm != nil
            var spinnerTask: Task<Void, Never>?
            defer {
                spinnerTask?.cancel()
                showsLoadingSpinner = false
            }
            // SwiftUI restarts this task on reappearance, even for the same key.
            // Keep already displayed artwork while resolving the current request.
            let started = Date()
            do {
                if !hadArtwork, let cached = try await pipeline.cachedIconFromDisk(request.candidates, pixelSize: request.pixels) {
                    try Task.checkCancellation()
                    loaded = cached
                    hadArtwork = true
                }
                if !hadArtwork {
                    spinnerTask = Task {
                        do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                        guard !Task.isCancelled, displayedIcon == nil, finishedKey != request else { return }
                        showsLoadingSpinner = true
                    }
                }
                let value = try await pipeline.load(request.candidates, pixelSize: request.pixels)
                try Task.checkCancellation()
                spinnerTask?.cancel()
                showsLoadingSpinner = false
                // Memory- and disk-cache hits swap instantly so revisited screens
                // don't flicker; only uncached network waits fade in.
                withAnimation(!hadArtwork && Date().timeIntervalSince(started) > 0.08 ? .easeInOut(duration: 0.15) : nil) {
                    loaded = value; finishedKey = request
                }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                if let previous = loaded, !Self.isCompatible(previous, with: request.candidates) {
                    loaded = nil
                }
                finishedKey = request
            }
        }
    }
}

/// Decorates actual artwork only. A missing image keeps its plain dashed placeholder.
struct ApplicationIconAvailabilityStyle: ViewModifier {
    let isUnavailable: Bool
    func body(content: Content) -> some View {
        content
            .saturation(isUnavailable ? 0 : 1)
            .opacity(isUnavailable ? 0.55 : 1)
            .overlay {
                if isUnavailable {
                    GeometryReader { proxy in
                        let size = min(proxy.size.width, proxy.size.height)
                        Image(systemName: "nosign")
                            .resizable().scaledToFit()
                            .foregroundStyle(.secondary)
                            .padding(size * 0.025)
                            .frame(width: size * 0.3, height: size * 0.3)
                            .background(.background, in: Circle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(size * 0.05)
                    }
                }
            }
    }
}
