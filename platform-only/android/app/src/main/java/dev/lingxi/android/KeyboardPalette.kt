package dev.lingxi.android

/**
 * 键盘配色。槽位对应设计稿里的键盘底、键帽、正文、功能键、候选和气泡。
 * 取值都是不透明的 ARGB 颜色。
 */
internal data class KeyboardPalette(
    /** 键盘底色。 */
    val background: Int,
    /** 键帽底色。 */
    val keyBackground: Int,
    /** 普通键上的文字。 */
    val keyText: Int,
    /** 功能键上的文字。 */
    val functionText: Int,
    /** 候选文字，也就是候选高亮色。 */
    val candidateText: Int,
    /** 候选条目的底色。 */
    val candidateBackground: Int,
    /** 按键气泡的底色。 */
    val popupBackground: Int,
    /** 按键气泡的文字。 */
    val popupText: Int,
    /** 按键气泡和选中态的边界。 */
    val popupBorder: Int,
    /** 是否处于高对比配色。 */
    val highContrast: Boolean,
)

/** 系统色调：中性色阶和强调色。 */
internal data class SystemTones(val neutrals: List<Int>, val accents: List<Int>)

/**
 * 配色解析。动态色不够用或者对比不足时回到原来的明暗色，
 * 高对比时改用清晰的实底和前景色。
 */
internal object KeyboardPaletteResolver {
    /** 普通文字的最低对比度。 */
    const val MIN_CONTRAST = 4.5

    private val LIGHT = KeyboardPalette(
        background = 0xffe3e9f4.toInt(),
        keyBackground = 0xffffffff.toInt(),
        keyText = 0xff171b24.toInt(),
        functionText = 0xff174781.toInt(),
        candidateText = 0xff174781.toInt(),
        candidateBackground = 0xffffffff.toInt(),
        popupBackground = 0xff414650.toInt(),
        popupText = 0xfff3f4f7.toInt(),
        popupBorder = 0xff171b24.toInt(),
        highContrast = false,
    )

    private val DARK = KeyboardPalette(
        background = 0xff292d36.toInt(),
        keyBackground = 0xff414650.toInt(),
        keyText = 0xfff3f4f7.toInt(),
        functionText = 0xffa8cbff.toInt(),
        candidateText = 0xffa8cbff.toInt(),
        candidateBackground = 0xff414650.toInt(),
        popupBackground = 0xfff3f4f7.toInt(),
        popupText = 0xff171b24.toInt(),
        popupBorder = 0xfff3f4f7.toInt(),
        highContrast = false,
    )

    /** 原来的明暗色，API 26–30 和动态色不可用时继续使用。 */
    fun legacy(dark: Boolean): KeyboardPalette = if (dark) DARK else LIGHT

    fun resolve(dark: Boolean, highContrast: Boolean, tones: SystemTones?): KeyboardPalette {
        val base = tones?.let { dynamic(dark, it) } ?: legacy(dark)
        return if (highContrast) highContrastPalette(dark, base) else base
    }

    /**
     * 按亮度分配槽位：浅色下最亮的中性色做键帽、次亮做键盘底、最暗做正文；
     * 深色下反过来。强调色取在键帽上对比最好的一个。
     */
    private fun dynamic(dark: Boolean, tones: SystemTones): KeyboardPalette {
        val neutrals = tones.neutrals.distinct().sortedBy { relativeLuminance(it) }
        if (neutrals.size < 3) return legacy(dark)
        val darkest = neutrals.first()
        val lightest = neutrals.last()
        val secondDarkest = neutrals[1]
        val secondLightest = neutrals[neutrals.size - 2]
        val background: Int
        val keyBackground: Int
        val keyText: Int
        val popupBackground: Int
        val popupText: Int
        val popupBorder: Int
        if (dark) {
            background = darkest
            keyBackground = secondDarkest
            keyText = lightest
            popupBackground = secondLightest
            popupText = darkest
            popupBorder = lightest
        } else {
            background = secondLightest
            keyBackground = lightest
            keyText = darkest
            popupBackground = secondDarkest
            popupText = lightest
            popupBorder = darkest
        }
        val accent = tones.accents.distinct()
            .maxByOrNull { contrastRatio(it, keyBackground) }
            ?.takeIf { contrastRatio(it, keyBackground) >= MIN_CONTRAST }
            ?: return legacy(dark)
        if (contrastRatio(keyText, keyBackground) < MIN_CONTRAST) return legacy(dark)
        if (contrastRatio(keyText, background) < MIN_CONTRAST) return legacy(dark)
        if (contrastRatio(popupText, popupBackground) < MIN_CONTRAST) return legacy(dark)
        return KeyboardPalette(
            background = background,
            keyBackground = keyBackground,
            keyText = keyText,
            functionText = accent,
            candidateText = accent,
            candidateBackground = keyBackground,
            popupBackground = popupBackground,
            popupText = popupText,
            popupBorder = popupBorder,
            highContrast = false,
        )
    }

    /** 高对比用实底和黑白前景，形状由气泡边界和键帽描边给出。 */
    private fun highContrastPalette(dark: Boolean, base: KeyboardPalette): KeyboardPalette {
        val extreme = if (dark) 0xff000000.toInt() else 0xffffffff.toInt()
        val opposite = if (dark) 0xffffffff.toInt() else 0xff000000.toInt()
        val accent = if (contrastRatio(base.functionText, extreme) >= MIN_CONTRAST) base.functionText else opposite
        return KeyboardPalette(
            background = extreme,
            keyBackground = extreme,
            keyText = opposite,
            functionText = accent,
            candidateText = opposite,
            candidateBackground = extreme,
            popupBackground = opposite,
            popupText = extreme,
            popupBorder = opposite,
            highContrast = true,
        )
    }
}

/** WCAG 相对亮度。 */
internal fun relativeLuminance(color: Int): Double {
    fun channel(value: Int): Double {
        val scaled = value / 255.0
        return if (scaled <= 0.03928) scaled / 12.92 else Math.pow((scaled + 0.055) / 1.055, 2.4)
    }
    val red = channel((color shr 16) and 0xff)
    val green = channel((color shr 8) and 0xff)
    val blue = channel(color and 0xff)
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue
}

/** WCAG 对比度。 */
internal fun contrastRatio(foreground: Int, background: Int): Double {
    val first = relativeLuminance(foreground)
    val second = relativeLuminance(background)
    val lighter = maxOf(first, second)
    val darker = minOf(first, second)
    return (lighter + 0.05) / (darker + 0.05)
}
