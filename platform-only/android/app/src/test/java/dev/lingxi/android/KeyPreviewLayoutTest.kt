package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KeyPreviewLayoutTest {
    private val key = KeyBounds(left = 100, top = 500, right = 200, bottom = 560)
    private val bounds = KeyBounds(left = 0, top = 0, right = 300, bottom = 600)

    @Test fun popupSitsAboveTheKeyCentered() {
        val rect = KeyPreviewLayout.place(key, popupWidth = 80, popupHeight = 40, gap = 4, bounds = bounds)!!
        assertEquals(110, rect.left)
        assertEquals(190, rect.right)
        assertEquals(456, rect.top)
        assertEquals(496, rect.bottom)
    }

    @Test fun popupNeverCoversTheTouchedKey() {
        val rect = KeyPreviewLayout.place(key, popupWidth = 80, popupHeight = 40, gap = 4, bounds = bounds)!!
        assertTrue(rect.bottom <= key.top)
    }

    @Test fun popupIsClampedToTheLeftEdge() {
        val edge = KeyBounds(left = 0, top = 500, right = 40, bottom = 560)
        val rect = KeyPreviewLayout.place(edge, popupWidth = 80, popupHeight = 40, gap = 4, bounds = bounds)!!
        assertEquals(0, rect.left)
        assertEquals(80, rect.right)
    }

    @Test fun popupIsClampedToTheRightEdge() {
        val edge = KeyBounds(left = 260, top = 500, right = 300, bottom = 560)
        val rect = KeyPreviewLayout.place(edge, popupWidth = 80, popupHeight = 40, gap = 4, bounds = bounds)!!
        assertEquals(220, rect.left)
        assertEquals(300, rect.right)
    }

    @Test fun noSpaceAboveHidesThePopup() {
        val top = KeyBounds(left = 100, top = 10, right = 200, bottom = 70)
        assertNull(KeyPreviewLayout.place(top, popupWidth = 80, popupHeight = 40, gap = 4, bounds = bounds))
    }

    @Test fun popupWiderThanTheAreaHidesThePopup() {
        assertNull(KeyPreviewLayout.place(key, popupWidth = 400, popupHeight = 40, gap = 4, bounds = bounds))
    }

    @Test fun emptyPopupHidesThePopup() {
        assertNull(KeyPreviewLayout.place(key, popupWidth = 0, popupHeight = 40, gap = 4, bounds = bounds))
        assertNull(KeyPreviewLayout.place(key, popupWidth = 80, popupHeight = 0, gap = 4, bounds = bounds))
    }
}
