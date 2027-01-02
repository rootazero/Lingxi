package dev.lingxi.android

import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputConnection

private fun InputConnection.liveCursor(): Pair<Int, String>? {
    val snapshot = getExtractedText(ExtractedTextRequest().apply { hintMaxChars = 256 }, 0) ?: return null
    val text = snapshot.text ?: return null
    val end = snapshot.selectionStart
    if (snapshot.startOffset < 0 || end != snapshot.selectionEnd || end !in 0..text.length ||
        snapshot.startOffset > Int.MAX_VALUE - end) return null
    return (snapshot.startOffset + end) to text.subSequence(maxOf(0, end - 128), end).toString()
}

internal enum class SelectionWrite { Rejected, Unverified, Verified }

/** One adapter belongs to exactly one editor start. All offsets are UTF-16. */
internal class AndroidInputConnectionAdapter(
    private val connection: InputConnection,
    initialStart: Int,
    initialEnd: Int,
    private val liveCursor: () -> Pair<Int, String>? = connection::liveCursor,
) {
    private var selectionStart = initialStart
    private var selectionEnd = initialEnd
    private var composingStart = -1
    private var composingEnd = -1
    private val pendingSelections = ArrayDeque<Pair<Int, Int>>()

    var pendingSpace: SpaceTap? = null
        private set

    fun disarmSpace() { pendingSpace = null }

    fun sentenceBoundary(): Boolean = selectionStart >= 0 && selectionStart == selectionEnd &&
        connection.getTextBeforeCursor(128, 0)?.toString()?.let(::sentenceStart) == true

    fun space(now: Long, enabled: Boolean, chinese: Boolean) {
        val prior = pendingSpace
        disarmSpace()
        val eligible = enabled && selectionStart >= 0 && selectionStart == selectionEnd && composingStart < 0
        if (eligible && prior != null && prior.position == selectionStart) {
            connection.beginBatchEdit()
            try {
                // Require a fresh editor snapshot even when selection callbacks are delayed.
                val snapshot = liveCursor()
                if (snapshot != null && prior.matches(now, snapshot.first, snapshot.second) &&
                    connection.deleteSurroundingText(1, 0)) {
                    selectionStart--
                    selectionEnd--
                    if (!commit(if (chinese) "。" else ". ")) commit(" ")
                    return
                }
            } finally { connection.endBatchEdit() }
        }
        if (commit(" ") && eligible) pendingSpace = SpaceTap(now, selectionStart)
    }

    fun moveComposition(offset: Int): Boolean {
        if (composingStart < 0 || offset !in 0..(composingEnd - composingStart)) return false
        return moveTo(composingStart + offset)
    }

    fun moveDocument(delta: Int) {
        if (delta == 0 || composingStart >= 0 || minOf(selectionStart, selectionEnd) < 0) return
        if (selectionStart != selectionEnd) {
            moveTo(if (delta < 0) minOf(selectionStart, selectionEnd) else maxOf(selectionStart, selectionEnd))
            return
        }
        val count = kotlin.math.abs(delta).coerceAtMost(128)
        val segment = (if (delta < 0) connection.getTextBeforeCursor(count * 2, 0)
            else connection.getTextAfterCursor(count * 2, 0))?.toString() ?: return
        val steps = count.coerceAtMost(segment.codePointCount(0, segment.length))
        val from = if (delta < 0) segment.length else 0
        val distance = segment.offsetByCodePoints(from, if (delta < 0) -steps else steps) - from
        if (distance != 0) moveTo(selectionStart + distance)
    }

    private fun moveTo(position: Int): Boolean {
        disarmSpace()
        if (position < 0 || !connection.setSelection(position, position)) return false
        predictSelection(position)
        return true
    }

    fun isBoundTo(other: InputConnection?): Boolean = connection === other

    fun compose(text: String): Boolean {
        val start = if (composingStart >= 0) composingStart else minOf(selectionStart, selectionEnd)
        if (start < 0 || !connection.setComposingText(text, 1)) return false
        composingStart = start
        composingEnd = start + text.length
        predictSelection(composingEnd)
        return true
    }

    /** A true commitText can still leave the old document untouched. Never retry an unverified write. */
    fun commitSelection(text: String, current: () -> Boolean, canLearn: () -> Boolean): SelectionWrite {
        if (!current()) return SelectionWrite.Rejected
        val start = if (composingStart >= 0) composingStart else minOf(selectionStart, selectionEnd)
        val cursor = selectionStart
        val before = if (cursor == selectionEnd && canLearn()) cursorForReceipt() else null
        if (!current() || !commit(text)) return SelectionWrite.Rejected
        if (before == null || before.first != cursor || !current() || !canLearn()) return SelectionWrite.Unverified
        val after = cursorForReceipt() ?: return SelectionWrite.Unverified
        if (!current() || !canLearn() || start < 0 || text.isEmpty() || text.length > 128 ||
            start > Int.MAX_VALUE - text.length || after.first != start + text.length ||
            !after.second.endsWith(text)) {
            return SelectionWrite.Unverified
        }
        val replaced = cursor - start
        if (replaced !in 0..before.second.length) return SelectionWrite.Unverified
        // ExtractedText can change its startOffset without any edit. Compare only the
        // common prefix ending at the absolute replacement start, then the replaced range.
        val shared = minOf(before.second.length - replaced, after.second.length - text.length)
        if (!before.second.regionMatches(before.second.length - replaced - shared,
                after.second, after.second.length - text.length - shared, shared)) return SelectionWrite.Unverified
        if (cursor == after.first && before.second.endsWith(text)) return SelectionWrite.Unverified
        return SelectionWrite.Verified
    }

    private fun cursorForReceipt(): Pair<Int, String>? = try { liveCursor() } catch (_: RuntimeException) { null }

    fun commit(text: String): Boolean {
        disarmSpace()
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
        val before = connection.getTextBeforeCursor(2, 0)?.toString()
        if (!connection.deleteSurroundingTextInCodePoints(1, 0)) return false
        if (!before.isNullOrEmpty() && selectionStart > 0) {
            val width = Character.charCount(before.codePointBefore(before.length))
            predictSelection((selectionStart - width).coerceAtLeast(0))
        }
        return true
    }

    fun performAction(action: Int): Boolean = connection.performEditorAction(action)

    fun updateSelection(start: Int, end: Int, candidatesStart: Int, candidatesEnd: Int): Boolean {
        if (composingStart < 0) {
            if (start == selectionStart && end == selectionEnd) {
                pendingSelections.clear()
                return true
            }
            if (pendingSelections.remove(start to end)) return true
            disarmSpace()
            selectionStart = start
            selectionEnd = end
            pendingSelections.clear()
            return false
        }
        if (start == selectionStart && end == selectionEnd &&
            candidatesStart == composingStart && candidatesEnd == composingEnd) {
            pendingSelections.clear()
            return true
        }
        if (candidatesStart == composingStart && (candidatesEnd == end || candidatesEnd == composingEnd) && start == end &&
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
