package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class AuxiliaryKeyboardTest {
    private fun rows(
        semicolon: SemicolonKey, chinese: Boolean = true, scheme: InputScheme = InputScheme.Quanpin,
        layer: KeyLayer = KeyLayer.Letters,
    ) = KeyboardLayout.rows(chinese, scheme, layer, semicolon = semicolon)

    private fun semicolons(rows: List<List<Key>>) = rows.flatten().filter { it.value == ";" }

    @Test fun semicolonPositionFollowsTheHomeRowAndNeverMovesOtherKeys() {
        val reserved = rows(SemicolonKey.Reserved)
        val auxiliary = rows(SemicolonKey.Auxiliary)
        val pinyin = rows(SemicolonKey.Pinyin)
        assertEquals("asdfghjkl;", reserved[1].joinToString("") { it.value })
        for (shown in listOf(auxiliary, pinyin)) {
            assertEquals(reserved.map { it.size }, shown.map { it.size })
            assertEquals(reserved.flatten().map { it.value }, shown.flatten().map { it.value })
        }
        assertEquals(listOf(true), semicolons(reserved).map { it.hidden })
        assertEquals(listOf(false), semicolons(auxiliary).map { it.hidden })
        assertEquals(listOf(false), semicolons(pinyin).map { it.hidden })
        assertTrue(semicolons(rows(SemicolonKey.None)).isEmpty())
    }

    @Test fun semicolonIsDescribedByWhatItDoesNow() {
        assertEquals(listOf("辅助码"), semicolons(rows(SemicolonKey.Auxiliary)).map { it.description })
        assertEquals(listOf("分号"), semicolons(rows(SemicolonKey.Pinyin)).map { it.description })
    }

    @Test fun semicolonOnlyExistsOnTheChinese26KeyLetters() {
        for (semicolon in SemicolonKey.entries) {
            assertTrue(semicolons(rows(semicolon, chinese = false)).isEmpty())
            assertTrue(semicolons(rows(semicolon, layer = KeyLayer.Numbers)).isEmpty())
            assertTrue(semicolons(rows(semicolon, scheme = InputScheme.NineKey)).isEmpty())
        }
    }

    private fun frame(active: Boolean = false, code: String = "", display: String = "ni", preedit: String = display) =
        InputFrame(1, 1, preedit, "ni", display, null, emptyArray(), emptyArray(), 0, false, true,
            auxiliaryActive = active, auxiliaryCode = code)

    @Test fun composingLineAppendsTheAuxiliarySegment() {
        assertEquals("ni", frame().composingEcho())
        assertEquals("ni;", frame(active = true).composingEcho())
        assertEquals("ni;qz", frame(active = true, code = "qz").composingEcho())
    }

    @Test fun onlyATypedCodeWithoutCandidatesMatchesNothing() {
        assertFalse(frame().auxiliaryMatchesNothing)
        assertFalse(frame(active = true).auxiliaryMatchesNothing)
        assertTrue(frame(active = true, code = "qz").auxiliaryMatchesNothing)
        assertFalse(frame(active = true, code = "qz").copy(candidates = arrayOf("你")).auxiliaryMatchesNothing)
    }

    @Test fun theEditorNeverReceivesTheAuxiliarySegment() {
        for (code in listOf("", "qz")) {
            // Both the code and the composing line carry the segment; neither may reach the editor.
            val echo = frame(active = true, code = code).composingEcho()
            assertEquals("ni", Spelling().marked(frame(active = true, code = code, preedit = echo)))
            assertEquals("ni", Spelling().marked(frame(active = true, code = code, display = "", preedit = echo)))
        }
    }

    @Test fun literalTextLeavesTheAuxiliarySegmentBeforeSettling() {
        assertEquals(listOf(InputEvent(EventKind.Space)), settleEvents(frame()))
        assertEquals(listOf(InputEvent(EventKind.Escape), InputEvent(EventKind.Space)),
            settleEvents(frame(active = true, code = "qz")))
    }

    private class Session : AutoCloseable {
        var closed = false
        override fun close() { closed = true }
    }

    @Test fun aSessionIsClosedWhenSettingItUpThrowsAnything() {
        for (failure in listOf(IllegalStateException(), OutOfMemoryError(), LinkageError())) {
            val session = Session()
            assertSame(failure, runCatching { session.closingOnFailure { throw failure } }.exceptionOrNull())
            assertTrue("$failure left the session open", session.closed)
        }
        val kept = Session()
        assertSame(kept, kept.closingOnFailure { })
        assertFalse(kept.closed)
    }

    @Test fun theReasonFollowsTheSettingsWhenNoSessionTakesATable() {
        val chosen = SettingsSnapshot(
            InputScheme.Quanpin, false, null, auxiliaryEnabled = true, auxiliaryTableId = "codes")
        assertEquals("cause", auxiliaryProblemWithoutSession(chosen, "cause"))
        assertEquals("尚未选择辅助码表",
            auxiliaryProblemWithoutSession(chosen.copy(auxiliaryTableId = ""), "cause"))
        assertNull(auxiliaryProblemWithoutSession(chosen.copy(auxiliaryEnabled = false), "cause"))
    }

    @Test fun onlyResourceIdsCountAsAChosenTable() {
        for (id in listOf("moqi", "builtin-strokes", "a.b_2")) assertEquals(id, auxiliaryTableId(id))
        for (id in listOf("", "-x", ".x", "../moqi", "a/b", "a b", "墨奇")) assertEquals(id, "", auxiliaryTableId(id))
    }

    @Test fun wordRuleComesFromTheTableMetadata() {
        assertEquals(1, auxiliaryRule("first_last"))
        assertEquals(2, auxiliaryRule("stroke"))
        assertEquals(0, auxiliaryRule(""))
    }
}
