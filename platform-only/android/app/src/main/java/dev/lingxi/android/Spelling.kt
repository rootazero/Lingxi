package dev.lingxi.android

/** The engine owns spelling, including pin undo and partial candidate selection. */
internal class Spelling {
    private var raw = ""
    private var digits = false
    private var selectedKeys = 0
    private var caret: Int? = null

    private fun editable() = raw.isNotEmpty() && raw.all {
        it == '\'' || if (digits) it in '2'..'9' else it in 'a'..'z'
    }

    fun move(frame: InputFrame, delta: Int, select: (Int) -> Boolean) {
        if (frame.rawInput != raw || !editable()) return
        val current = caret ?: raw.length
        val next = (current + delta).coerceIn(0, raw.length)
        if (next != current && select(next)) caret = next
    }

    // Use raw keys during editing so each double-pinyin key has a distinct position.
    fun marked(frame: InputFrame) = if (caret != null) frame.rawInput else frame.displayPinyin.ifEmpty { frame.rawInput }

    fun restore(frame: InputFrame, select: (Int) -> Boolean) {
        val position = caret ?: return
        if (position < frame.rawInput.length && !select(position)) caret = null
    }

    private fun key(c: Char) = if (digits) InputEvent(EventKind.Digit, if (c == '\'') 1 else c.digitToInt())
        else InputEvent(EventKind.Char, c.code)

    fun edit(event: InputEvent, process: (InputEvent) -> InputFrame): InputFrame? {
        val deleting = event.kind == EventKind.Backspace
        val typing = event.kind == EventKind.Char || event.kind == EventKind.Digit
        val position = caret ?: raw.length
        val middle = position < raw.length && (typing || deleting) && editable()
        val next = if (middle) {
            if (deleting && position == 0 || typing && raw.length + selectedKeys >= 48) return null
            val suffix = raw.substring(position)
            repeat(suffix.length) { process(InputEvent(EventKind.Backspace)) }
            var result = process(event)
            val inserted = result.rawInput.length - position
            for (c in suffix) result = process(key(c))
            caret = (position + inserted).coerceIn(0, result.rawInput.length)
            result
        } else {
            if (event.kind != EventKind.Page) caret = null
            process(event)
        }
        if (!next.active || next.commit != null) reset()
        if (next.active) {
            if (event.kind == EventKind.Digit) digits = true
            if (event.kind == EventKind.Select || event.kind == EventKind.Space) {
                selectedKeys += (raw.length - next.rawInput.length).coerceAtLeast(0)
            } else if (deleting && next.rawInput.length > raw.length) {
                selectedKeys = (selectedKeys - (next.rawInput.length - raw.length)).coerceAtLeast(0)
            }
            raw = next.rawInput
        }
        return next
    }

    fun reset() {
        raw = ""
        digits = false
        selectedKeys = 0
        caret = null
    }
}
