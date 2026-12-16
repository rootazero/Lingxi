package dev.lingxi.android

/** Only the editable suffix after the last candidate selection belongs to the caret. */
internal class Spelling {
    private val events = mutableListOf<InputEvent>()
    private var caret = 0

    fun move(frame: InputFrame, delta: Int, select: (Int) -> Boolean) {
        val next = (caret + delta).coerceIn(0, events.size)
        if (next != caret && select(offset(frame, next))) caret = next
    }

    fun restore(frame: InputFrame, select: (Int) -> Boolean) {
        if (caret < events.size && !select(offset(frame, caret))) caret = events.size
    }

    private fun offset(frame: InputFrame, index: Int): Int {
        val text = frame.displayPinyin.ifEmpty { frame.rawInput }
        var offset = text.length
        var remaining = events.size - index
        while (offset > 0 && remaining > 0) {
            if (text[--offset].isLetterOrDigit()) remaining--
        }
        return offset
    }

    // The mobile ABI edits at the end. Replay only the displaced suffix and
    // apply the final frame to the editor. Dragging never calls the engine.
    fun edit(event: InputEvent, process: (InputEvent) -> InputFrame): InputFrame? {
        val deleting = event.kind == EventKind.Backspace
        val typing = event.kind == EventKind.Char || event.kind == EventKind.Digit
        if (!typing && !deleting) {
            if (event.kind != EventKind.Page) reset()
            return process(event)
        }
        if (deleting && caret == 0 && events.isNotEmpty()) return null
        val suffix = events.drop(caret)
        repeat(suffix.size) { process(InputEvent(EventKind.Backspace)) }
        var next = process(event)
        if (typing) events.add(caret++, event)
        else if (caret > 0) events.removeAt(--caret)
        for (tail in suffix) {
            if (next.commit != null) break
            next = process(tail)
        }
        if (!next.active || next.commit != null) reset()
        return next
    }

    fun reset() {
        events.clear()
        caret = 0
    }
}
