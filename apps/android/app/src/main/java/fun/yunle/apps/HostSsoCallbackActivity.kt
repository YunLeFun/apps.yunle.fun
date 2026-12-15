package `fun`.yunle.apps

import android.app.Activity
import android.os.Bundle
import `fun`.yunle.apps.account.YunleOidcAuthBroker

/** Receives state-bound SSO, OIDC login, or external OAuth results for the active host session. */
class HostSsoCallbackActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (AndroidPrivacyConsent.isAccepted(this)) {
            intent?.data?.let { uri ->
                if (uri.scheme.equals("yunlefun", ignoreCase = true) &&
                    uri.host.equals("auth", ignoreCase = true) &&
                    uri.path == "/callback"
                ) {
                    YunleOidcAuthBroker.deliver(uri.toString())
                } else {
                    HostSession.current()?.deliverSystemAuthorizationCallback(uri)
                }
            }
        }
        finish()
    }
}
