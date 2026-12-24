package dev.lingxi.android

/** The engine owns spelling, including pin undo and partial candidate selection. */
internal class Spelling {
    private var raw = ""
    private var digits = false
    private var selectedKeys = 0
    private var caret: Int? = null
    private var auxiliary = false
    /** The double pinyin scheme types a final with `;`; a setting, so [reset] keeps it. */
    var semicolonIsPinyin = false

    private fun editable() = raw.isNotEmpty() && raw.all {
        it == '\'' || if (digits) it in '2'..'9' else it in 'a'..'z' || semicolonIsPinyin && it == AUXILIARY_TRIGGER
    }

    /** Whether `;` typed at [position] would be the second key of a double pinyin pair. */
    private fun pinyinSemicolon(keys: String, position: Int) =
        semicolonIsPinyin && keys.substring(0, position).substringAfterLast('\'').length % 2 == 1

    /**
     * What the `;` position offers now. The core is only asked about the end of the composition, so with the
     * cursor in the middle of double pinyin the parity of the keys before it decides. The position is kept
     * whenever a table is chosen, so that the row does not shift while the engine reloads.
     */
    fun semicolonKey(frame: InputFrame?, auxiliaryChosen: Boolean): SemicolonKey {
        val idle = if (auxiliaryChosen || semicolonIsPinyin) SemicolonKey.Reserved else SemicolonKey.None
        if (frame == null) return idle
        if (frame.auxiliaryActive) return SemicolonKey.Auxiliary
        val end = frame.rawInput.length
        val position = (caret ?: end).coerceAtMost(end)
        return when {
            pinyinSemicolon(frame.rawInput, position) ->
                if (position < end || frame.acceptsTrigger) SemicolonKey.Pinyin else idle
            // At the end `;` would complete a syllable, so it cannot start the auxiliary segment from here.
            pinyinSemicolon(frame.rawInput, end) -> idle
            frame.acceptsTrigger -> SemicolonKey.Auxiliary
            else -> idle
        }
    }

    fun move(frame: InputFrame, delta: Int, select: (Int) -> Boolean) {
        if (frame.auxiliaryActive || frame.rawInput != raw || !editable()) return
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
        // Replaying the keys after the trigger would turn them into auxiliary code; it goes to the end instead.
        val trigger = event.kind == EventKind.Char && event.argument == AUXILIARY_TRIGGER.code &&
            !pinyinSemicolon(raw, position)
        val middle = !auxiliary && !trigger && position < raw.length && (typing || deleting) && editable()
        val next = if (middle) {
            if (deleting && position == 0 || typing && raw.length + selectedKeys >= 48) return null
            val suffix = raw.substring(position)
            // The core takes `;` only as a second key. Refuse, before it sees anything, an edit that strands one.
            val head = if (deleting) raw.substring(0, position - 1)
                else raw.substring(0, position) + event.argument.toChar()
            val edited = head + suffix
            if (suffix.indices.any {
                    suffix[it] == AUXILIARY_TRIGGER && !pinyinSemicolon(edited, head.length + it)
                }) return null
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
            auxiliary = next.auxiliaryActive
        }
        return next
    }

    fun reset() {
        raw = ""
        digits = false
        selectedKeys = 0
        caret = null
        auxiliary = false
    }
}
