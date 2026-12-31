package dev.lingxi.android

import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.graphics.Rect
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.widget.PopupMenu
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView

internal class KeyboardView(
    context: Context,
    private val onKey: (Key, Long) -> Unit,
    private val onSelect: (CandidateToken) -> Unit,
    private val onPage: (Int, Long, Long, Long) -> Unit,
    private val onDrag: (Int) -> Unit,
    private val onScheme: (InputScheme) -> Unit,
    private val onOpenSettings: () -> Unit,
) : LinearLayout(context) {
    companion object {
        fun inlineHeight(resources: Resources): Int {
            val landscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
            return ((if (landscape) 32 else 40) * resources.displayMetrics.density + 0.5f).toInt()
        }
    }

    private val compact = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
    private var dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private var stopObservingPalette: (() -> Unit)? = null
    private var palette = KeyboardPaletteResolver.legacy(dark)
    private val preview = KeyPreviewDrawable()
    private val previewPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var previewAllowed = false
    private var previewKeyBounds: Rect? = null
    private val buttons = mutableMapOf<TextView, Key>()
    private var pad: Trackpad? = null
    private val chips = mutableSetOf<TextView>()
    private val inlineContainer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) horizontal() else null
    private val inlineRow = inlineContainer?.let(::scroller)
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
        pad(0, 0, 0)
        setBackgroundColor(palette.background)
        addView(composing, LayoutParams(LayoutParams.MATCH_PARENT, dp(if (compact) 20 else 24)))
        addView(scroller(choices))
        inlineRow?.let {
            addView(it, LayoutParams(LayoutParams.MATCH_PARENT, inlineHeight(resources)))
            it.visibility = GONE
        }
        addView(scroller(candidates))
        addView(keys, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        refreshPalette()
    }

    /**
     * 重读系统配色。视图创建、重新显示、主题或壁纸配色变化、显示配置变化时都要调用，
     * 不能因为行数据没有变化就跳过换色。
     */
    fun refreshPalette() {
        dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        palette = KeyboardPaletteResolver.resolve(dark, SystemPalette.highContrast(context), SystemPalette.tones(context))
        applyPalette()
    }

    private fun applyPalette() {
        setBackgroundColor(palette.background)
        composing.setTextColor(palette.keyText)
        buttons.forEach { (view, key) -> styleKey(view, key.action != KeyAction.Text) }
        chips.forEach(::styleChip)
        fade(pad != null)
    }

    private fun styleKey(view: TextView, special: Boolean) {
        view.setTextColor(if (special) palette.functionText else palette.keyText)
        view.background = GradientDrawable().apply {
            setColor(palette.keyBackground)
            cornerRadius = dp(6).toFloat()
            if (palette.highContrast) setStroke(dp(1), palette.popupBorder)
        }
    }

    private fun styleChip(view: TextView) {
        view.setTextColor(palette.candidateText)
        fun background(highlight: Boolean) = GradientDrawable().apply {
            setColor(palette.candidateBackground)
            cornerRadius = dp(6).toFloat()
            if (highlight || palette.highContrast) {
                setStroke(dp(if (highlight) 2 else 1), palette.candidateText)
            }
        }
        view.background = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), background(true))
            addState(intArrayOf(android.R.attr.state_selected), background(true))
            addState(intArrayOf(android.R.attr.state_focused), background(true))
            addState(intArrayOf(), background(false))
        }
    }

    private fun pad(left: Int, right: Int, bottom: Int) =
        setPadding(dp(3) + left, dp(2), dp(3) + right, dp(4) + bottom)

    /**
     * From Android 15 the keyboard window reaches under the system bars, whose own hide and switch buttons
     * would cover the bottom row and take its taps. Older versions already keep the window clear of them.
     */
    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            val bottom = paddingBottom
            pad(bars.left, bars.right, bars.bottom)
            // Insets may arrive while the window is being laid out, which drops the layout request made by the
            // padding: the window would keep its old height and push the bottom row off the screen.
            if (paddingBottom != bottom) post(::requestLayout)
        }
        return super.onApplyWindowInsets(insets)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val oldTop = keys.top
        val oldLeft = keys.left
        val oldWidth = keys.width
        super.onLayout(changed, left, top, right, bottom)
        // The inline strip and insets can move the keys without rebuilding their rows.
        if (previewKeyBounds != null && (changed || keys.top != oldTop || keys.left != oldLeft || keys.width != oldWidth)) {
            hidePreview()
        }
    }

    fun render(
        editor: Long,
        frame: InputFrame?,
        rows: List<List<Key>>,
        message: String?,
        messageOpensSettings: Boolean = message != null,
        canPreview: Boolean = false,
    ) {
        previewAllowed = canPreview
        if (!canPreview || renderedEditor != editor) hidePreview()
        val echo = frame?.composingEcho().orEmpty()
        composing.text = message ?: echo
        composing.visibility = if (composing.text.isEmpty()) GONE else VISIBLE
        composing.setOnClickListener(if (messageOpensSettings) OnClickListener { onOpenSettings() } else null)
        composing.isClickable = messageOpensSettings
        if (renderedEditor != editor || renderedFrame !== frame) {
            renderCandidates(editor, frame)
        }
        if (activeRows != rows) {
            activeRows = rows
            if (!temporary) drawRows(rows)
        }
    }

    private var origin: Key? = null
    private var temporary = false
    private val originBounds = Rect()
    private var anchor = 0f
    private var repeats = 0
    private var menu: PopupMenu? = null

    private fun drawRows(rows: List<List<Key>>) {
        // 重排和切层都要撤下气泡。
        hidePreview()
        // Keep hit rectangles alive for a second tap arriving before the next layout pass.
        if (rows.size == keys.childCount && rows.indices.all { index ->
                (keys.getChildAt(index) as LinearLayout).childCount == rows[index].size
            }) {
            val next = rows.flatten().iterator()
            for (entry in buttons.entries) {
                val key = next.next()
                if (entry.value == key) continue
                entry.setValue(key)
                entry.key.apply {
                    text = key.label
                    contentDescription = key.description
                    visibility = if (key.hidden) INVISIBLE else VISIBLE
                    setOnClickListener { onKey(key, android.os.SystemClock.uptimeMillis()) }
                }
            }
            fade(pad != null)
            return
        }
        buttons.clear()
        keys.removeAllViews()
        rows.forEach { row ->
            val container = horizontal()
            row.forEach { key ->
                val view = button(key.label, key.description, key.action != KeyAction.Text) { onKey(key, android.os.SystemClock.uptimeMillis()) }
                if (key.hidden) view.visibility = INVISIBLE
                buttons[view] = key
                container.addView(view,
                    LayoutParams(0, LayoutParams.MATCH_PARENT, if (key.action == KeyAction.Space) 1.5f else 1f).apply {
                        setMargins(dp(2), dp(2), dp(2), dp(2))
                    })
            }
            keys.addView(container, LayoutParams(LayoutParams.MATCH_PARENT, dp(if (compact) 38 else 49)))
        }
        if (pad != null) fade(true)
    }

    private fun fade(enabled: Boolean) {
        buttons.keys.forEach { it.setTextColor(if (enabled) Color.TRANSPARENT else
            if (buttons[it]?.action == KeyAction.Text) palette.keyText else palette.functionText) }
    }

    private fun hit(event: MotionEvent, remember: Boolean = false): Key? {
        val bounds = Rect()
        val result = buttons.entries.firstOrNull { (view, _) ->
            view.getDrawingRect(bounds)
            offsetDescendantRectToMyCoords(view, bounds)
            view.visibility == VISIBLE && bounds.contains(event.x.toInt(), event.y.toInt())
        }?.value
        if (remember && result != null) originBounds.set(bounds)
        return result
    }

    private val hold = object : Runnable {
        override fun run() {
            val key = origin ?: return
            when (key.action) {
                KeyAction.Space -> {
                    pad = Trackpad(anchor, dp(12).toFloat())
                    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                    fade(true)
                }
                KeyAction.Backspace -> {
                    onKey(key, android.os.SystemClock.uptimeMillis())
                    if (origin === key) postDelayed(this, repeatDelay(repeats++))
                }
                KeyAction.Language -> {
                    val view = buttons.entries.firstOrNull { it.value == key }?.key ?: return
                    origin = null
                    menu = PopupMenu(context, view).apply {
                        InputScheme.entries.forEach { menu.add(0, it.ordinal, 0, it.label) }
                        setOnMenuItemClickListener { onScheme(InputScheme.entries[it.itemId]); true }
                        show()
                    }
                }
                else -> Unit
            }
        }
    }

    /**
     * 按键气泡：只在可确认的普通文本字段里，按下普通键时预览键面。
     * 只显示键面文字，不显示字段内容、候选或提交值，也不额外调用按键。
     */
    private fun showPreview(key: Key) {
        if (!previewAllowed || key.action != KeyAction.Text) return
        val view = buttons.entries.firstOrNull { it.value == key }?.key ?: return
        // Both the hit rectangle and ViewOverlay use coordinates local to the keyboard.
        val bounds = originBounds
        previewPaint.textSize = view.textSize
        previewPaint.typeface = view.typeface
        val metrics = previewPaint.fontMetrics
        val popupWidth = (previewPaint.measureText(key.label) + dp(20)).toInt()
        val popupHeight = (metrics.descent - metrics.ascent + dp(12)).toInt()
        val area = KeyBounds(paddingLeft, paddingTop, width - paddingRight, height - paddingBottom)
        val placed = KeyPreviewLayout.place(
            KeyBounds(bounds.left, bounds.top, bounds.right, bounds.bottom),
            popupWidth, popupHeight, dp(4), area) ?: return
        preview.show(key.label, placed.left, placed.top, placed.right, placed.bottom,
            palette.popupBackground, palette.popupText, palette.popupBorder,
            view.textSize, view.typeface, dp(1).toFloat())
        previewKeyBounds = bounds
        overlay.remove(preview)
        overlay.add(preview)
    }

    /** 抬起、取消、多指、切层、重排、失焦、隐藏和视图分离都撤下气泡。 */
    private fun hidePreview() {
        overlay.remove(preview)
        preview.clear()
        previewKeyBounds = null
    }

    /** 系统内联建议的独立横滚容器，就在原候选条旁边。 */
    fun addInlineSuggestion(view: View, position: Int) {
        inlineContainer?.addView(view, position)
        inlineRow?.visibility = VISIBLE
    }

    fun clearInlineSuggestions() {
        inlineContainer?.removeAllViews()
        inlineRow?.visibility = GONE
    }

    /** 内联建议条可用的宽度和高度，供系统建议的尺寸计算使用。 */
    fun inlineArea(): InlineSuggestionArea =
        InlineSuggestionArea((width - paddingLeft - paddingRight).coerceAtLeast(0), inlineRow?.layoutParams?.height ?: 0)

    private fun cancelGesture() {
        removeCallbacks(hold)
        hidePreview()
        origin = null
        repeats = 0
        if (pad != null) fade(false)
        pad = null
        if (temporary) {
            temporary = false
            activeRows?.let(::drawRows)
        }
    }

    fun endSession() {
        cancelGesture()
        clearInlineSuggestions()
        menu?.dismiss()
        menu = null
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        stopObservingPalette = SystemPalette.observe(context) {
            if (isAttachedToWindow) refreshPalette()
        }
    }

    override fun onDetachedFromWindow() {
        stopObservingPalette?.invoke()
        stopObservingPalette = null
        endSession()
        super.onDetachedFromWindow()
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (!hasWindowFocus) cancelGesture()
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            cancelGesture()
            val key = hit(event, remember = true) ?: run {
                hidePreview()
                return super.dispatchTouchEvent(event)
            }
            try {
                showPreview(key)
            } catch (_: RuntimeException) {
                hidePreview()
            }
            when (key.action) {
                KeyAction.Backspace, KeyAction.Space, KeyAction.Language -> {
                    anchor = event.x
                    postDelayed(hold, HOLD_MS)
                }
                KeyAction.Shift, KeyAction.Layer -> {
                    if (key.action == KeyAction.Layer && key.label != "123") return super.dispatchTouchEvent(event)
                    temporary = true
                    drawRows(KeyboardLayout.rows(false, InputScheme.Quanpin,
                        if (key.action == KeyAction.Layer) KeyLayer.Numbers else KeyLayer.Letters, true))
                }
                else -> return super.dispatchTouchEvent(event)
            }
            origin = key
            if (key.action == KeyAction.Backspace) onKey(key, event.eventTime)
            return true
        }
        when (event.actionMasked) {
            // 离开原键立即撤下气泡，不增加滑行选字。
            MotionEvent.ACTION_MOVE ->
                if (previewKeyBounds?.contains(event.x.toInt(), event.y.toInt()) != true) hidePreview()
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_DOWN -> hidePreview()
        }
        val key = origin ?: return super.dispatchTouchEvent(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> cancelGesture()
            MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> {
                val onOrigin = originBounds.contains(event.x.toInt(), event.y.toInt())
                if (temporary && (event.x < keys.left || event.x >= keys.right ||
                        event.y < keys.top || event.y >= keys.bottom)) {
                    cancelGesture()
                    return true
                }
                val target = if (onOrigin) key else hit(event)
                val drag = pad
                if (drag != null) {
                    val delta = drag.move(event.x)
                    if (delta != 0) onDrag(delta)
                } else if (!temporary && target != key) {
                    cancelGesture()
                    return true
                } else if (key.action == KeyAction.Space) anchor = event.x
                if (event.actionMasked == MotionEvent.ACTION_UP) {
                    val result = when {
                        drag != null || key.action == KeyAction.Backspace -> null
                        target?.action == key.action -> key
                        else -> slideTarget(key.action, target)
                    }
                    cancelGesture()
                    result?.let { onKey(it, event.eventTime) }
                }
            }
        }
        return true
    }

    private fun renderCandidates(editor: Long, frame: InputFrame?) {
        val resetScroll = renderedEditor != editor || renderedFrame?.windowStart != frame?.windowStart ||
            renderedFrame?.rawInput != frame?.rawInput ||
            renderedFrame?.auxiliaryActive != frame?.auxiliaryActive ||
            renderedFrame?.auxiliaryCode != frame?.auxiliaryCode
        renderedEditor = editor
        renderedFrame = frame
        candidates.removeAllViews()
        choices.removeAllViews()
        chips.clear()
        if (frame != null) {
            fun page(delta: Int) = onPage(delta, editor, frame.sessionId, frame.generation)
            if (frame.windowStart > 0) candidates.addView(candidateButton("‹", "上一页") { page(-1) })
            for ((index, candidate) in frame.candidates.withIndex()) {
                val token = CandidateToken(editor, frame.sessionId, frame.generation, frame.windowStart + index, false)
                candidates.addView(candidateButton(candidate, "候选 $candidate") { onSelect(token) })
            }
            if (frame.auxiliaryMatchesNothing) candidates.addView(candidateNotice("无匹配候选"))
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
            styleChip(this)
            chips.add(this)
            layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, dp(if (compact) 32 else 40))
            setPadding(dp(9), 0, dp(9), 0)
            minimumWidth = dp(40)
        }

    /** Text in the candidate row that can be read out but not chosen. */
    private fun candidateNotice(text: String) = label(text, 13f).apply {
        contentDescription = text
        layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, dp(if (compact) 32 else 40))
        setPadding(dp(9), 0, dp(9), 0)
    }

    private fun button(text: String, description: String, special: Boolean, click: () -> Unit) =
        label(text, if (compact || special) 13f else 17f).apply {
            contentDescription = description
            styleKey(this, special)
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
        setTextColor(palette.keyText)
        maxLines = 1
        includeFontPadding = false
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density + 0.5f).toInt()
}
