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

test("shared candidate metrics keep highlight independent of row height", () => {
  expect(candidateMetrics.candidateFontSize).toBe(16);
  expect(candidateMetrics.numberFontSize).toBe(8.5);
  expect(candidateMetrics.rowHeight).toBe(28);
  expect(candidateMetrics.pillHeight).toBe(24);
  expect(candidateMetrics.cornerRadius).toBe(14);
  expect(candidateMetrics.contentInsets).toEqual({
    top: 0.5,
    bottom: 0.5,
    left: 6.5,
    right: 8,
  });
  expect(candidateMetrics.pillHeight).toBeLessThan(candidateMetrics.rowHeight);
});
