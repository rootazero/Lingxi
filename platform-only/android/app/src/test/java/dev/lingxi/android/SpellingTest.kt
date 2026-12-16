package dev.lingxi.android

import org.junit.Assert.*
import org.junit.Test

class SpellingTest {
    @Test fun dragDoesNotCommitAndEditingPreservesSuffix() {
        val spelling = Spelling()
        var raw = ""
        fun process(event: InputEvent): InputFrame {
            raw = when (event.kind) {
                EventKind.Char -> raw + event.argument.toChar()
                EventKind.Backspace -> raw.dropLast(1)
                else -> error("unexpected event $event")
            }
            return InputFrame(1, 1, raw, raw, raw, null, emptyArray(), emptyArray(), 0, false, raw.isNotEmpty())
        }
        fun type(c: Char) = spelling.edit(InputEvent(EventKind.Char, c.code), ::process)!!
        type('p')
        val frame = type('n')
        spelling.move(frame, -1) { it == 1 }
        assertEquals("pn", raw)
        assertEquals("pin", type('i').rawInput)
        spelling.edit(InputEvent(EventKind.Backspace), ::process)
        assertEquals("pn", raw)
    }
}
