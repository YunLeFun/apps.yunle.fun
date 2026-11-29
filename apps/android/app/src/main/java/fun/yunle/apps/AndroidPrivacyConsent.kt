package `fun`.yunle.apps

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import `fun`.yunle.apps.ui.theme.YunleTheme

internal object AndroidPrivacyConsent {
    const val POLICY_URL = "https://www.yunle.fun/docs/privacy-policy"
    const val TERMS_URL = "https://www.yunle.fun/docs/terms-of-service"
    const val ACCOUNT_DELETION_URL = "https://www.yunle.fun/settings?tab=account"
    private const val POLICY_VERSION = 1
    private const val ACCEPTED_VERSION = "accepted_version"

    private fun preferences(context: Context) =
        context.getSharedPreferences("android_privacy_consent", Context.MODE_PRIVATE)

    fun isAccepted(context: Context): Boolean =
        preferences(context).getInt(ACCEPTED_VERSION, 0) == POLICY_VERSION

    @SuppressLint("UseKtx") // Persist the decision before starting services or exiting.
    fun setAccepted(context: Context, accepted: Boolean): Boolean =
        preferences(context).edit().putInt(ACCEPTED_VERSION, if (accepted) POLICY_VERSION else 0).commit()
}

internal fun ComponentActivity.showPrivacyConsent(onAccept: () -> Unit) {
    setContent {
        var saveFailed by remember { mutableStateOf(false) }
        YunleTheme {
            AlertDialog(
                onDismissRequest = { finish() },
                properties = DialogProperties(dismissOnClickOutside = false),
                title = { Text("隐私政策与服务条款") },
                text = {
                    Column(
                        modifier = Modifier.verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("云乐坊需要联网加载云应用。登录时处理账号信息，启用云同步后同步云居配置。相机仅在扫码时请求授权，反馈截图和诊断日志由你选择提交。")
                        Text("请阅读以下文件，了解信息的处理方式和你的权利。你可以在「我 → 隐私与权限」撤回同意。")
                        TextButton(onClick = { openInCustomTab(this@showPrivacyConsent, Uri.parse(AndroidPrivacyConsent.POLICY_URL)) }) {
                            Text("阅读隐私政策")
                        }
                        TextButton(onClick = { openInCustomTab(this@showPrivacyConsent, Uri.parse(AndroidPrivacyConsent.TERMS_URL)) }) {
                            Text("阅读服务条款")
                        }
                        if (saveFailed) Text("暂时无法保存同意记录，请重试。")
                    }
                },
                confirmButton = {
                    Button(onClick = {
                        if (AndroidPrivacyConsent.setAccepted(this@showPrivacyConsent, true)) onAccept()
                        else saveFailed = true
                    }) { Text("同意并继续") }
                },
                dismissButton = { TextButton(onClick = { finish() }) { Text("不同意并退出") } },
            )
        }
    }
}
