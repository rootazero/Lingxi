package dev.lingxi.android

import android.view.inputmethod.InputConnection

/** One adapter belongs to exactly one editor start. All offsets are UTF-16. */
internal class AndroidInputConnectionAdapter(
    private val connection: InputConnection,
    initialStart: Int,
    initialEnd: Int,
) {
    private var selectionStart = initialStart
    private var selectionEnd = initialEnd
    private var composingStart = -1
    private var composingEnd = -1
    private val pendingSelections = ArrayDeque<Pair<Int, Int>>()

    fun isBoundTo(other: InputConnection?): Boolean = connection === other

    fun compose(text: String): Boolean {
        val start = if (composingStart >= 0) composingStart else minOf(selectionStart, selectionEnd)
        if (start < 0 || !connection.setComposingText(text, 1)) return false
        composingStart = start
        composingEnd = start + text.length
        predictSelection(composingEnd)
        return true
    }

    fun commit(text: String): Boolean {
        val start = if (composingStart >= 0) composingStart else minOf(selectionStart, selectionEnd)
        if (!connection.commitText(text, 1)) return false
        clearComposition()
        if (start >= 0) predictSelection(start + text.length)
        return true
    }

    fun replaceCompositionWithEmpty(): Boolean {
        if (composingStart < 0) return true
        return commit("")
    }

    fun finish(): Boolean {
        if (composingStart < 0) return true
        clearComposition()
        return connection.finishComposingText()
    }

    fun deleteBackward(): Boolean {
        if (selectionStart >= 0 && selectionEnd >= 0 && selectionStart != selectionEnd) return commit("")
        return connection.deleteSurroundingTextInCodePoints(1, 0)
    }

    fun performAction(action: Int): Boolean = connection.performEditorAction(action)

    fun updateSelection(start: Int, end: Int, candidatesStart: Int, candidatesEnd: Int): Boolean {
        if (composingStart < 0) {
            selectionStart = start
            selectionEnd = end
            pendingSelections.clear()
            return true
        }
        if (start == composingEnd && end == composingEnd &&
            candidatesStart == composingStart && candidatesEnd == composingEnd) {
            pendingSelections.clear()
            return true
        }
        if (candidatesStart == composingStart && candidatesEnd == end && start == end &&
            pendingSelections.remove(start to end)) return true
        selectionStart = start
        selectionEnd = end
        return false
    }

    private fun predictSelection(position: Int) {
        selectionStart = position
        selectionEnd = position
        if (pendingSelections.size == 16) pendingSelections.removeFirst()
        pendingSelections.addLast(position to position)
    }

    private fun clearComposition() {
        composingStart = -1
        composingEnd = -1
        pendingSelections.clear()
    }
}
