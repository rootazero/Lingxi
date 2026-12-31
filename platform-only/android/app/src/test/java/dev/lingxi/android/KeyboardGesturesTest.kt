package dev.lingxi.android

import org.junit.Assert.*
import org.junit.Test

class KeyboardGesturesTest {
    @Test fun shiftIsOneShotOrLockedWithin300ms() {
        val shift = ShiftState()
        shift.tap(100, false)
        assertTrue(shift.upper(false))
        shift.consume()
        assertFalse(shift.upper(false))
        shift.tap(200, false)
        shift.tap(500, false)
        shift.consume()
        assertTrue(shift.locked)
        shift.tap(600, true)
        assertFalse(shift.upper(true))
        shift.consume()
        shift.tap(700, false)
        shift.tap(1001, false)
        assertFalse(shift.locked)
    }

    @Test fun spaceRequiresSamePositionTimeAndContext() {
        val pending = SpaceTap(100, 5)
        assertTrue(pending.matches(400, 5, "word "))
        assertFalse(pending.matches(401, 5, "word "))
        assertFalse(pending.matches(200, 6, "word "))
        for (text in listOf("a@b ", "https://a ", "a.com ", "好。 ", "Hi! ", " ", "word")) {
            assertFalse(text, pending.matches(200, 5, text))
        }
    }

    @Test fun capitalsNeedSentenceBoundary() {
        for (text in listOf("", "Hi! ", "hello.  ", "好。", "hi\n")) assertTrue(text, sentenceStart(text))
        for (text in listOf("hi ", "a@b. ", "www.site. ", "https://host. ")) assertFalse(text, sentenceStart(text))
    }

    @Test fun trackpadKeepsRemainderAndRepeatAccelerates() {
        val pad = Trackpad(50f, 10f)
        assertEquals(-2, pad.move(21f))
        assertEquals(0, pad.move(32f))
        assertEquals(2, pad.move(51f))
        assertEquals(400L, HOLD_MS)
        assertTrue(repeatDelay(0) > repeatDelay(8))
        assertTrue(repeatDelay(8) > repeatDelay(25))
        assertTrue(repeatDelay(10000) >= 30)
    }

    @Test fun temporaryDigitsBypassNineKeyComposition() {
        assertTrue(slideTarget(KeyAction.Layer, Key("1"))!!.literal)
        assertFalse(KeyboardLayout.rows(true, InputScheme.NineKey, KeyLayer.Letters)[0][0].literal)
    }

    @Test fun slideRejectsOutsideAndNonText() {
        assertNull(slideTarget(KeyAction.Shift, null))
        assertNull(slideTarget(KeyAction.Shift, Key(".")))
        assertNull(slideTarget(KeyAction.Layer, Key("空格", KeyAction.Space)))
        assertEquals("A", slideTarget(KeyAction.Shift, Key("a"))?.value)
        assertEquals("!", slideTarget(KeyAction.Layer, Key("!"))?.value)
    }

    @Test fun keyPreviewDoesNotAddSlideSelection() {
        // 气泡只是旁观：普通键之间滑动仍然不产生新的选择目标。
        assertNull(slideTarget(KeyAction.Text, Key("a")))
        assertNull(slideTarget(KeyAction.Backspace, Key("a")))
        assertNull(slideTarget(KeyAction.Space, Key("a")))
    }
}
