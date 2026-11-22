import { colorScheme } from "nsh";
import { themeForScheme } from "../shared/theme";
import type { SemanticCandidateTheme } from "../shared/theme";

export { darkTheme, lightTheme, semanticTokenNames, themeForScheme } from "../shared/theme";
export type { SemanticCandidateTheme, SemanticTokenName } from "../shared/theme";

export function activeTheme(): SemanticCandidateTheme {
  return themeForScheme(colorScheme());
}

export const candidateMetrics = {
  candidateFontSize: 16,
  numberFontSize: 8.5,
  rowHeight: 28,
  pillHeight: 24,
  cornerRadius: 9,
  cellCornerRadius: 5,
  tailControlWidth: 32,
  contentInsets: { top: 0.5, bottom: 0.5, left: 6.5, right: 8 },
} as const;
