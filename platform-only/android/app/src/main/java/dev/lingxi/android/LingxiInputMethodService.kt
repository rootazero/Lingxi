package dev.lingxi.android

import android.content.Intent
import android.content.res.Configuration
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.InlineSuggestionsRequest
import android.view.inputmethod.InlineSuggestionsResponse
import java.util.Locale
import java.util.concurrent.Executors

class LingxiInputMethodService : InputMethodService() {
    private val main = Handler(Looper.getMainLooper())
    private val engineLoader = Executors.newSingleThreadExecutor()
    private var keyboard: KeyboardView? = null
    private var editor: AndroidInputConnectionAdapter? = null
    private var editorInfo: EditorInfo? = null
    private var editorGeneration = 0L
    private var engine: RustSession? = null
    private var frame: InputFrame? = null
    private var loadRequest = 0L
    private var loading = false
    private var destroyed = false
    private var chinese = true
    private var shift = ShiftState()
    private var automatic = false
    private val spelling = Spelling()
    private var layer = KeyLayer.Letters
    private var scheme = InputScheme.Quanpin
    private val store by lazy { LingxiResources.store(filesDir) }
    private var resources: SettingsSnapshot? = null
    private var learningAllowed = false
    private var learningDirty = false
    private val voice = VoiceSession(::dictated, ::render)
    private val inlineGate = InlineSuggestionGate()
    private val inlineSlots = mutableSetOf<Int>()
    private var inlineSpec: InlineSuggestionLayout? = null
    // Android may request presentation specs immediately before onStartInput.
    private var startingInline: Pair<EditorInfo, android.view.inputmethod.InputConnection>? = null
    private var connectionId = 0L
    private val settingsChanged: () -> Unit = {
        main.post {
            if (!destroyed) {
                refreshResources()
                updateLearning()
                render()
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        store.addListener(settingsChanged)
    }

    override fun onEvaluateFullscreenMode() = false

    override fun onCreateInputView(): View = KeyboardView(
        this, ::press, ::select, ::page, ::drag, ::chooseScheme, ::openSettings,
    ).also {
        keyboard?.endSession()
        if (keyboard != null) resetInline()
        keyboard = it
        render()
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        voice.cancel()
        voice.clearFailure()
        keyboard?.endSession()
        editor?.disarmSpace()
        if (restarting) activeEditor()?.finish()
        val starting = startingInline
        startingInline = null
        super.onStartInput(attribute, restarting)
        editor = null
        resetEngine()
        if (learningDirty) retireEngine()
        editorInfo = attribute
        connectionId++
        val connection = currentInputConnection
        if (attribute != null && connection != null) {
            editor = AndroidInputConnectionAdapter(connection, attribute.initialSelStart, attribute.initialSelEnd)
        }
        if (starting != null && starting.first === attribute && starting.second === connection && policy().canInlineSuggest) {
            inlineGate.begin(editorGeneration, connectionId)
        } else {
            resetInline()
        }
        shift = ShiftState()
        layer = when (attribute?.inputType?.and(InputType.TYPE_MASK_CLASS)) {
            InputType.TYPE_CLASS_NUMBER, InputType.TYPE_CLASS_PHONE, InputType.TYPE_CLASS_DATETIME -> KeyLayer.Numbers
            else -> KeyLayer.Letters
        }
        refreshResources(retry = true)
        updateLearning()
        render()
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        refreshResources()
        keyboard?.refreshPalette()
        render()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        keyboard?.refreshPalette()
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        voice.cancel()
        keyboard?.endSession()
        editor?.disarmSpace()
        resetInline()
        if (!finishingInput) {
            activeEditor()?.finish()
            resetEngine()
            render()
        }
    }

    override fun onWindowHidden() {
        voice.cancel()
        keyboard?.endSession()
        editor?.disarmSpace()
        resetInline()
        super.onWindowHidden()
    }

    override fun onFinishInput() {
        voice.cancel()
        keyboard?.endSession()
        editor?.disarmSpace()
        resetInline()
        activeEditor()?.finish()
        editor = null
        editorInfo = null
        resetEngine()
        if (learningDirty) retireEngine()
        updateLearning()
        render()
    }

    override fun onUpdateSelection(
        oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int,
        candidatesStart: Int, candidatesEnd: Int,
    ) {
        val target = activeEditor() ?: return
        if (!target.updateSelection(newSelStart, newSelEnd, candidatesStart, candidatesEnd)) {
            keyboard?.endSession()
            target.finish()
            resetEngine()
        }
        render()
    }

    override fun onDestroy() {
        voice.cancel()
        keyboard?.endSession()
        editor?.disarmSpace()
        resetInline()
        destroyed = true
        store.removeListener(settingsChanged)
        loadRequest++
        retireEngine()
        engineLoader.shutdown()
        keyboard = null
        super.onDestroy()
    }

    private fun activeEditor(): AndroidInputConnectionAdapter? =
        editor?.takeIf { it.isBoundTo(currentInputConnection) }

    private fun policy(): EditorPolicy = EditorPolicy.from(
        editorInfo?.inputType ?: InputType.TYPE_NULL, editorInfo?.imeOptions ?: 0,
        activeEditor() != null, resources?.learningEnabled == true,
    )

    private fun canCompose() = policy().canCompose

    /**
     * API 30 起的内联建议请求。资格只看当前字段，
     * 空间按实际可用区域和密度计算，算不出来就不给规格。
     */
    override fun onCreateInlineSuggestionsRequest(uiExtras: Bundle): InlineSuggestionsRequest? {
        resetInline()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val info = currentInputEditorInfo ?: return null
        val connection = currentInputConnection ?: return null
        if (!EditorPolicy.from(info.inputType, info.imeOptions, true, false).canInlineSuggest) return null
        val layout = inlineLayout() ?: return null
        val request = try { InlineSuggestions.buildRequest(layout, uiExtras) } catch (_: RuntimeException) { null } ?: return null
        inlineSpec = layout
        if (info === editorInfo && activeEditor() != null) {
            inlineGate.begin(editorGeneration, connectionId)
        } else {
            startingInline = info to connection
        }
        return request
    }

    /**
     * 系统内联建议的响应。先撤下上次响应，再检查配对请求、字段代次和隐私，
     * 任何一项不过就不接收。渲染只挂载系统给的视图，交给系统处理点击和确认。
     */
    override fun onInlineSuggestionsResponse(response: InlineSuggestionsResponse): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !policy().canInlineSuggest) {
            resetInline()
            return false
        }
        clearInlinePresentation()
        val suggestions = response.inlineSuggestions
        val sequence = inlineGate.accept(editorGeneration, connectionId, suggestions.isNotEmpty())
        if (sequence < 0) return false
        val host = keyboard ?: return false
        val spec = inlineSpec ?: return false
        val generation = editorGeneration
        fun current(): Boolean {
            if (destroyed || keyboard !== host || inlineGate.responseSequence() != sequence ||
                generation != editorGeneration) return false
            if (!policy().canInlineSuggest) {
                resetInline()
                return false
            }
            return host.isShown && host.isAttachedToWindow && inlineRoomAvailable() && host.inlineArea().width >= spec.minWidth
        }
        if (!current()) return false
        return InlineSuggestions.inflate(this, suggestions.take(spec.maxCount), spec) { index, view ->
            if (!current() || view.parent != null) return@inflate
            if (inlineSlots.add(index)) host.addInlineSuggestion(view, inlineSlots.count { it < index })
        }
    }

    private fun clearInlinePresentation() {
        inlineSlots.clear()
        keyboard?.clearInlineSuggestions()
    }

    private fun resetInline() {
        inlineGate.invalidate()
        startingInline = null
        inlineSpec = null
        clearInlinePresentation()
    }

    private fun inlineLayout(): InlineSuggestionLayout? {
        val density = getResources().displayMetrics.density
        val area = keyboard?.inlineArea()
        val height = area?.height ?: KeyboardView.inlineHeight(getResources())
        return InlineSuggestionLayoutCalculator.compute(
            area?.width?.takeIf { it > 0 } ?: maxWidth, height, density)
    }

    /** 有活动组合、语音或错误提示时不给内联建议留位置。 */
    private fun inlineRoomAvailable(): Boolean {
        if (frame?.active == true) return false
        if (voice.active || voice.failure != null || (chinese && canCompose() && engine == null)) return false
        return true
    }

    private fun updateLearning() {
        val consent = try { store.read().learningEnabled } catch (_: Exception) { false }
        val allowed = consent && policy().canLearn
        if (allowed == learningAllowed) return
        val session = engine ?: return
        try {
            session.setLearning(allowed)
            learningAllowed = allowed
        } catch (_: NativeImeException) {
            session.close()
            engine = null
            frame = null
            spelling.reset()
            learningAllowed = false
        }
    }

    private fun retireEngine() {
        val previous = engine ?: return
        val persist = learningDirty
        learningAllowed = false
        learningDirty = false
        engine = null
        engineLoader.execute {
            previous.use {
                if (persist) try { it.persist() } catch (_: NativeImeException) { }
            }
        }
    }

    private fun refreshResources(retry: Boolean = false) {
        if (frame?.active == true) return
        val next = try { store.read() } catch (_: Exception) { return }
        val previous = resources
        if (previous != null && next == previous.copy(doubleSpace = next.doubleSpace, autoCap = next.autoCap) &&
            (loading || engine != null || !retry)) {
            resources = next
            return
        }
        resources = next
        scheme = next.scheme
        spelling.semicolonIsPinyin = next.scheme.semicolonIsPinyin
        retireEngine()
        frame = null
        val request = ++loadRequest
        loading = next.dictionary != null
        // Also without a dictionary, in loading order, so that no earlier load leaves its auxiliary reason behind.
        engineLoader.execute {
            val prepared = try {
                openKeyboardSession(store, next)
            } catch (_: Exception) {
                null
            } catch (_: LinkageError) {
                null
            }
            main.post {
                if (request != loadRequest || destroyed) prepared?.close()
                else {
                    loading = false
                    engine = prepared
                    updateLearning()
                    render()
                }
            }
        }
    }

    private fun chooseScheme(selected: InputScheme) {
        engineLoader.execute { runCatching { store.update(selected, null) } }
    }

    private fun drag(delta: Int) {
        val target = activeEditor() ?: return
        interruptVoice()
        target.disarmSpace()
        val current = frame
        if (current == null) target.moveDocument(delta)
        else spelling.move(current, delta) { offset ->
            (spelling.marked(current) == current.rawInput || target.compose(current.rawInput)) &&
                target.moveComposition(offset)
        }
    }

    private fun press(key: Key, eventTime: Long) {
        val target = activeEditor() ?: return
        if (key.action != KeyAction.Voice) interruptVoice()
        val active = frame?.active == true
        if (active || key.action != KeyAction.Space) target.disarmSpace()
        when (key.action) {
            KeyAction.Voice -> toggleVoice()
            KeyAction.Language -> {
                if (active) {
                    process(InputEvent(EventKind.Enter))
                    if (frame?.active == true) return
                }
                chinese = !chinese
                shift = ShiftState()
                layer = KeyLayer.Letters
            }
            KeyAction.Layer -> {
                layer = if (layer == KeyLayer.Letters) KeyLayer.Numbers else KeyLayer.Letters
            }
            KeyAction.Shift -> shift.tap(eventTime, automatic)
            KeyAction.Picker -> getSystemService(InputMethodManager::class.java).showInputMethodPicker()
            KeyAction.Escape -> clear(target)
            KeyAction.Backspace -> if (active) process(InputEvent(EventKind.Backspace)) else target.deleteBackward()
            KeyAction.Space -> if (active) process(InputEvent(EventKind.Space)) else target.space(
                eventTime, canCompose() && resources?.doubleSpace != false, chinese)
            KeyAction.Confirm -> when {
                active && scheme == InputScheme.NineKey -> process(InputEvent(EventKind.Space))
                active -> process(InputEvent(EventKind.Enter))
                else -> confirmEditor(target)
            }
            KeyAction.Text -> {
                val code = key.value.singleOrNull()
                val compose = !key.literal && chinese && layer == KeyLayer.Letters && engine != null && canCompose()
                when {
                    compose && scheme == InputScheme.NineKey && code != null && code in '1'..'9' ->
                        process(InputEvent(EventKind.Digit, code.digitToInt()))
                    compose && code != null && (code in 'a'..'z' || code == AUXILIARY_TRIGGER) ->
                        process(InputEvent(EventKind.Char, code.code))
                    else -> {
                        if (active) frame?.let { settleEvents(it).forEach(::process) }
                        if (frame?.active != true && activeEditor() === target) {
                            if (target.commit(key.value) && code?.isLetter() == true) shift.consume()
                        }
                    }
                }
            }
        }
        render()
    }

    private fun clear(target: AndroidInputConnectionAdapter) {
        if (!target.replaceCompositionWithEmpty()) target.finish()
        resetEngine()
    }

    private fun confirmEditor(target: AndroidInputConnectionAdapter) {
        val info = editorInfo ?: return
        val options = info.imeOptions
        val action = options and EditorInfo.IME_MASK_ACTION
        if (options and EditorInfo.IME_FLAG_NO_ENTER_ACTION == 0 &&
            action != EditorInfo.IME_ACTION_NONE && action != EditorInfo.IME_ACTION_UNSPECIFIED &&
            target.performAction(action)) return
        target.commit("\n")
    }

    /** Typing, candidate taps and cursor drags take over from an unfinished dictation. */
    private fun interruptVoice() {
        voice.cancel()
        voice.clearFailure()
    }

    private fun toggleVoice() {
        when (voice.phase) {
            VoicePhase.Listening -> return voice.stop()
            VoicePhase.Stopping -> return voice.cancel()
            VoicePhase.Idle -> voice.clearFailure()
        }
        if (frame?.active == true) {
            process(InputEvent(EventKind.Enter))
            if (frame?.active == true) return
        }
        if (!policy().canDictate) return voice.fail(VoiceFailure.Field)
        SystemRecognizer.open(this).fold(
            onSuccess = { recognizer ->
                try {
                    voice.start(recognizer, Locale.getDefault().toLanguageTag())
                } catch (_: RuntimeException) {
                    voice.fail(VoiceFailure.Failed)
                }
            },
            onFailure = { error ->
                val failure = (error as? VoiceUnavailable)?.failure ?: VoiceFailure.Failed
                voice.fail(failure)
                if (failure == VoiceFailure.Permission) {
                    startActivity(Intent(this, VoicePermissionActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            },
        )
    }

    /** Speech goes straight to the editor and never reaches the pinyin engine or its learning. */
    private fun dictated(text: String) {
        val target = activeEditor() ?: return
        if (policy().canDictate && frame?.active != true) target.commit(text)
    }

    private fun select(token: CandidateToken) {
        interruptVoice()
        val current = frame ?: return
        if (!token.matches(editorGeneration, current)) return
        val kind = if (token.pinyin) EventKind.SelectPinyin else EventKind.Select
        process(InputEvent(kind, token.index))
        render()
    }

    private fun page(delta: Int, editor: Long, session: Long, generation: Long) {
        interruptVoice()
        val current = frame ?: return
        if (!current.active || editor != editorGeneration || session != current.sessionId ||
            generation != current.generation) return
        process(InputEvent(EventKind.Page, delta))
        render()
    }

    private fun process(event: InputEvent) {
        val target = activeEditor() ?: return
        if (!canCompose()) return
        updateLearning()
        val session = engine ?: return
        target.disarmSpace()
        val next = try { spelling.edit(event, session::process) ?: return } catch (_: NativeImeException) {
            target.finish()
            learningDirty = false
            spelling.reset()
            retireEngine()
            frame = null
            editorGeneration++
            refreshAfterFailure()
            return
        }
        val owner = editorGeneration
        fun current() = engine === session && editorGeneration == owner && activeEditor() === target
        val token = next.selectionToken
        val applied = when {
            token != 0L && next.commit != null -> {
                val write = target.commitSelection(next.commit, ::current) { learningAllowed && policy().canLearn }
                if (engine !== session) return
                val verified = write == SelectionWrite.Verified && current()
                val settled = session.finishSelection(token, verified)
                if (verified && settled) learningDirty = true
                write != SelectionWrite.Rejected
            }
            next.commit != null -> target.commit(next.commit)
            else -> true
        }
        if (!current()) return
        val composed = applied && when {
            next.active -> target.compose(spelling.marked(next))
            next.commit != null -> true
            else -> target.replaceCompositionWithEmpty()
        }
        if (composed) {
            frame = next.takeIf { it.active }
            if (next.active) spelling.restore(next, target::moveComposition)
            if (frame == null) main.post { if (!destroyed) { refreshResources(); render() } }
        } else {
            target.finish()
            resetEngine()
        }
    }

    private fun refreshAfterFailure() {
        main.post { if (!destroyed) { refreshResources(retry = true); render() } }
    }

    private fun resetEngine() {
        spelling.reset()
        frame = null
        editorGeneration++
        try { engine?.process(InputEvent(EventKind.Reset)) } catch (_: NativeImeException) {
            engine?.close()
            engine = null
        }
    }

    private fun render() {
        val chineseLayout = chinese && canCompose() && (engine != null || scheme != InputScheme.NineKey)
        val failure = voice.failure
        val message = when {
            voice.phase == VoicePhase.Listening -> "正在聆听… " + voice.partial
            voice.phase == VoicePhase.Stopping -> "正在识别… " + voice.partial
            failure != null -> failure.message
            !chinese || !canCompose() || engine != null -> null
            loading -> "正在加载词库…"
            else -> "打开设置安装基础词库"
        }
        automatic = !chinese && canCompose() && layer == KeyLayer.Letters && resources?.autoCap != false &&
            activeEditor()?.sentenceBoundary() == true
        if (inlineSpec != null) {
            if (!policy().canInlineSuggest) resetInline()
            else if (!inlineRoomAvailable()) {
                inlineGate.dismiss()
                clearInlinePresentation()
            }
        }
        keyboard?.render(editorGeneration, frame,
            KeyboardLayout.rows(chineseLayout, scheme, layer, shift.upper(automatic), shift.locked, voice.active,
                spelling.semicolonKey(frame,
                    resources?.let { it.auxiliaryEnabled && it.auxiliaryTableId.isNotEmpty() } == true)),
            message, messageOpensSettings = message != null && !voice.active && failure == null,
            canPreview = policy().canPreview)
    }

    private fun openSettings() {
        startActivity(Intent(this, SettingsActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}
