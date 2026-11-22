export const semanticTokenNames = [
  "panelBackground", "panelBorder", "divider", "candidateText", "candidateSecondaryText",
  "selectionBackground", "selectionText", "pageControlText", "errorText",
  "settingsBackground", "settingsText", "settingsSecondaryText", "navigationBackground",
  "navigationSelectedBackground", "navigationSelectedText", "navigationIndicator",
  "controlBorder", "focusRing", "statusText", "controlOnBackground", "controlOffBackground", "controlThumb",
] as const;

export type SemanticTokenName = (typeof semanticTokenNames)[number];
export type SemanticCandidateTheme = Readonly<Record<SemanticTokenName, string>>;

export const lightTheme: SemanticCandidateTheme = {
  panelBackground: "#F0F0F0",
  panelBorder: "#858585",
  divider: "#E4E4E4",
  candidateText: "#1D1D1F",
  candidateSecondaryText: "#666668",
  selectionBackground: "#0A64D8",
  selectionText: "#FFFFFF",
  pageControlText: "#555557",
  errorText: "#B3261E",
  settingsBackground: "#F7F7F7",
  settingsText: "#202020",
  settingsSecondaryText: "#606060",
  navigationBackground: "#EFEFEF",
  navigationSelectedBackground: "#E2EAF5",
  navigationSelectedText: "#202020",
  navigationIndicator: "#0A64D8",
  controlBorder: "#858585",
  focusRing: "#0A64D8",
  statusText: "#4A4A4A",
  controlOnBackground: "#0A64D8",
  controlOffBackground: "#737373",
  controlThumb: "#FFFFFF",
};

export const darkTheme: SemanticCandidateTheme = {
  panelBackground: "#242424",
  panelBorder: "#909090",
  divider: "#3D3D3D",
  candidateText: "#F2F2F2",
  candidateSecondaryText: "#BDBDBD",
  selectionBackground: "#075CB5",
  selectionText: "#FFFFFF",
  pageControlText: "#D0D0D0",
  errorText: "#FF8A83",
  settingsBackground: "#202020",
  settingsText: "#F2F2F2",
  settingsSecondaryText: "#BDBDBD",
  navigationBackground: "#282828",
  navigationSelectedBackground: "#303945",
  navigationSelectedText: "#F2F2F2",
  navigationIndicator: "#78B5FF",
  controlBorder: "#909090",
  focusRing: "#78B5FF",
  statusText: "#C6C6C6",
  controlOnBackground: "#2476D2",
  controlOffBackground: "#737373",
  controlThumb: "#FFFFFF",
};

export function themeForScheme(scheme: string | null | undefined): SemanticCandidateTheme {
  return scheme === "dark" ? darkTheme : lightTheme;
}
