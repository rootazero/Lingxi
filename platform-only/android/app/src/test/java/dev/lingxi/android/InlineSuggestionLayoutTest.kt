package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InlineSuggestionLayoutTest {
    @Test fun sizesFollowTheAvailableAreaAndDensity() {
        val layout = InlineSuggestionLayoutCalculator.compute(availableWidth = 1080, rowHeight = 80, density = 3f)!!
        assertEquals(80, layout.height)
        assertTrue(layout.minWidth > 0)
        assertTrue(layout.maxWidth >= layout.minWidth)
        assertTrue(layout.maxWidth <= 1080)
        assertTrue(layout.maxCount in 1..5)
    }

    @Test fun narrowAreaKeepsOneSuggestion() {
        val layout = InlineSuggestionLayoutCalculator.compute(availableWidth = 200, rowHeight = 80, density = 3f)!!
        assertEquals(1, layout.maxCount)
        assertTrue(layout.maxWidth <= 200)
    }

    @Test fun unknownSpaceReturnsNothing() {
        assertNull(InlineSuggestionLayoutCalculator.compute(availableWidth = 0, rowHeight = 80, density = 3f))
        assertNull(InlineSuggestionLayoutCalculator.compute(availableWidth = 1080, rowHeight = 0, density = 3f))
        // 连一条建议都放不下时不能给出规格。
        assertNull(InlineSuggestionLayoutCalculator.compute(availableWidth = 100, rowHeight = 80, density = 3f))
    }
}
