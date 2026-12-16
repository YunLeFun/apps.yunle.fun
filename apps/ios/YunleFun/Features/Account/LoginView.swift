import SwiftUI

struct LoginView: View {
    var authorizationApplication: String? = nil
    var onSignedIn: (() -> Void)? = nil
    // Identity-bound presenters can disappear as soon as AccountStore publishes.
    var onIdentityPublished: (() -> Void)? = nil
    var continuationMessage: String? = nil
    var continuation: AccountSignInContinuation? = nil
    var onCommitted: ((AccountSignInSuccess) -> Void)? = nil
    var onCancelled: (() -> Void)? = nil
    var prefillsLastIdentifier = true
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var isBusy = false
    @State private var authenticationCommitted = false
    @State private var continuationCancelled = false
    @State private var signInAttemptID: UUID?
    @State private var operation: Task<Void, Never>?
    @AccessibilityFocusState private var errorFocused: Bool

    private let authService = YunleAuthService()

    @State private var website: SupportWebsite?

    private static let agreement: AttributedString = {
        var terms = AttributedString("服务条款")
        terms.link = SupportContactLinks.terms
        var privacy = AttributedString("隐私政策")
        privacy.link = SupportContactLinks.privacy
        return AttributedString("继续即表示你已阅读并同意") + terms + "和" + privacy + "。"
    }()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("登录云乐坊").font(.title2.bold())
                        Text("将跳转至云乐坊统一认证中心，支持通行密钥、手机号、邮箱、密码或微信登录。")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    if let application = authorizationApplication {
                        Text("登录后返回\(application)，仍需在原生面板确认。登录本身不会自动授权。")
                            .font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("login.authorization-context")
                    } else if let continuationMessage {
                        Text(continuationMessage).font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("login.continuation-context")
                    }
                }
                .disabled(isBusy)

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            .accessibilityIdentifier("login.error")
                            .accessibilityFocused($errorFocused)
                    }
                }

                Section {
                    Button { startOidcSignIn() } label: {
                        HStack(spacing: 8) {
                            Text("前往云乐坊认证中心登录")
                            if isBusy { ProgressView().accessibilityLabel("正在处理") }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .modifier(LoginSubmitButtonAppearance())
                    .controlSize(.large)
                    .disabled(isBusy)
                    .accessibilityIdentifier("login.submit")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    Text(Self.agreement)
                        .environment(\.openURL, OpenURLAction { url in
                            website = SupportWebsite(url: url)
                            return .handled
                        })
                }
            }
            .sheet(item: $website) { SafariView(url: $0.url) }
            .navigationTitle(authorizationApplication == nil && continuationMessage == nil ? "账号" : "登录并继续")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { continuationCancelled = true; onCancelled?(); cancel(); dismiss() }
                }
            }
            .interactiveDismissDisabled(isBusy)
            .onDisappear { cancel() }
        }
    }

    private func cancel() {
        guard !authenticationCommitted else { operation = nil; return }
        let attempt = signInAttemptID
        signInAttemptID = nil
        operation?.cancel()
        operation = nil
        isBusy = false
        if let attempt { Task { await accounts.cancelSignIn(attemptID: attempt) } }
    }

    private func startOidcSignIn() {
        guard !isBusy else { return }
        error = nil
        isBusy = true
        let isSwitchingAccount = accounts.user != nil
        let authService = self.authService
        operation = Task { @MainActor in
            defer { isBusy = false }
            do {
                let attempt = UUID()
                signInAttemptID = attempt
                let committed: (AccountSignInSuccess) -> Void = { success in
                    authenticationCommitted = true
                    onCommitted?(success)
                }
                try await accounts.signInWithOidc(
                    continuation: continuation,
                    attemptID: attempt,
                    onCommitted: committed,
                    onAuthenticated: {
                        authenticationCommitted = true
                        if !continuationCancelled { onIdentityPublished?() }
                    }
                ) {
                    let pkce = YunleAuthService.makePKCEChallenge()
                    let authorizeURL = try authService.authorizationURL(
                        state: pkce.state,
                        codeChallenge: pkce.codeChallenge,
                        prompt: isSwitchingAccount ? "login" : nil
                    )
                    let callbackURL = try await OidcBrowserSession.authenticate(
                        url: authorizeURL,
                        prefersEphemeralSession: isSwitchingAccount
                    )
                    return try authService.signInRequest(
                        from: callbackURL,
                        expectedState: pkce.state,
                        codeVerifier: pkce.codeVerifier
                    )
                }
                try Task.checkCancellation()
                authenticationCommitted = true
                guard !continuationCancelled else { return }
                onSignedIn?()
                dismiss()
            } catch is CancellationError {
            } catch AccountError.cancelled {
            } catch {
                guard !Task.isCancelled else { return }
                self.error = AccountError.message(for: error)
                errorFocused = true
            }
        }
    }
}

private struct LoginSubmitButtonAppearance: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}
