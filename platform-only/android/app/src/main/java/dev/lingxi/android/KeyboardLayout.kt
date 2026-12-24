package dev.lingxi.android

internal enum class KeyAction { Text, Backspace, Space, Confirm, Escape, Language, Layer, Picker, Shift, Voice }
internal enum class KeyLayer { Letters, Numbers }
/** The 26-key `;` position: absent, kept empty so that other keys do not move, or shown for one of its meanings. */
internal enum class SemicolonKey { None, Reserved, Auxiliary, Pinyin }
internal data class Key(
    val label: String, val action: KeyAction = KeyAction.Text, val value: String = label, val literal: Boolean = false,
    val hidden: Boolean = false, val description: String = label,
)

internal object KeyboardLayout {
    fun rows(
        chinese: Boolean, scheme: InputScheme, layer: KeyLayer, shifted: Boolean = false, locked: Boolean = false,
        listening: Boolean = false, semicolon: SemicolonKey = SemicolonKey.None,
    ): List<List<Key>> {
        val nineKey = chinese && scheme == InputScheme.NineKey && layer == KeyLayer.Letters
        val main = when {
            layer == KeyLayer.Numbers -> listOf("1234567890", "@#$%&*+-=", "(),.!?/'\"")
                .map { row -> row.map { Key(it.toString()) } }
            nineKey -> listOf(
                listOf(Key("1 分隔", value = "1"), Key("2 ABC", value = "2"), Key("3 DEF", value = "3")),
                listOf(Key("4 GHI", value = "4"), Key("5 JKL", value = "5"), Key("6 MNO", value = "6")),
                listOf(Key("7 PQRS", value = "7"), Key("8 TUV", value = "8"), Key("9 WXYZ", value = "9")),
            )
            else -> listOf("qwertyuiop", "asdfghjkl", "zxcvbnm").mapIndexed { index, row ->
                val letters = row.map { Key(if (shifted && !chinese) it.uppercase() else it.toString()) }
                when {
                    index == 1 && chinese && semicolon != SemicolonKey.None -> letters + Key(
                        AUXILIARY_TRIGGER.toString(), hidden = semicolon == SemicolonKey.Reserved,
                        description = if (semicolon == SemicolonKey.Pinyin) "分号" else "辅助码",
                    )
                    index == 2 && !chinese -> listOf(Key(if (locked) "⇪" else if (shifted) "⬆" else "⇧", KeyAction.Shift)) + letters
                    else -> letters
                }
            }
        }
        val punctuation = if (chinese && layer == KeyLayer.Letters) "，" else ","
        return main + listOf(listOf(
            Key(if (layer == KeyLayer.Letters) "123" else "ABC", KeyAction.Layer),
            Key(if (chinese) "中" else "英", KeyAction.Language),
            Key("切换", KeyAction.Picker),
            Key(if (listening) "停止" else "语音", KeyAction.Voice),
            Key(punctuation),
            Key(if (chinese && layer == KeyLayer.Letters) "。" else "."),
            Key("空格", KeyAction.Space),
            Key("退格", KeyAction.Backspace),
            Key("清空", KeyAction.Escape),
            Key("确认", KeyAction.Confirm),
        ))
    }
}
