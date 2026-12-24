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

    /** Mirrors how the core treats `;`: a double pinyin key after an unpaired one, otherwise the trigger. */
    private class AuxiliaryEngine(private val semicolonIsPinyin: Boolean = false) {
        var raw = ""
        var code = ""
        var active = false
        val events = mutableListOf<InputEvent>()

        private fun unpaired() = raw.substringAfterLast('\'').length % 2 == 1

        fun process(event: InputEvent): InputFrame {
            events.add(event)
            val key = event.argument.toChar()
            when {
                event.kind == EventKind.Backspace -> when {
                    !active -> raw = raw.dropLast(1)
                    code.isEmpty() -> active = false
                    else -> code = code.dropLast(1)
                }
                event.kind != EventKind.Char -> error("unexpected event $event")
                key == ';' && !active && semicolonIsPinyin && unpaired() -> raw += key
                key == ';' && !active -> active = raw.isNotEmpty() && !unpaired()
                key == ';' -> Unit
                active -> code += key
                else -> raw = (raw + key).take(48)
            }
            return frame()
        }

        fun frame() = InputFrame(1, 1, raw, raw, raw, null, emptyArray(), emptyArray(), 0, false, raw.isNotEmpty(),
            auxiliaryActive = active, auxiliaryCode = code,
            acceptsTrigger = active || raw.isNotEmpty() && (!unpaired() || semicolonIsPinyin))
    }

    private fun typed(text: String, engine: AuxiliaryEngine, semicolonIsPinyin: Boolean = false): Spelling {
        val spelling = Spelling()
        spelling.semicolonIsPinyin = semicolonIsPinyin
        for (c in text) spelling.edit(char(c), engine::process)
        engine.events.clear()
        return spelling
    }

    private fun char(c: Char) = InputEvent(EventKind.Char, c.code)

    @Test fun triggerInsidePinyinMovesToTheEndInsteadOfReplayingTheSuffix() {
        val engine = AuxiliaryEngine()
        val spelling = typed("nihk", engine)
        spelling.move(engine.frame(), -2) { true }
        val next = spelling.edit(char(';'), engine::process)!!
        assertEquals(listOf(char(';')), engine.events)
        assertEquals("nihk", next.rawInput)
        assertEquals("", next.auxiliaryCode)
        assertTrue(next.auxiliaryActive)
        var restored = -1
        spelling.restore(next) { restored = it; true }
        assertEquals(-1, restored)
    }

    @Test fun semicolonPinyinKeyIsStillInsertedAtTheCursor() {
        val engine = AuxiliaryEngine(semicolonIsPinyin = true)
        val spelling = typed("mni", engine, semicolonIsPinyin = true)
        spelling.move(engine.frame(), -2) { true }
        val next = spelling.edit(char(';'), engine::process)!!
        assertEquals("m;ni", next.rawInput)
        assertFalse(next.auxiliaryActive)
        var restored = -1
        spelling.restore(next) { restored = it; true }
        assertEquals(2, restored)
        var dragged = -1
        spelling.move(next, -1) { dragged = it; true }
        assertEquals("a syllable with `;` stays editable", 1, dragged)
    }

    /** The core takes `;` only as a second key, so an edit that strands one cannot be replayed. */
    private fun assertRefused(keys: String, cursor: Int, event: InputEvent) {
        val engine = AuxiliaryEngine(semicolonIsPinyin = true)
        val spelling = typed(keys, engine, semicolonIsPinyin = true)
        spelling.move(engine.frame(), cursor - keys.length) { true }
        assertNull(spelling.edit(event, engine::process))
        assertEquals("the core must not be touched", emptyList<InputEvent>(), engine.events)
        assertEquals(keys, engine.raw)
        var restored = -1
        spelling.restore(engine.frame()) { restored = it; true }
        assertEquals("the cursor stays", cursor, restored)
    }

    @Test fun insertionThatStrandsASemicolonIsRefused() = assertRefused("nim;ab", 2, char('h'))

    @Test fun backspaceThatStrandsASemicolonIsRefused() = assertRefused("nim;", 2, InputEvent(EventKind.Backspace))

    @Test fun separatorThatSplitsASemicolonPairIsRefused() = assertRefused("nim;", 3, char('\''))

    @Test fun removingASeparatorThatStrandsASemicolonIsRefused() =
        assertRefused("n'm;", 2, InputEvent(EventKind.Backspace))

    @Test fun editAfterTheSeparatorThatStrandsASemicolonIsRefused() {
        assertRefused("ni'm;", 3, char('h'))
        assertRefused("ni'm;", 4, InputEvent(EventKind.Backspace))
    }

    @Test fun editKeepingEverySemicolonPairedProceeds() {
        fun edited(keys: String, cursor: Int, event: InputEvent): String {
            val engine = AuxiliaryEngine(semicolonIsPinyin = true)
            val spelling = typed(keys, engine, semicolonIsPinyin = true)
            spelling.move(engine.frame(), cursor - keys.length) { true }
            val next = checkNotNull(spelling.edit(event, engine::process))
            assertFalse(next.auxiliaryActive)
            return next.rawInput
        }
        assertEquals("a separator before the pair", "ni'm;", edited("nim;", 2, char('\'')))
        assertEquals("an insertion before the separator", "nhi'm;", edited("ni'm;", 1, char('h')))
        assertEquals("a deletion before the separator", "n'm;", edited("ni'm;", 2, InputEvent(EventKind.Backspace)))
        assertEquals("no `;` after the cursor", "m;hni", edited("m;ni", 2, char('h')))
    }

    @Test fun typingContinuesAtTheEndAfterARefusedEdit() {
        val engine = AuxiliaryEngine(semicolonIsPinyin = true)
        val spelling = typed("nim;", engine, semicolonIsPinyin = true)
        spelling.move(engine.frame(), -2) { true }
        assertNull(spelling.edit(char('h'), engine::process))
        spelling.move(engine.frame(), 2) { true }
        assertEquals("nim;a", spelling.edit(char('a'), engine::process)?.rawInput)
        assertEquals(listOf(char('a')), engine.events)
    }

    @Test fun auxiliarySegmentNeitherMovesTheCursorNorReplays() {
        val engine = AuxiliaryEngine()
        val spelling = typed("nihk;a", engine)
        var moved = false
        spelling.move(engine.frame(), -1) { moved = true; true }
        assertFalse(moved)
        spelling.edit(char('b'), engine::process)
        spelling.edit(InputEvent(EventKind.Backspace), engine::process)
        assertEquals(listOf(char('b'), InputEvent(EventKind.Backspace)), engine.events)
        assertEquals("a", engine.code)
        assertEquals("nihk", engine.raw)
    }

    @Test fun triggerIsNotLimitedByTheCompositionLength() {
        val engine = AuxiliaryEngine()
        val spelling = typed("a".repeat(48), engine)
        spelling.move(engine.frame(), -1) { true }
        assertTrue(spelling.edit(char(';'), engine::process)!!.auxiliaryActive)
    }

    @Test fun semicolonPositionFollowsTheCoreAndTheScheme() {
        val quanpin = AuxiliaryEngine()
        val spelling = typed("n", quanpin)
        assertEquals(SemicolonKey.None, spelling.semicolonKey(null, auxiliaryChosen = false))
        assertEquals(SemicolonKey.Reserved, spelling.semicolonKey(null, auxiliaryChosen = true))
        assertEquals(SemicolonKey.Reserved, spelling.semicolonKey(quanpin.frame(), auxiliaryChosen = true))
        spelling.edit(char('i'), quanpin::process)
        assertEquals(SemicolonKey.Auxiliary, spelling.semicolonKey(quanpin.frame(), auxiliaryChosen = true))

        val engine = AuxiliaryEngine(semicolonIsPinyin = true)
        val double = typed("m", engine, semicolonIsPinyin = true)
        assertEquals(SemicolonKey.Reserved, double.semicolonKey(null, auxiliaryChosen = false))
        assertEquals(SemicolonKey.Pinyin, double.semicolonKey(engine.frame(), auxiliaryChosen = false))
        double.edit(char('c'), engine::process)
        assertEquals(SemicolonKey.Auxiliary, double.semicolonKey(engine.frame(), auxiliaryChosen = true))
        double.edit(char(';'), engine::process)
        assertEquals("inside the segment `;` is the trigger",
            SemicolonKey.Auxiliary, double.semicolonKey(engine.frame(), auxiliaryChosen = true))
    }

    @Test fun semicolonKeyIsOfferedAtACursorThatNeedsASecondKey() {
        val engine = AuxiliaryEngine(semicolonIsPinyin = true)
        val spelling = typed("mn", engine, semicolonIsPinyin = true)
        spelling.move(engine.frame(), -1) { true }
        assertEquals(SemicolonKey.Pinyin, spelling.semicolonKey(engine.frame(), auxiliaryChosen = false))
    }
}
