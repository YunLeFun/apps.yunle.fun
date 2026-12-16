package `fun`.yunle.apps.ui.account

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build

internal class LauncherIcon(context: Context) {
    private val manager = context.packageManager
    private val standard = ComponentName(context, "fun.yunle.apps.StandardLauncher")
    private val night = ComponentName(context, "fun.yunle.apps.NightLauncher")
    val usesNight: Boolean
        get() = manager.getComponentEnabledSetting(night) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED

    fun change(useNight: Boolean) {
        val enable = if (useNight) night else standard
        val disable = if (useNight) standard else night
        val flags = PackageManager.DONT_KILL_APP
        if (Build.VERSION.SDK_INT >= 33) {
            manager.setComponentEnabledSettings(listOf(
                PackageManager.ComponentEnabledSetting(enable, PackageManager.COMPONENT_ENABLED_STATE_ENABLED, flags),
                PackageManager.ComponentEnabledSetting(disable, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, flags),
            ))
        } else {
            manager.setComponentEnabledSetting(enable, PackageManager.COMPONENT_ENABLED_STATE_ENABLED, flags)
            manager.setComponentEnabledSetting(disable, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, flags)
        }
    }
}
