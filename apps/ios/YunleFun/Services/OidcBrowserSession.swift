import AuthenticationServices
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class OidcBrowserSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    static func authenticate(
        url: URL,
        callbackScheme: String = "yunlefun",
        prefersEphemeralSession: Bool = false
    ) async throws -> URL {
        let runner = OidcBrowserSession()
        return try await withTaskCancellationHandler {
            try await runner.run(url: url, callbackScheme: callbackScheme, prefersEphemeralSession: prefersEphemeralSession)
        } onCancel: {
            Task { @MainActor in runner.cancel() }
        }
    }

    private func run(url: URL, callbackScheme: String, prefersEphemeralSession: Bool) async throws -> URL {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.session = nil
                    guard !resumed else { return }
                    resumed = true
                    if let error {
                        if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            continuation.resume(throwing: AccountError.cancelled)
                        } else {
                            continuation.resume(throwing: AccountError.unavailable)
                        }
                        return
                    }
                    guard let callbackURL else {
                        continuation.resume(throwing: AccountError.invalidResponse)
                        return
                    }
                    continuation.resume(returning: callbackURL)
                }
            }
            authSession.presentationContextProvider = self
            authSession.prefersEphemeralWebBrowserSession = prefersEphemeralSession
            self.session = authSession
            guard authSession.start() else {
                self.session = nil
                guard !resumed else { return }
                resumed = true
                continuation.resume(throwing: AccountError.unavailable)
                return
            }
        }
    }

    private func cancel() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return activeScene?.windows.first(where: \.isKeyWindow)
            ?? activeScene?.windows.first
            ?? UIWindow()
        #elseif canImport(AppKit)
        return NSApplication.shared.keyWindow
            ?? NSApplication.shared.mainWindow
            ?? NSApplication.shared.windows.first
            ?? ASPresentationAnchor()
        #endif
    }
}
