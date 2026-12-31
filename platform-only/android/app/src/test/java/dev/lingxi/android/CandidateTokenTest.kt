package dev.lingxi.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CandidateTokenTest {
    @Test fun tokenRequiresCurrentEditorEngineAndPage() {
        val frame = InputFrame(5, 12, "ni", "ni", "ni", null, arrayOf("你"), emptyArray(), 6, false, false)
        val token = CandidateToken(2, 5, 12, 6, false)
        assertTrue(token.matches(2, frame))
        assertFalse(token.matches(1, frame))
        assertFalse(token.matches(2, frame.copy(sessionId = 3)))
        assertFalse(token.matches(2, frame.copy(generation = 11)))
        assertFalse(token.matches(2, frame.copy(windowStart = 0)))
        assertFalse(token.copy(pinyin = true).matches(2, frame))
    }

    @Test fun inlineSuggestionsDoNotEnterTheCandidateList() {
        // 内联建议由系统单独提供，候选令牌只认帧里的候选和拼音选择。
        val frame = InputFrame(5, 12, "ni", "ni", "ni", null, arrayOf("你"), emptyArray(), 6, false, false)
        assertFalse(CandidateToken(2, 5, 12, 7, false).matches(2, frame))
        assertFalse(CandidateToken(2, 5, 12, 6, true).matches(2, frame))
        assertTrue(CandidateToken(2, 5, 12, 6, false).matches(2, frame))
    }
}
