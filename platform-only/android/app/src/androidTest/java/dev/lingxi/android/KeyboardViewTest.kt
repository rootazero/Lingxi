package dev.lingxi.android

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.graphics.Typeface
import android.os.Build
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class KeyboardViewTest {
    private fun View.labels(): List<TextView> = when (this) {
        is TextView -> listOf(this)
        is ViewGroup -> (0 until childCount).flatMap { getChildAt(it).labels() }
        else -> emptyList()
    }

    private fun withKeyboard(test: (KeyboardView) -> Unit) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            test(KeyboardView(instrumentation.targetContext, { _, _ -> }, {}, { _, _, _, _ -> }, {}, {}, {}))
        }
    }

    @Test fun inlineRowIsMountedOnlyOnSupportedVersions() = withKeyboard { keyboard ->
        val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        val rows = (0 until keyboard.childCount).count { keyboard.getChildAt(it) is HorizontalScrollView }
        assertEquals(if (supported) 3 else 2, rows)
        keyboard.clearInlineSuggestions()
        assertEquals(supported, keyboard.inlineArea().height > 0)
    }

    @Test fun highContrastOutlineSurvivesLayerRebuild() = withKeyboard { keyboard ->
        keyboard.render(1, null, listOf(listOf(Key("a"))), null)
        val palette = KeyboardPaletteResolver.resolve(false, true, null)
        KeyboardView::class.java.getDeclaredField("palette").apply { isAccessible = true }.set(keyboard, palette)
        keyboard.render(1, null, listOf(listOf(Key("1"), Key("2"))), null)
        val key = keyboard.labels().first { it.text == "1" }
        val bitmap = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
        key.background.setBounds(0, 0, 96, 96)
        key.background.draw(Canvas(bitmap))
        assertEquals(palette.keyBackground, bitmap.getPixel(48, 48))
        assertEquals(palette.popupBorder, bitmap.getPixel(0, 48))
    }

    @Test fun relayoutWhileHoldingAKeyClearsPreview() = withKeyboard { keyboard ->
        fun layout() {
            keyboard.measure(View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
            keyboard.layout(0, 0, keyboard.measuredWidth, keyboard.measuredHeight)
        }
        keyboard.render(1, null, listOf(listOf(Key("a")), listOf(Key("b"))), null, canPreview = true)
        layout()
        val key = keyboard.labels().first { it.text == "b" }
        val bounds = Rect()
        key.getDrawingRect(bounds)
        keyboard.offsetDescendantRectToMyCoords(key, bounds)
        val preview = KeyboardView::class.java.getDeclaredField("preview").apply { isAccessible = true }
            .get(keyboard) as KeyPreviewDrawable
        fun touch(action: Int) {
            val event = MotionEvent.obtain(0, 0, action, bounds.exactCenterX(), bounds.exactCenterY(), 0)
            try { keyboard.dispatchTouchEvent(event) } finally { event.recycle() }
        }
        touch(MotionEvent.ACTION_DOWN)
        try {
            assertFalse(preview.bounds.isEmpty)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) keyboard.addInlineSuggestion(View(key.context), 0)
            else keyboard.setPadding(10, 0, 0, 0)
            layout()
            assertTrue(preview.bounds.isEmpty)
        } finally {
            touch(MotionEvent.ACTION_CANCEL)
        }
    }

    @Test fun previewInvalidatesOnlyItsVisibleRectangle() {
        val preview = KeyPreviewDrawable()
        preview.show("n", 42, 21, 96, 90, -1, 0, 0, 22f, Typeface.DEFAULT, 1f)
        assertEquals(Rect(42, 21, 96, 90), preview.bounds)
        preview.clear()
        assertTrue(preview.bounds.isEmpty)
    }

    @Test fun firstPaletteAndRefreshPreserveCandidateAndKeyActions() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.runOnMainSync {
            val presses = mutableListOf<Key>()
            val selections = mutableListOf<CandidateToken>()
            val keyboard = KeyboardView(instrumentation.targetContext, { key, _ -> presses.add(key) },
                { selections.add(it) }, { _, _, _, _ -> }, {}, {}, {})
            val rows = listOf(listOf(Key("a")))
            val frame = InputFrame(8, 9, "ni", "ni", "ni", null, arrayOf("你", "尼"), emptyArray(), 0, false, true)
            keyboard.render(7, frame, rows, null)
            keyboard.refreshPalette()
            keyboard.render(7, frame, rows, null)
            val labels = keyboard.labels().associateBy { it.text.toString() }
            assertTrue(labels.getValue("a").performClick())
            assertEquals(listOf(Key("a")), presses)
            assertTrue(labels.getValue("尼").performClick())
            assertEquals(listOf(CandidateToken(7, 8, 9, 1, false)), selections)
            val candidate = labels.getValue("你")
            val normal = candidate.background.current
            candidate.isPressed = true
            assertNotSame(normal, candidate.background.current)
            candidate.isPressed = false
            assertSame(normal, candidate.background.current)
            candidate.isSelected = true
            assertNotSame(normal, candidate.background.current)
            keyboard.render(8, null, rows, null)
            assertFalse(keyboard.labels().any { it.text == "你" || it.text == "尼" })
        }
    }
}
