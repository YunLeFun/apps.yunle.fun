package `fun`.yunle.apps

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.widget.RemoteViews
import android.widget.Toast
import `fun`.yunle.apps.catalog.ApplicationShareExporter

class SearchWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val action = PendingIntent.getActivity(context, 0, searchIntent(context), PendingIntent.FLAG_IMMUTABLE)
        val views = RemoteViews(context.packageName, R.layout.search_widget)
        views.setOnClickPendingIntent(R.id.search_widget, action)
        manager.updateAppWidget(ids, views)
    }

    companion object {
        const val SEARCH = "yunlefun://search"
        private fun searchIntent(context: Context) =
            Intent(Intent.ACTION_VIEW, Uri.parse(SEARCH), context, MainActivity::class.java)

        fun register(context: Context) {
            val manager = context.getSystemService(ShortcutManager::class.java) ?: return
            runCatching {
                if (manager.dynamicShortcuts.none { it.id == "search" }) {
                    manager.addDynamicShortcuts(listOf(
                        ShortcutInfo.Builder(context, "search")
                            .setShortLabel("搜索云应用")
                            .setIcon(Icon.createWithResource(context, android.R.drawable.ic_menu_search))
                            .setIntent(searchIntent(context)).build(),
                    ))
                }
            }
        }

        internal fun pin(context: Context, app: CatalogApp) {
            val url = ApplicationShareExporter.publicUrlOrNull(app) ?: return
            val manager = context.getSystemService(ShortcutManager::class.java) ?: return
            val requested = runCatching {
                manager.isRequestPinShortcutSupported && manager.requestPinShortcut(
                    ShortcutInfo.Builder(context, "app." + app.key)
                        .setShortLabel(app.name)
                        .setIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
                        .setIntent(Intent(Intent.ACTION_VIEW, Uri.parse(url), context, MainActivity::class.java))
                        .build(), null,
                )
            }.getOrDefault(false)
            if (!requested) Toast.makeText(context, "当前桌面无法添加快捷方式", Toast.LENGTH_SHORT).show()
        }
    }
}
