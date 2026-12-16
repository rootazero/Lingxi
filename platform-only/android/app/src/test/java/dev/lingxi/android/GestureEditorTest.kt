package dev.lingxi.android

import android.view.inputmethod.InputConnection
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test

class GestureEditorTest {
    private val calls = mutableListOf<String>()
    private val connection = Proxy.newProxyInstance(InputConnection::class.java.classLoader,
        arrayOf(InputConnection::class.java)) { _, method, args ->
        calls += method.name + args.orEmpty().joinToString()
        when (method.name) {
            "getTextBeforeCursor" -> "a😀"
            else -> true
        }
    } as InputConnection

    @Test fun dragInsideCompositionOnlyMovesSelection() {
        val editor = AndroidInputConnectionAdapter(connection, 3, 3)
        editor.compose("pin")
        calls.clear()
        assertTrue(editor.moveComposition(1))
        assertEquals(listOf("setSelection4, 4"), calls)
        assertTrue(editor.updateSelection(6, 6, 3, 6))
        assertTrue(editor.updateSelection(4, 4, 3, 6))
        assertFalse(editor.updateSelection(2, 2, -1, -1))
    }

    @Test fun deleteAcknowledgementDiffersFromExternalSelection() {
        val editor = AndroidInputConnectionAdapter(connection, 3, 3)
        assertTrue(editor.deleteBackward())
        assertTrue(editor.updateSelection(1, 1, -1, -1))
        assertFalse(editor.updateSelection(0, 1, -1, -1))
    }

    @Test fun documentDragHonorsSurrogatePairs() {
        val editor = AndroidInputConnectionAdapter(connection, 3, 3)
        editor.moveDocument(-1)
        assertEquals("setSelection1, 1", calls.last())
    }

    @Test fun replacementRechecksLiveEditorAndUsesLanguage() {
        for ((chinese, expected) in listOf(true to "。", false to ". ")) {
            val editor = AndroidInputConnectionAdapter(connection, 4, 4) { 5 to "word " }
            editor.space(100, true, chinese)
            calls.clear()
            editor.space(400, true, chinese)
            assertTrue(calls.contains("deleteSurroundingText1, 0"))
            assertTrue(calls.contains("commitText$expected, 1"))
        }
        val stale = AndroidInputConnectionAdapter(connection, 4, 4) { 8 to "another " }
        calls.clear()
        stale.space(100, true, false)
        stale.space(150, true, false)
        assertFalse(calls.any { it.startsWith("delete") })
    }

    @Test fun candidateAndCursorChangesDisarmSpace() {
        val editor = AndroidInputConnectionAdapter(connection, 0, 0)
        editor.space(100, true, true)
        assertNotNull(editor.pendingSpace)
        editor.updateSelection(2, 2, -1, -1)
        assertNull(editor.pendingSpace)
        editor.space(200, true, true)
        editor.commit("候选")
        assertNull(editor.pendingSpace)
        editor.space(300, false, true)
        assertNull(editor.pendingSpace)
    }
}
