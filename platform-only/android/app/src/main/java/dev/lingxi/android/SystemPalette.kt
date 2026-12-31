package dev.lingxi.android

import android.app.UiModeManager
import android.app.WallpaperManager
import android.content.Context
import android.content.res.Resources
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityManager

/**
 * 从输入法当前显示上下文的资源解析系统色调。
 * 只读系统色资源，不读壁纸，也不引入需要 Activity 的主题包装。
 */
internal object SystemPalette {
    private val NEUTRAL_IDS = intArrayOf(
        android.R.color.system_neutral1_10,
        android.R.color.system_neutral1_50,
        android.R.color.system_neutral1_100,
        android.R.color.system_neutral1_200,
        android.R.color.system_neutral1_300,
        android.R.color.system_neutral1_400,
        android.R.color.system_neutral1_500,
        android.R.color.system_neutral1_600,
        android.R.color.system_neutral1_700,
        android.R.color.system_neutral1_800,
        android.R.color.system_neutral1_900,
    )

    private val ACCENT_IDS = intArrayOf(
        android.R.color.system_accent1_600,
        android.R.color.system_accent1_200,
        android.R.color.system_accent2_600,
        android.R.color.system_accent3_600,
    )

    /** API 31 起才有系统色资源；更早的版本返回 null，沿用原来的明暗色。 */
    fun tones(context: Context): SystemTones? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        // 用输入法当前显示上下文的资源，外接屏和多屏时取到的才是当前显示器的配色。
        val source = runCatching { context.createDisplayContext(context.display) }.getOrDefault(context)
        val resources = source.resources
        val theme = source.theme
        val neutrals = NEUTRAL_IDS.map { resolve(resources, theme, it) }.filterNotNull()
        if (neutrals.isEmpty()) return null
        val accents = ACCENT_IDS.map { resolve(resources, theme, it) }.filterNotNull()
        return SystemTones(neutrals, accents)
    }

    private fun resolve(resources: Resources, theme: Resources.Theme, id: Int): Int? =
        runCatching { resources.getColor(id, theme) }.getOrNull()

    /**
     * 高对比：API 34 起看系统对比度，API 36 起另看无障碍的高对比文字。
     * 低版本不调用隐藏接口。
     */
    fun highContrast(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            val accessibility = context.getSystemService(AccessibilityManager::class.java)
            if (accessibility != null && accessibility.isHighContrastTextEnabled) return true
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val uiMode = context.getSystemService(UiModeManager::class.java)
            if (uiMode != null && uiMode.contrast >= 0.5f) return true
        }
        return false
    }

    /** Only use change notifications. The system palette remains the sole color source. */
    fun observe(context: Context, refresh: () -> Unit): () -> Unit {
        val removals = mutableListOf<() -> Unit>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                context.getSystemService(WallpaperManager::class.java)?.let { manager ->
                    val listener = WallpaperManager.OnColorsChangedListener { _, _ -> refresh() }
                    manager.addOnColorsChangedListener(listener, Handler(Looper.getMainLooper()))
                    removals.add { manager.removeOnColorsChangedListener(listener) }
                }
            } catch (_: RuntimeException) {
                // Some devices have no wallpaper service. Keep refreshing on view/configuration changes.
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                context.getSystemService(UiModeManager::class.java)?.let { manager ->
                    val listener = UiModeManager.ContrastChangeListener { refresh() }
                    manager.addContrastChangeListener(context.mainExecutor, listener)
                    removals.add { manager.removeContrastChangeListener(listener) }
                }
            } catch (_: RuntimeException) {
                // Theme changes still refresh the keyboard when live notifications are unavailable.
            }
        }
        return { removals.forEach { remove -> runCatching { remove() } } }
    }
}
