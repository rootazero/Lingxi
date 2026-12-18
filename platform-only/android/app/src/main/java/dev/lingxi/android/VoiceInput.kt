package dev.lingxi.android

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer

internal enum class VoiceFailure(val message: String) {
    Unsupported("此设备没有可用的端侧语音识别"),
    Permission("请允许灵犀使用麦克风，然后再点语音"),
    Field("此输入框不支持语音输入"),
    Microphone("麦克风不可用，请稍后再试"),
    NoSpeech("没有识别到语音"),
    Busy("语音识别正忙，请稍后再试"),
    Language("当前系统语言暂不支持端侧语音识别"),
    Downloading("需要端侧语音模型，请按系统提示下载后再试"),
    Failed("语音识别失败，请重试"),
}

/** Maps a [SpeechRecognizer] error code; [downloadRequested] says a model download was triggered. */
internal fun voiceFailure(code: Int, downloadRequested: Boolean): VoiceFailure = when (code) {
    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> VoiceFailure.Permission
    SpeechRecognizer.ERROR_AUDIO -> VoiceFailure.Microphone
    SpeechRecognizer.ERROR_SPEECH_TIMEOUT, SpeechRecognizer.ERROR_NO_MATCH -> VoiceFailure.NoSpeech
    SpeechRecognizer.ERROR_RECOGNIZER_BUSY, SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> VoiceFailure.Busy
    SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> VoiceFailure.Language
    SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ->
        if (downloadRequested) VoiceFailure.Downloading else VoiceFailure.Language
    else -> VoiceFailure.Failed
}

internal interface RecognizerEvents {
    fun partial(text: String)
    fun final(text: String?)
    fun failed(failure: VoiceFailure)
}

/** One listening attempt. Implementations must not call [RecognizerEvents] after [destroy]. */
internal interface Recognizer {
    fun start(language: String, events: RecognizerEvents)
    fun stop()
    fun destroy()
}

internal enum class VoicePhase { Idle, Listening, Stopping }

/**
 * Tap-to-talk session independent of the pinyin engine. Every attempt owns a fresh recognizer, so a
 * late callback from a cancelled or finished attempt can never reach the editor.
 */
internal class VoiceSession(
    private val deliver: (String) -> Unit,
    private val changed: () -> Unit,
) {
    var phase = VoicePhase.Idle
        private set
    var partial = ""
        private set
    var failure: VoiceFailure? = null
        private set
    private var current: Recognizer? = null
    /** Identity of the live attempt; cleared when it ends so every later callback is ignored. */
    private var attempt: Any? = null

    val active get() = phase != VoicePhase.Idle

    fun start(recognizer: Recognizer, language: String) {
        cancel()
        val token = Any()
        attempt = token
        current = recognizer
        phase = VoicePhase.Listening
        failure = null
        recognizer.start(language, object : RecognizerEvents {
            override fun partial(text: String) {
                if (token !== attempt) return
                partial = text
                changed()
            }

            override fun final(text: String?) {
                if (token !== attempt) return
                end()
                val result = text?.trim().orEmpty()
                if (result.isEmpty()) failure = VoiceFailure.NoSpeech else deliver(result)
                changed()
            }

            override fun failed(failure: VoiceFailure) {
                if (token !== attempt) return
                end()
                this@VoiceSession.failure = failure
                changed()
            }
        })
    }

    fun stop() {
        if (phase != VoicePhase.Listening) return
        phase = VoicePhase.Stopping
        current?.stop()
        changed()
    }

    /** Drops the attempt and any result it might still produce. */
    fun cancel() = end()

    fun fail(failure: VoiceFailure) {
        cancel()
        this.failure = failure
    }

    fun clearFailure() { failure = null }

    private fun end() {
        val previous = current
        attempt = null
        current = null
        phase = VoicePhase.Idle
        partial = ""
        previous?.destroy()
    }
}

/**
 * Android's built-in on-device recognizer (API 31+). Audio is captured by the system recognition
 * service, so the IME never holds a microphone stream. The default recognizer is never used because
 * it may stream audio to remote servers.
 */
internal class SystemRecognizer private constructor(
    private val context: Context,
    private val recognizer: SpeechRecognizer,
) : Recognizer {
    private var destroyed = false

    override fun start(language: String, events: RecognizerEvents) {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            .putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, context.packageName)
        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onPartialResults(partialResults: Bundle?) {
                if (!destroyed) best(partialResults)?.let(events::partial)
            }

            override fun onResults(results: Bundle?) {
                if (!destroyed) events.final(best(results))
            }

            override fun onError(error: Int) {
                if (destroyed) return
                val download = error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE && requestModel(intent)
                events.failed(voiceFailure(error, download))
            }

            override fun onReadyForSpeech(params: Bundle?) = Unit
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit
        })
        recognizer.startListening(intent)
    }

    private fun requestModel(intent: Intent): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        return try {
            recognizer.triggerModelDownload(intent)
            true
        } catch (_: RuntimeException) {
            false
        }
    }

    override fun stop() {
        if (!destroyed) recognizer.stopListening()
    }

    override fun destroy() {
        if (destroyed) return
        destroyed = true
        recognizer.destroy()
    }

    companion object {
        /** Returns the recognizer or the reason it cannot listen. Call on the main thread. */
        @SuppressLint("NewApi")
        fun open(context: Context): Result<Recognizer> {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                !SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) {
                return Result.failure(VoiceUnavailable(VoiceFailure.Unsupported))
            }
            if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                return Result.failure(VoiceUnavailable(VoiceFailure.Permission))
            }
            return try {
                Result.success(SystemRecognizer(context, SpeechRecognizer.createOnDeviceSpeechRecognizer(context)))
            } catch (_: UnsupportedOperationException) {
                Result.failure(VoiceUnavailable(VoiceFailure.Unsupported))
            }
        }

        private fun best(bundle: Bundle?): String? =
            bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
    }
}

internal class VoiceUnavailable(val failure: VoiceFailure) : Exception(failure.name)
