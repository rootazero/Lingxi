package dev.lingxi.android

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.View
import android.view.inputmethod.InlineSuggestion
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.inline.InlinePresentationSpec
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi
import java.util.concurrent.Executor

/**
 * API 30 起的系统内联建议。26–29 不挂载内联条，
 * 系统与应用原有的自动填充行为照常，不另建填充服务。
 */
internal object InlineSuggestions {
    /** 按尺寸构造请求。返回 null 表示这台系统不支持。 */
    fun buildRequest(layout: InlineSuggestionLayout, uiExtras: Bundle): InlineSuggestionsRequest? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        if (UiVersions.INLINE_UI_VERSION_1 !in UiVersions.getVersions(uiExtras)) return null
        val style = UiVersions.newStylesBuilder().addStyle(InlineSuggestionUi.newStyleBuilder().build()).build()
        val spec = InlinePresentationSpec.Builder(
            Size(layout.minWidth, layout.height), Size(layout.maxWidth, layout.height)).setStyle(style).build()
        return InlineSuggestionsRequest.Builder(listOf(spec))
            .setMaxSuggestionCount(layout.maxCount)
            .build()
    }

    /**
     * 膨胀系统给的建议。回调在主线程执行，序号过期时直接丢弃，
     * 不复用上个字段的内容，也不拆读、模拟点击或自行提交。
     */
    fun inflate(
        context: Context,
        suggestions: List<InlineSuggestion>,
        layout: InlineSuggestionLayout,
        onSuggestion: (index: Int, view: View) -> Unit,
    ): Boolean {
        val handler = Handler(Looper.getMainLooper())
        val executor = Executor { command -> handler.post(command) }
        var started = false
        suggestions.forEachIndexed { index, suggestion ->
            try {
                val spec = suggestion.info.inlinePresentationSpec
                val width = minOf(layout.maxWidth, spec.maxSize.width)
                if (width < maxOf(layout.minWidth, spec.minSize.width) ||
                    layout.height !in spec.minSize.height..spec.maxSize.height) return@forEachIndexed
                suggestion.inflate(context, Size(width, layout.height), executor) { view ->
                    if (view != null) {
                        // InlineContentView hosts a remote surface with no intrinsic layout width.
                        view.layoutParams = android.widget.LinearLayout.LayoutParams(width, layout.height)
                        onSuggestion(index, view)
                    }
                }
                started = true
            } catch (_: RuntimeException) {
                // A provider may withdraw a suggestion before inflation. Keep the remaining slots usable.
            }
        }
        return started
    }
}
