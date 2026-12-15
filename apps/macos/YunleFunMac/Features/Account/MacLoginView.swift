import SwiftUI

struct MacLoginView: View {
    @ObservedObject var accounts: AccountStore
    var authorizationApplication: String? = nil
    var onAuthenticated: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var registerCancellation: ((@escaping () -> Void) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var isBusy = false
    @State private var authenticationCommitted = false
    @State private var signInAttemptID: UUID?
    @State private var operationID: UUID?
    @State private var operation: Task<Void, Never>?

    private let authService = YunleAuthService()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("登录云乐坊").font(.title2.bold())
                Text("将通过云乐坊统一认证中心完成登录，支持通行密钥、手机号、邮箱、密码或微信。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let authorizationApplication {
                    Text("登录后返回\(authorizationApplication)，仍需确认是否提供账号标识、昵称和头像。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("login.authorization-context")
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("login.error")
            }

            Text("继续即表示你已阅读并同意[服务条款](https://www.yunle.fun/docs/terms-of-service)和[隐私政策](https://www.yunle.fun/docs/privacy-policy)。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                    Text("正在认证…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { cancel(); dismissLogin() }
                    .keyboardShortcut(.cancelAction)
                Button("前往云乐坊认证中心登录") { startOidcSignIn() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy)
                    .accessibilityIdentifier("login.submit")
            }
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { registerCancellation?(cancel) }
        .onDisappear { cancel() }
    }

    private func dismissLogin() {
        if let onDismiss { onDismiss() }
        else { dismiss() }
    }

    private func cancel() {
        guard !authenticationCommitted else { operation = nil; return }
        let attempt = signInAttemptID
        signInAttemptID = nil
        operationID = nil
        operation?.cancel()
        operation = nil
        isBusy = false
        if let attempt { Task { await accounts.cancelSignIn(attemptID: attempt) } }
    }

    private func startOidcSignIn() {
        guard !isBusy else { return }
        error = nil
        isBusy = true
        let currentID = UUID()
        operationID = currentID
        let isSwitchingAccount = accounts.user != nil
        let authService = self.authService
        operation = Task { @MainActor in
            defer {
                if operationID == currentID {
                    operation = nil
                    isBusy = false
                }
            }
            do {
                let attempt = UUID()
                signInAttemptID = attempt
                try await accounts.signInWithOidc(
                    attemptID: attempt,
                    onAuthenticated: { authenticationCommitted = true }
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
                guard operationID == currentID else { return }
                authenticationCommitted = true
                if let onAuthenticated { onAuthenticated() }
                else { dismissLogin() }
            } catch is CancellationError {
            } catch AccountError.cancelled {
            } catch {
                guard !Task.isCancelled, operationID == currentID else { return }
                self.error = AccountError.message(for: error)
            }
        }
    }
}
