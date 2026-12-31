package dev.lingxi.android

import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Drawable

/**
 * 按键气泡的绘制。它只是覆盖层上的一个 Drawable，
 * 没有点击、焦点和朗读节点，也不会改写原来的事件返回值。
 */
internal class KeyPreviewDrawable : Drawable() {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val border = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG)
    private var label: String? = null
    private val area = RectF()

    fun show(
        label: String,
        left: Int,
        top: Int,
        right: Int,
        bottom: Int,
        background: Int,
        textColor: Int,
        borderColor: Int,
        textSize: Float,
        typeface: Typeface,
        borderWidth: Float,
    ) {
        this.label = label
        setBounds(left, top, right, bottom)
        area.set(bounds)
        fill.color = background
        fill.style = Paint.Style.FILL
        border.color = borderColor
        border.style = Paint.Style.STROKE
        border.strokeWidth = borderWidth
        text.color = textColor
        text.textSize = textSize
        text.typeface = typeface
        text.textAlign = Paint.Align.CENTER
        invalidateSelf()
    }

    fun clear() {
        label = null
        setBounds(0, 0, 0, 0)
        area.setEmpty()
    }

    override fun draw(canvas: Canvas) {
        val current = label ?: return
        val radius = area.height() / 3f
        canvas.drawRoundRect(area, radius, radius, fill)
        if (border.strokeWidth > 0f) canvas.drawRoundRect(area, radius, radius, border)
        val metrics = text.fontMetrics
        val baseline = area.centerY() - (metrics.ascent + metrics.descent) / 2f
        canvas.drawText(current, area.centerX(), baseline, text)
    }

    override fun setAlpha(alpha: Int) {
        fill.alpha = alpha
        border.alpha = alpha
        text.alpha = alpha
        invalidateSelf()
    }

    override fun setColorFilter(colorFilter: ColorFilter?) = Unit

    @Deprecated("Drawable 的透明度按半透明处理")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT

    override fun getIntrinsicWidth(): Int = area.width().toInt()

    override fun getIntrinsicHeight(): Int = area.height().toInt()
}
