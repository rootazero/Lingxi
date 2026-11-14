import type { DesktopStatus } from "lingxi-desktop/native";

export {
  CandidateTextMeasurement,
  contractVersion,
  createUserHost,
  DesktopHost,
  developmentDictionaryPaths,
  measureCandidateText,
  OwnedWindowInput,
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
export type InputMode = "chinese" | "english";
export type InputPhase = "key_down" | "key_up" | "text" | "focus_lost";
export type WindowInput = {
  phase: InputPhase;
  logicalKey: string;
  decodedText: string;
  shift: boolean;
  ctrl: boolean;
  alt: boolean;
  meta: boolean;
  capsLock: boolean;
  altGr: boolean;
  repeat: boolean;
};
export type InputState = {
  mode: InputMode;
  punctuationMode: string;
};

export type DesktopSettings = {
  inputModeSwitchKey: string;
  chinesePunctuationMode: string;
  englishPunctuationMode: string;
  smartPunctuationEnabled: boolean;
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
