package dev.lingxi.android

import android.graphics.Rect
import android.graphics.Typeface
import android.view.View
import android.view.ViewGroup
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
