import { expect, test } from "nsh/test";
import {
  activeTheme,
  candidateMetrics,
  darkTheme,
  lightTheme,
  semanticTokenNames,
  themeForScheme,
} from "./theme";
import type { SemanticCandidateTheme } from "./theme";

test("light and dark themes provide every semantic token", () => {
  for (const theme of [lightTheme, darkTheme] as const) {
    const typedTheme: SemanticCandidateTheme = theme;
    for (const token of semanticTokenNames) {
      expect(typedTheme[token].length).toBeGreaterThan(0);
      expect(typedTheme[token].startsWith("#")).toBe(true);
    }
  }
  expect(lightTheme.panelBackground).toBe("#F0F0F0");
  expect(lightTheme.divider).toBe("#E4E4E4");
  expect(darkTheme.panelBackground).not.toBe("#000000");
  expect(darkTheme.candidateText).not.toBe(darkTheme.panelBackground);
  expect(darkTheme.selectionText).not.toBe(darkTheme.selectionBackground);
});

test("themeForScheme selects dark only for dark and falls back to light", () => {
  expect(themeForScheme("dark")).toBe(darkTheme);
  expect(themeForScheme("light")).toBe(lightTheme);
  for (const scheme of ["system", "auto", "", undefined, null]) {
    expect(themeForScheme(scheme)).toBe(lightTheme);
  }
});

test("activeTheme returns a complete actual palette from NSH", () => {
  const theme = activeTheme();
  expect(theme === lightTheme || theme === darkTheme).toBe(true);
  for (const token of semanticTokenNames) {
    expect(theme[token]).toBe(
      (theme === darkTheme ? darkTheme : lightTheme)[token],
    );
  }
});

test("semantic palettes cover settings roles and meet contrast targets", () => {
  const luminance = (color: string) => [1, 3, 5].map((offset) => {
    const value = parseInt(color.slice(offset, offset + 2), 16) / 255;
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  }).reduce((sum, value, index) => sum + value * [0.2126, 0.7152, 0.0722][index], 0);
  const contrastRatio = (foreground: string, background: string) => {
    const a = luminance(foreground);
    const b = luminance(background);
    return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  };
  for (const theme of [lightTheme, darkTheme]) {
    for (const [foreground, background] of [
      [theme.candidateText, theme.panelBackground],
      [theme.candidateSecondaryText, theme.panelBackground],
      [theme.selectionText, theme.selectionBackground],
      [theme.settingsText, theme.settingsBackground],
      [theme.settingsSecondaryText, theme.settingsBackground],
      [theme.navigationSelectedText, theme.navigationSelectedBackground],
      [theme.statusText, theme.settingsBackground],
    ]) expect(contrastRatio(foreground, background) >= 4.5).toBe(true);
    for (const [foreground, background] of [
      [theme.navigationIndicator, theme.navigationSelectedBackground],
      [theme.focusRing, theme.settingsBackground],
      [theme.controlBorder, theme.settingsBackground],
      [theme.controlOnBackground, theme.settingsBackground],
      [theme.controlOffBackground, theme.settingsBackground],
      [theme.controlThumb, theme.controlOnBackground],
      [theme.controlThumb, theme.controlOffBackground],
    ]) expect(contrastRatio(foreground, background) >= 3).toBe(true);
  }
});

test("shared candidate metrics keep highlight independent of row height", () => {
  expect(candidateMetrics.candidateFontSize).toBe(16);
  expect(candidateMetrics.numberFontSize).toBe(8.5);
  expect(candidateMetrics.rowHeight).toBe(28);
  expect(candidateMetrics.pillHeight).toBe(24);
  expect(candidateMetrics.cornerRadius).toBe(9);
  expect(candidateMetrics.cellCornerRadius).toBe(5);
  expect(candidateMetrics.tailControlWidth).toBe(32);
  expect(candidateMetrics.contentInsets).toEqual({
    top: 0.5,
    bottom: 0.5,
    left: 6.5,
    right: 8,
  });
  expect(candidateMetrics.pillHeight).toBeLessThan(candidateMetrics.rowHeight);
});
