import { colorScheme } from "nsh";

export const semanticTokenNames = [
  "panelBackground",
  "panelBorder",
  "divider",
  "candidateText",
  "candidateSecondaryText",
  "selectionBackground",
  "selectionText",
  "pageControlText",
  "errorText",
] as const;

export type SemanticTokenName = (typeof semanticTokenNames)[number];
export type SemanticCandidateTheme = Readonly<
  Record<SemanticTokenName, string>
>;

export const lightTheme: SemanticCandidateTheme = {
  panelBackground: "#F0F0F0",
  panelBorder: "#C8C8C8",
  divider: "#E4E4E4",
  candidateText: "#1D1D1F",
  candidateSecondaryText: "#666668",
  selectionBackground: "#0A64D8",
  selectionText: "#FFFFFF",
  pageControlText: "#555557",
  errorText: "#B3261E",
};

export const darkTheme: SemanticCandidateTheme = {
  panelBackground: "#242424",
  panelBorder: "#505050",
  divider: "#3D3D3D",
  candidateText: "#F2F2F2",
  candidateSecondaryText: "#BDBDBD",
  selectionBackground: "#0A84FF",
  selectionText: "#FFFFFF",
  pageControlText: "#D0D0D0",
  errorText: "#FF6961",
};

export function themeForScheme(
  scheme: string | null | undefined,
): SemanticCandidateTheme {
  return scheme === "dark" ? darkTheme : lightTheme;
}

export function activeTheme(): SemanticCandidateTheme {
  return themeForScheme(colorScheme());
}

export const candidateMetrics = {
  candidateFontSize: 16,
  numberFontSize: 8.5,
  rowHeight: 28,
  pillHeight: 24,
  cornerRadius: 14,
  contentInsets: { top: 0.5, bottom: 0.5, left: 6.5, right: 8 },
} as const;
