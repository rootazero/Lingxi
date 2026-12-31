package dev.lingxi.android

/** 内联建议条的尺寸，单位是像素。 */
internal data class InlineSuggestionLayout(
    /** 单条建议的最小宽度。 */
    val minWidth: Int,
    /** 单条建议的最大宽度。 */
    val maxWidth: Int,
    /** 建议条的高度。 */
    val height: Int,
    /** 一次最多显示几条。 */
    val maxCount: Int,
)

/** 内联建议条可用的区域，单位是像素。 */
internal data class InlineSuggestionArea(val width: Int, val height: Int)

/** 内联建议的尺寸计算。 */
internal object InlineSuggestionLayoutCalculator {
    private const val MIN_WIDTH_DP = 48
    private const val MAX_WIDTH_DP = 240
    private const val GAP_DP = 8
    private const val MAX_COUNT = 5

    /**
     * 用实际可用区域和密度算出建议的最小、最大像素尺寸和数量上限。
     * 区域太小或者还没测量出来时返回 null，调用方据此不给规格。
     */
    fun compute(availableWidth: Int, rowHeight: Int, density: Float): InlineSuggestionLayout? {
        if (availableWidth <= 0 || rowHeight <= 0 || density <= 0f) return null
        val minWidth = (MIN_WIDTH_DP * density).toInt()
        if (minWidth <= 0 || minWidth > availableWidth) return null
        val maxWidth = minOf((MAX_WIDTH_DP * density).toInt(), availableWidth)
        val gap = (GAP_DP * density).toInt()
        val count = (availableWidth / (minWidth + gap)).coerceIn(1, MAX_COUNT)
        return InlineSuggestionLayout(minWidth, maxWidth, rowHeight, count)
    }
}
