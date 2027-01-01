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

    @Test fun repeatedTextRejectedAtUnchangedCursor() {
        var document = ""
        var refuse = false
        var attempts = 0
        val target = Proxy.newProxyInstance(InputConnection::class.java.classLoader,
            arrayOf(InputConnection::class.java)) { _, method, args ->
            if (method.name == "commitText") {
                attempts++
                if (!refuse) document += args!![0]
            }
            true
        } as InputConnection
        val editor = AndroidInputConnectionAdapter(target, 0, 0) { document.length to document }
        assertEquals(SelectionWrite.Verified, editor.commitSelection("你", { true }) { true })
        refuse = true
        assertEquals(SelectionWrite.Unverified, editor.commitSelection("你", { true }) { true })
        assertEquals("你", document)
        assertEquals(2, attempts)
    }

    @Test fun selectionRequiresReadbackAndTheSameEditor() {
        var cursor: Pair<Int, String>? = 3 to "前🙂"
        val editor = AndroidInputConnectionAdapter(connection, 3, 3) { cursor }
        assertEquals(SelectionWrite.Rejected, editor.commitSelection("你", { false }) { true })
        assertTrue(calls.isEmpty())
        cursor = null
        assertEquals(SelectionWrite.Unverified, editor.commitSelection("你", { true }) { true })
        assertEquals(listOf("commitText你, 1"), calls)
    }

    @Test fun privacySwitchPreservesWriteWithoutReadingOrLearning() {
        var reads = 0
        val editor = AndroidInputConnectionAdapter(connection, 0, 0) { reads++; 0 to "" }
        val sameEditor = true
        val canLearn = false
        val write = editor.commitSelection("你", { sameEditor }) { canLearn }
        assertEquals(listOf("commitText你, 1"), calls)
        assertEquals(SelectionWrite.Unverified, write)
        assertEquals(0, reads)
    }

    @Test fun lostPermissionOrConnectionDuringWriteDoesNotReadBack() {
        for (loseConnection in listOf(false, true)) {
            var reads = 0
            var writes = 0
            val target = Proxy.newProxyInstance(InputConnection::class.java.classLoader,
                arrayOf(InputConnection::class.java)) { _, method, _ ->
                assertEquals("commitText", method.name)
                writes++
                true
            } as InputConnection
            val editor = AndroidInputConnectionAdapter(target, 0, 0) { reads++; 0 to "" }
            val write = editor.commitSelection("你", { !loseConnection || writes == 0 }) { loseConnection || writes == 0 }
            assertEquals(SelectionWrite.Unverified, write)
            assertEquals(1, reads)
            assertEquals(1, writes)
        }
    }

    @Test fun rejectedCommitNeverReadsBackOrRetries() {
        var reads = 0
        val target = Proxy.newProxyInstance(InputConnection::class.java.classLoader,
            arrayOf(InputConnection::class.java)) { _, method, _ -> calls += method.name; false } as InputConnection
        val editor = AndroidInputConnectionAdapter(target, 0, 0) { reads++; 0 to "" }
        assertEquals(SelectionWrite.Rejected, editor.commitSelection("你", { true }) { true })
        assertEquals(1, reads)
        assertEquals(listOf("commitText"), calls)
    }

    @Test fun expandedReadbackWindowDoesNotProveReplacementAtUnchangedCursor() {
        // Same document and absolute cursor, startOffset moves from 1 to 0.
        val snapshots = ArrayDeque(listOf(2 to "你", 2 to "前你"))
        val editor = AndroidInputConnectionAdapter(connection, 1, 1) { snapshots.removeFirst() }
        assertTrue(editor.compose("你"))
        calls.clear()
        assertEquals(SelectionWrite.Unverified, editor.commitSelection("你", { true }) { true })
        assertEquals(listOf("commitText你, 1"), calls)
    }

    @Test fun unchangedCursorCanProveReplacementInsideSharedReadbackRange() {
        val snapshots = ArrayDeque(listOf(2 to "前n", 2 to "你"))
        val editor = AndroidInputConnectionAdapter(connection, 1, 1) { snapshots.removeFirst() }
        assertTrue(editor.compose("n"))
        assertEquals(SelectionWrite.Verified, editor.commitSelection("你", { true }) { true })
    }

    @Test fun verifiedCommitReplacesPreeditAtUtf16Start() {
        val snapshots = ArrayDeque(listOf(5 to "前🙂ni", 4 to "前🙂你"))
        val editor = AndroidInputConnectionAdapter(connection, 3, 3) { snapshots.removeFirst() }
        assertTrue(editor.compose("ni"))
        assertEquals(SelectionWrite.Verified, editor.commitSelection("你", { true }) { true })
    }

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
