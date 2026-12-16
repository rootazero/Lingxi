package dev.lingxi.android

import org.junit.Assert.*
import org.junit.Test

class SpellingTest {
    @Test fun fullCompositionCannotLoseItsLastKeyOnInsertion() {
        val spelling = Spelling()
        var raw = ""
        fun process(event: InputEvent): InputFrame {
            raw = if (event.kind == EventKind.Backspace) raw.dropLast(1) else (raw + event.argument.toChar()).take(48)
            return InputFrame(1, 1, raw, raw, raw, null, emptyArray(), emptyArray(), 0, false, raw.isNotEmpty())
        }
        val original = "a".repeat(47) + "b"
        val frame = original.map { spelling.edit(InputEvent(EventKind.Char, it.code), ::process)!! }.last()
        spelling.move(frame, -1) { true }
        spelling.edit(InputEvent(EventKind.Char, 'c'.code), ::process)
        assertEquals(original, raw)
    }

    @Test fun doublePinyinUsesRawPositionsWhileEditing() {
        val spelling = Spelling()
        val frame = InputFrame(1, 1, "hcde", "hcde", "haode", null, emptyArray(), emptyArray(), 0, false, true)
        spelling.edit(InputEvent(EventKind.Char, 'e'.code)) { frame }
        assertEquals("haode", spelling.marked(frame))
        var cursor = -1
        spelling.move(frame, -4) { cursor = it; true }
        assertEquals(0, cursor)
        assertEquals("hcde", spelling.marked(frame))
    }

    @Test fun partialChoiceRetainsEditableRawSuffix() {
        val spelling = Spelling()
        val frame = InputFrame(1, 1, "好de", "de", "de", null, emptyArray(), emptyArray(), 0, false, true)
        spelling.edit(InputEvent(EventKind.Select)) { frame }
        var cursor = -1
        spelling.move(frame, -2) { cursor = it; true }
        assertEquals(0, cursor)
    }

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
