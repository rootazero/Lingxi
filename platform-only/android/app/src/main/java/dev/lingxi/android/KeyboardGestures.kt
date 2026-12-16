package dev.lingxi.android

internal const val HOLD_MS = 400L
private const val DOUBLE_MS = 300L
internal fun repeatDelay(count: Int) = (135L - count * 6L).coerceAtLeast(35L)

internal class Trackpad(private var anchor: Float, private val step: Float) {
    fun move(x: Float): Int {
        val delta = ((x - anchor) / step).toInt()
        anchor += delta * step
        return delta
    }
}

internal fun slideTarget(action: KeyAction, key: Key?): Key? {
    if (key?.action != KeyAction.Text) return null
    return when (action) {
        KeyAction.Shift -> key.value.singleOrNull()?.takeIf { it.isLetter() }?.let { Key(it.uppercase()) }
        KeyAction.Layer -> key.copy(literal = true)
        else -> null
    }
}

internal class ShiftState {
    private var last: Long? = null
    private var override: Boolean? = null
    var locked = false
        private set

    fun upper(automatic: Boolean) = locked || (override ?: automatic)

    fun tap(now: Long, automatic: Boolean) {
        val double = last?.let { now - it in 0..DOUBLE_MS } == true
        override = !upper(automatic)
        last = if (locked || double) null else now
        locked = !locked && double
    }

    fun consume() {
        last = null
        override = null
    }
}

private const val TERMINAL = ".!?。！？…"
private fun String.address(): Boolean {
    val token = takeLastWhile { !it.isWhitespace() }
    return '@' in token || "://" in token || '.' in token.trimEnd('.')
}

internal fun sentenceStart(before: String): Boolean {
    val text = before.trimEnd(' ', '\t')
    return text.isEmpty() || text.last() == '\n' || (text.last() in TERMINAL && !text.address())
}

internal data class SpaceTap(val time: Long, val position: Int) {
    fun matches(now: Long, cursor: Int, before: String): Boolean {
        if (now - time !in 0..DOUBLE_MS || cursor != position || !before.endsWith(' ')) return false
        val text = before.dropLast(1)
        return text.isNotEmpty() && !text.last().isWhitespace() && text.last() !in TERMINAL && !text.address()
    }
}
