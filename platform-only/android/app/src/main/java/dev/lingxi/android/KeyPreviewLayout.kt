package dev.lingxi.android

/** 键或者可用区域的矩形，单位是窗口像素。 */
internal data class KeyBounds(val left: Int, val top: Int, val right: Int, val bottom: Int)

/** 按键气泡的矩形。 */
internal data class PreviewRect(val left: Int, val top: Int, val right: Int, val bottom: Int)

/** 按键气泡的位置。 */
internal object KeyPreviewLayout {
    /**
     * 气泡画在键的上方并居中，横向夹紧到可用区域。
     * 上方没有空间或者气泡比可用区域还宽时返回 null，气泡永远不覆盖正在触摸的键。
     */
    fun place(
        key: KeyBounds,
        popupWidth: Int,
        popupHeight: Int,
        gap: Int,
        bounds: KeyBounds,
    ): PreviewRect? {
        if (popupWidth <= 0 || popupHeight <= 0) return null
        val area = bounds.right - bounds.left
        if (area <= 0 || popupWidth > area) return null
        val center = key.left + (key.right - key.left) / 2
        var left = center - popupWidth / 2
        if (left < bounds.left) left = bounds.left
        if (left + popupWidth > bounds.right) left = bounds.right - popupWidth
        val bottom = key.top - gap
        val top = bottom - popupHeight
        if (top < bounds.top) return null
        return PreviewRect(left, top, left + popupWidth, bottom)
    }
}
