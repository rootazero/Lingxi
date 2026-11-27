package dev.lingxi.android

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView

internal class KeyboardView(
    context: Context,
    private val onKey: (Key) -> Unit,
    private val onSelect: (CandidateToken) -> Unit,
    private val onPage: (Int, Long, Long, Long) -> Unit,
    private val onOpenSettings: () -> Unit,
) : LinearLayout(context) {
    private val compact = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val keyTextColor = if (dark) 0xfff3f4f7.toInt() else 0xff171b24.toInt()
    private val keyBackground = if (dark) 0xff414650.toInt() else Color.WHITE
    private val accent = if (dark) 0xffa8cbff.toInt() else 0xff174781.toInt()
    private val composing = label("", if (compact) 12f else 14f).apply {
        setPadding(dp(8), 0, dp(8), 0)
        gravity = Gravity.CENTER_VERTICAL
    }
    private val candidates = horizontal()
    private val choices = horizontal()
    private val keys = LinearLayout(context).apply { orientation = VERTICAL }
    private var activeRows: List<List<Key>>? = null
    private var renderedEditor = -1L
    private var renderedFrame: InputFrame? = null

    init {
        orientation = VERTICAL
        setPadding(dp(3), dp(2), dp(3), dp(4))
        setBackgroundColor(if (dark) 0xff292d36.toInt() else 0xffe3e9f4.toInt())
        addView(composing, LayoutParams(LayoutParams.MATCH_PARENT, dp(if (compact) 20 else 24)))
        addView(scroller(choices))
        addView(scroller(candidates))
        addView(keys, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    fun render(
        editor: Long,
        frame: InputFrame?,
        rows: List<List<Key>>,
        message: String?,
    ) {
        val echo = frame?.displayPinyin?.ifEmpty { frame.preedit }.orEmpty()
        composing.text = message ?: echo
        composing.visibility = if (composing.text.isEmpty()) GONE else VISIBLE
        composing.setOnClickListener(if (message == null) null else OnClickListener { onOpenSettings() })
        composing.isClickable = message != null
        if (renderedEditor != editor || renderedFrame !== frame) {
            renderCandidates(editor, frame)
        }
        if (activeRows != rows) {
            activeRows = rows
            keys.removeAllViews()
            rows.forEach { row ->
                val container = horizontal()
                row.forEach { key ->
                    container.addView(button(key.label, key.label, key.action != KeyAction.Text) { onKey(key) },
                        LayoutParams(0, LayoutParams.MATCH_PARENT, if (key.action == KeyAction.Space) 1.5f else 1f).apply {
                            setMargins(dp(2), dp(2), dp(2), dp(2))
                        })
                }
                keys.addView(container, LayoutParams(LayoutParams.MATCH_PARENT, dp(if (compact) 38 else 49)))
            }
        }
    }

    private fun renderCandidates(editor: Long, frame: InputFrame?) {
        val resetScroll = renderedEditor != editor || renderedFrame?.windowStart != frame?.windowStart ||
            renderedFrame?.rawInput != frame?.rawInput
        renderedEditor = editor
        renderedFrame = frame
        candidates.removeAllViews()
        choices.removeAllViews()
        if (frame != null) {
            fun page(delta: Int) = onPage(delta, editor, frame.sessionId, frame.generation)
            if (frame.windowStart > 0) candidates.addView(candidateButton("‹", "上一页") { page(-1) })
            for ((index, candidate) in frame.candidates.withIndex()) {
                val token = CandidateToken(editor, frame.sessionId, frame.generation, frame.windowStart + index, false)
                candidates.addView(candidateButton(candidate, "候选 $candidate") { onSelect(token) })
            }
            if (frame.hasMore) candidates.addView(candidateButton("›", "下一页") { page(1) })
            for ((index, pinyin) in frame.pinyinChoices.withIndex()) {
                val token = CandidateToken(editor, frame.sessionId, frame.generation, index, true)
                choices.addView(candidateButton(pinyin, "拼音 $pinyin") { onSelect(token) })
            }
        }
        for (row in listOf(candidates, choices)) {
            val scroll = row.parent as HorizontalScrollView
            scroll.visibility = if (row.childCount == 0) GONE else VISIBLE
            if (resetScroll) scroll.scrollTo(0, 0)
        }
    }

    private fun horizontal() = LinearLayout(context).apply { orientation = HORIZONTAL }

    private fun scroller(content: LinearLayout) = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        addView(content)
    }

    private fun candidateButton(text: String, description: String, click: () -> Unit) =
        button(text, description, true, click).apply {
            layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, dp(if (compact) 32 else 40))
            setPadding(dp(9), 0, dp(9), 0)
            minimumWidth = dp(40)
        }

    private fun button(text: String, description: String, special: Boolean, click: () -> Unit) =
        label(text, if (compact || special) 13f else 17f).apply {
            contentDescription = description
            setTextColor(if (special) accent else keyTextColor)
            background = GradientDrawable().apply {
                setColor(keyBackground)
                cornerRadius = dp(6).toFloat()
            }
            setOnClickListener { click() }
            isFocusable = true
            accessibilityDelegate = object : AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = android.widget.Button::class.java.name
                }
            }
        }

    private fun label(value: String, size: Float) = TextView(context).apply {
        text = value
        textSize = size
        gravity = Gravity.CENTER
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(keyTextColor)
        maxLines = 1
        includeFontPadding = false
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density + 0.5f).toInt()
}
