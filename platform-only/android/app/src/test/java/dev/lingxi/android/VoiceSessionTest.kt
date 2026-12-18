package dev.lingxi.android

import android.speech.SpeechRecognizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceSessionTest {
    private class FakeRecognizer : Recognizer {
        lateinit var events: RecognizerEvents
        var language: String? = null
        var stops = 0
        var destroyed = false

        override fun start(language: String, events: RecognizerEvents) {
            this.language = language
            this.events = events
        }

        override fun stop() { stops++ }
        override fun destroy() { destroyed = true }
    }

    private val delivered = mutableListOf<String>()
    private var changes = 0
    private val session = VoiceSession({ delivered += it }, { changes++ })

    @Test fun finalResultIsTrimmedDeliveredOnceAndReleasesRecognizer() {
        val recognizer = FakeRecognizer()
        session.start(recognizer, "zh-CN")
        assertEquals("zh-CN", recognizer.language)
        assertEquals(VoicePhase.Listening, session.phase)
        recognizer.events.partial("今天")
        assertEquals("今天", session.partial)
        session.stop()
        assertEquals(VoicePhase.Stopping, session.phase)
        assertEquals(1, recognizer.stops)
        recognizer.events.final("  今天天气很好 ")
        recognizer.events.final("重复")
        recognizer.events.partial("迟到")
        recognizer.events.failed(VoiceFailure.Failed)
        assertEquals(listOf("今天天气很好"), delivered)
        assertEquals(VoicePhase.Idle, session.phase)
        assertEquals("", session.partial)
        assertTrue(recognizer.destroyed)
        assertNull(session.failure)
    }

    @Test fun cancelledAttemptCannotReachTheEditor() {
        val first = FakeRecognizer()
        session.start(first, "zh-CN")
        session.cancel()
        assertTrue(first.destroyed)
        first.events.partial("旧")
        first.events.final("旧结果")
        first.events.failed(VoiceFailure.Failed)
        assertTrue(delivered.isEmpty())
        assertNull(session.failure)

        val second = FakeRecognizer()
        session.start(second, "en-US")
        first.events.final("迟到")
        second.events.final("hello")
        assertEquals(listOf("hello"), delivered)
    }

    @Test fun restartReleasesThePreviousRecognizer() {
        val first = FakeRecognizer()
        session.start(first, "zh-CN")
        session.start(FakeRecognizer(), "zh-CN")
        assertTrue(first.destroyed)
    }

    @Test fun emptyResultAndErrorsBecomeFailures() {
        val silent = FakeRecognizer()
        session.start(silent, "zh-CN")
        silent.events.final("   ")
        assertEquals(VoiceFailure.NoSpeech, session.failure)
        assertTrue(delivered.isEmpty())

        val broken = FakeRecognizer()
        session.start(broken, "zh-CN")
        assertNull(session.failure)
        broken.events.failed(VoiceFailure.Microphone)
        assertEquals(VoiceFailure.Microphone, session.failure)
        assertFalse(session.active)
        assertTrue(broken.destroyed)
        session.clearFailure()
        assertNull(session.failure)
    }

    @Test fun stopOnlyAppliesWhileListening() {
        session.stop()
        assertEquals(VoicePhase.Idle, session.phase)
        val recognizer = FakeRecognizer()
        session.start(recognizer, "zh-CN")
        session.stop()
        session.stop()
        assertEquals(1, recognizer.stops)
    }

    @Test fun failKeepsReasonAfterCancelling() {
        val recognizer = FakeRecognizer()
        session.start(recognizer, "zh-CN")
        session.fail(VoiceFailure.Field)
        assertTrue(recognizer.destroyed)
        assertEquals(VoiceFailure.Field, session.failure)
        assertEquals(VoicePhase.Idle, session.phase)
    }

    @Test fun errorCodesMapToUserFacingFailures() {
        assertEquals(VoiceFailure.Permission, voiceFailure(SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS, false))
        assertEquals(VoiceFailure.Microphone, voiceFailure(SpeechRecognizer.ERROR_AUDIO, false))
        assertEquals(VoiceFailure.NoSpeech, voiceFailure(SpeechRecognizer.ERROR_NO_MATCH, false))
        assertEquals(VoiceFailure.NoSpeech, voiceFailure(SpeechRecognizer.ERROR_SPEECH_TIMEOUT, false))
        assertEquals(VoiceFailure.Busy, voiceFailure(SpeechRecognizer.ERROR_RECOGNIZER_BUSY, false))
        assertEquals(VoiceFailure.Busy, voiceFailure(SpeechRecognizer.ERROR_TOO_MANY_REQUESTS, false))
        assertEquals(VoiceFailure.Language, voiceFailure(SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, true))
        assertEquals(VoiceFailure.Language, voiceFailure(SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE, false))
        assertEquals(VoiceFailure.Downloading, voiceFailure(SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE, true))
        assertEquals(VoiceFailure.Failed, voiceFailure(SpeechRecognizer.ERROR_NETWORK, false))
        assertEquals(VoiceFailure.Failed, voiceFailure(SpeechRecognizer.ERROR_CLIENT, false))
    }

    @Test fun voiceKeyFollowsListeningState() {
        fun voiceKey(listening: Boolean) = KeyboardLayout.rows(true, InputScheme.Quanpin, KeyLayer.Letters, listening = listening)
            .last().single { it.action == KeyAction.Voice }
        assertEquals("语音", voiceKey(false).label)
        assertEquals("停止", voiceKey(true).label)
    }
}
