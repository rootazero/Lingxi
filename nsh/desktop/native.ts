import type { DesktopStatus } from "lingxi-desktop/native";

export {
  CandidateTextMeasurement,
  contractVersion,
  createUserHost,
  DesktopHost,
  developmentDictionaryPaths,
  measureCandidateText,
} from "lingxi-desktop/native";

export type { DesktopStatus } from "lingxi-desktop/native";
export type CandidateOrientation = "horizontal" | "vertical";
export type DesktopKey = {
  key: string;
  text: string;
  shift: boolean;
  ctrl: boolean;
  alt: boolean;
};
export type CandidateItem = {
  text: string;
  keySpan: number;
  kind: number;
  source: number;
  flags: number;
};
export type PreeditItem = { text: string; kind: number };
export type DesktopSnapshot = {
  status: DesktopStatus;
  generation: number;
  preedit: PreeditItem[];
  displayPinyin: string;
  rawInput: string;
  candidates: CandidateItem[];
  windowStart: number;
  highlight: number;
  hasMore: boolean;
  commit: string;
  error: string;
};
export type DesktopSettings = {
  inputScheme: string;
  jianpinEnabled: boolean;
  fuzzyMask: number;
  pageSize: number;
  selectionThreshold: number;
  learningPaused: boolean;
  englishCandidatesEnabled: boolean;
  emojiCandidatesEnabled: boolean;
  candidateOrientation: string;
  candidateHorizontalWidth: number;
  showPinyinInCandidates: boolean;
};
export type SettingsResult = {
  settings: DesktopSettings;
  snapshot: DesktopSnapshot;
  persistenceError: string;
};
export type SupplementalSourceStatus = {
  available: boolean;
  enabled: boolean;
  path: string;
  error: string;
};
export type SupplementalSources = {
  english: SupplementalSourceStatus;
  emoji: SupplementalSourceStatus;
  pending: boolean;
  pendingMessage: string;
};
export type DesktopInfo = {
  dictionaryPath: string;
  entryCount: number;
  keyCount: number;
  hasLanguageModel: boolean;
  hasLearner: boolean;
  scheme: string;
  schemeCode: number;
};
export type InfoResult = {
  info: DesktopInfo;
  error: string;
};
