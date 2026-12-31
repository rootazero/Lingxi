package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class KeyboardPaletteTest {
    private val neutrals = listOf(
        0xFF000000.toInt(), 0xFF3C4043.toInt(), 0xFF9AA0A6.toInt(), 0xFFFFFFFF.toInt(),
    )

    @Test fun contrastRatioMatchesKnownPairs() {
        assertEquals(21.0, contrastRatio(0xFF000000.toInt(), 0xFFFFFFFF.toInt()), 0.01)
        assertEquals(1.0, contrastRatio(0xFF123456.toInt(), 0xFF123456.toInt()), 0.001)
    }

    @Test fun legacyPalettesKeepCurrentColors() {
        val light = KeyboardPaletteResolver.legacy(dark = false)
        assertEquals(0xffe3e9f4.toInt(), light.background)
        assertEquals(0xffffffff.toInt(), light.keyBackground)
        assertEquals(0xff171b24.toInt(), light.keyText)
        assertEquals(0xff174781.toInt(), light.functionText)

        val dark = KeyboardPaletteResolver.legacy(dark = true)
        assertEquals(0xff292d36.toInt(), dark.background)
        assertEquals(0xff414650.toInt(), dark.keyBackground)
        assertEquals(0xfff3f4f7.toInt(), dark.keyText)
        assertEquals(0xffa8cbff.toInt(), dark.functionText)
    }

    @Test fun missingTonesFallBackToLegacy() {
        val tones = SystemTones(neutrals = listOf(0xFFFFFFFF.toInt()), accents = emptyList())
        assertEquals(KeyboardPaletteResolver.legacy(dark = false),
            KeyboardPaletteResolver.resolve(dark = false, highContrast = false, tones = tones))
        assertEquals(KeyboardPaletteResolver.legacy(dark = true),
            KeyboardPaletteResolver.resolve(dark = true, highContrast = false, tones = null))
    }

    @Test fun lightTonesAssignRolesByLuminance() {
        val tones = SystemTones(neutrals, accents = listOf(0xFF1A73E8.toInt(), 0xFF8AB4F8.toInt()))
        val palette = KeyboardPaletteResolver.resolve(dark = false, highContrast = false, tones = tones)
        assertEquals(0xFFFFFFFF.toInt(), palette.keyBackground)
        assertEquals(0xFF000000.toInt(), palette.keyText)
        assertEquals(0xFF9AA0A6.toInt(), palette.background)
        assertTrue(contrastRatio(palette.keyText, palette.keyBackground) >= 4.5)
        assertTrue(contrastRatio(palette.keyText, palette.background) >= 4.5)
        assertTrue(contrastRatio(palette.functionText, palette.keyBackground) >= 4.5)
    }

    @Test fun darkTonesAssignRolesByLuminance() {
        val tones = SystemTones(neutrals, accents = listOf(0xFF1A73E8.toInt(), 0xFF8AB4F8.toInt()))
        val palette = KeyboardPaletteResolver.resolve(dark = true, highContrast = false, tones = tones)
        assertEquals(0xFF000000.toInt(), palette.background)
        assertEquals(0xFF3C4043.toInt(), palette.keyBackground)
        assertEquals(0xFFFFFFFF.toInt(), palette.keyText)
        assertTrue(contrastRatio(palette.keyText, palette.keyBackground) >= 4.5)
        assertTrue(contrastRatio(palette.functionText, palette.keyBackground) >= 4.5)
    }

    @Test fun insufficientContrastFallsBackToLegacy() {
        // 强调色在键帽上读不出来时，整套配色回到原来的明暗色。
        val tones = SystemTones(neutrals, accents = listOf(0xFFEEEEEE.toInt()))
        assertEquals(KeyboardPaletteResolver.legacy(dark = false),
            KeyboardPaletteResolver.resolve(dark = false, highContrast = false, tones = tones))
    }

    @Test fun highContrastUsesSolidExtremes() {
        val tones = SystemTones(neutrals, accents = listOf(0xFF1A73E8.toInt()))
        val palette = KeyboardPaletteResolver.resolve(dark = false, highContrast = true, tones = tones)
        assertTrue(palette.highContrast)
        assertEquals(0xFFFFFFFF.toInt(), palette.background)
        assertEquals(0xFFFFFFFF.toInt(), palette.keyBackground)
        assertEquals(0xFF000000.toInt(), palette.keyText)
        assertEquals(0xFF000000.toInt(), palette.popupBackground)
        assertEquals(0xFFFFFFFF.toInt(), palette.popupText)
        assertEquals(21.0, contrastRatio(palette.keyText, palette.keyBackground), 0.01)
        assertTrue(contrastRatio(palette.popupText, palette.popupBackground) >= 4.5)
    }

    @Test fun popupKeepsItsOwnContrast() {
        val tones = SystemTones(neutrals, accents = listOf(0xFF1A73E8.toInt()))
        val light = KeyboardPaletteResolver.resolve(dark = false, highContrast = false, tones = tones)
        val dark = KeyboardPaletteResolver.resolve(dark = true, highContrast = false, tones = tones)
        assertTrue(contrastRatio(light.popupText, light.popupBackground) >= 4.5)
        assertTrue(contrastRatio(dark.popupText, dark.popupBackground) >= 4.5)
    }
}
