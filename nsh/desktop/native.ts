import type { DesktopStatus } from "lingxi-desktop/native";
import {
  CandidateTextMeasurement,
  contractVersion,
  createUserHost,
  DesktopHost,
  developmentDictionaryPaths,
  LibraryDialog,
  measureCandidateText,
  OwnedWindowInput,
} from "lingxi-desktop/native";
import type { LibraryDialogOperation } from "lingxi-desktop/native";

export {
  CandidateTextMeasurement,
  contractVersion,
  createUserHost,
  DesktopHost,
  developmentDictionaryPaths,
  LibraryDialog,
  measureCandidateText,
  OwnedWindowInput,
};
export type { LibraryDialogOperation };

export type PreferencesInfo = { version: string; license: string; updateStatus: string };
export type PreferencesLocation = "file" | "directory";
export type PreferencesLocationResult = { opened: boolean; error: string };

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
  auxiliaryAnnotation?: string;
  keySpan: number;
  kind: number;
  source: number;
  flags: number;
};
export type PreeditItem = { text: string; kind: number };
export type UtilityToolbarAction = "open" | "search" | "previous" | "next" | "select" | "close";
export type UtilityToolbar = {
  kind: string;
  query: string;
  items: { token: string; label: string; text: string }[];
  hasMore: boolean;
  notice: string;
};
export type DesktopSnapshot = {
  status: DesktopStatus;
  generation: number;
  preedit: PreeditItem[];
  displayPinyin: string;
  rawInput: string;
  candidates: CandidateItem[];
  livePageSize?: number;
  windowStart: number;
  highlight: number;
  hasMore: boolean;
  utilityToolbar?: UtilityToolbar | null;
  auxiliaryCode?: string;
  auxiliaryActive?: boolean;
  auxiliaryAvailable?: boolean;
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

export type OutputSpan = {
  startUtf16: number;
  endUtf16: number;
  source: string;
  trusted: boolean;
  engineEpoch: number;
  generation?: number | null;
};
export type OutputSnapshot = {
  text: string;
  revision: number;
  digest: Uint8Array;
  utf16Len: number;
  canUndo: boolean;
  spans: OutputSpan[];
};
export type OutputProofStatus = {
  eligible: boolean;
  readback: string;
  revision: number;
  startUtf16: number;
  endUtf16: number;
  source: string;
};
export type PagingKeys = "both" | "minusEquals" | "brackets" | "arrowsOnly";

export type DesktopSettings = {
  inputModeSwitchKey: string;
  chinesePunctuationMode: string;
  englishPunctuationMode: string;
  smartPunctuationEnabled: boolean;
  inputScheme: string;
  jianpinEnabled: boolean;
  fuzzyMask: number;
  pageSize: number;
  pagingKeys?: PagingKeys | null;
  spacingHanLatin?: boolean | null;
  spacingHanDigit?: boolean | null;
  dateTimeCandidatesEnabled?: boolean | null;
  vShortcutsEnabled?: boolean | null;
  selectionThreshold: number;
  learningPaused: boolean;
  privacyMode?: boolean | null;
  auxiliary?: AuxiliarySettings | null;
  workbenchDisableAi?: boolean | null;
  workbenchDisableLearning?: boolean | null;
  workbenchDisableHistory?: boolean | null;
  workbenchHistory?: WorkbenchHistorySettings | null;
  voice?: VoicePreferences | null;
  englishCandidatesEnabled: boolean;
  emojiCandidatesEnabled: boolean;
  candidateOrientation: string;
  candidateHorizontalWidth: number;
  showPinyinInCandidates: boolean;
};
export type AiProvider = "local" | "cloud";
export type AiCloudConsent = {
  origin: string;
  target?: string | null;
  policyRevision: number;
  fieldScope: string;
  granted: boolean;
};
export type AiPreferences = {
  masterEnabled: boolean;
  l2Enabled: boolean;
  l3AutoConsent: boolean;
  provider: string;
  replacementSlots: number;
  localEndpoint: string;
  localModel: string;
  cloudEndpoint: string;
  cloudModel: string;
  responseSpeed: "fast" | "balanced" | "deep";
  hasCloudKey: boolean;
  cloudConsent?: AiCloudConsent | null;
};
export type AiSettingsDraft = Omit<AiPreferences, "provider"> & {
  provider: AiProvider;
  cloudKeyAction: "keep" | "replace" | "clear";
  cloudKey: string;
};
export type AiSettingsUpdate = Omit<AiSettingsDraft, "hasCloudKey" | "cloudConsent">;
export type CloudCheckResult = { autoFill?: boolean; models: string[]; message: string };
// A saved value with a nonempty error is persisted but still needs runtime application.
export type AiSettingsResult = {
  preferences: AiPreferences;
  saved: boolean;
  error: string;
};

export type OfflinePublicationStatus = "unavailable" | "published" | "failed";
export type SettingsResult = {
  settings: DesktopSettings;
  snapshot: DesktopSnapshot;
  persistenceError: string;
  offlinePublication?: OfflinePublicationStatus;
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

export type DictionaryRole = "base" | "extension" | "auxiliary";
export type AuxiliaryImportOptions = {
  rule: "none" | "firstLast" | "stroke";
};
export type AuxiliarySettings = {
  enabled: boolean;
  trigger: string;
  showAnnotations: boolean;
  keepEmpty: boolean;
};
export type DictionaryEntry = {
  id: string;
  role: DictionaryRole;
  displayName: string;
  path: string;
  byteLength: number;
  sha256: string;
  entryCount: number;
  keyCount: number;
  auxiliaryOptions?: AuxiliaryImportOptions | null;
  bundled: boolean;
  available: boolean;
  error?: string | null;
};
export type DictionaryLibrarySnapshot = {
  entries: DictionaryEntry[];
  effectiveBaseId: string;
  enabledExtensionIds: string[];
  effectiveAuxiliaryId?: string | null;
  /** The chosen table, also while it cannot be used. */
  selectedAuxiliaryId?: string | null;
  auxiliaryError?: string | null;
  /** Why enabled optional extensions are off; they stay enabled. */
  extensionErrors?: { id: string; message: string }[];
  pendingDesiredBaseId?: string | null;
  pendingEnabledExtensionIds: string[];
  pendingMessage?: string | null;
  libraryError?: string | null;
};
export type DictionaryOperationStatus = {
  applied: boolean;
  saved: boolean;
  cancelled: boolean;
  error?: string | null;
};
export type DictionaryOperationResult = DictionaryOperationStatus & {
  library: DictionaryLibrarySnapshot;
  snapshot: DesktopSnapshot;
  entry?: DictionaryEntry | null;
};
export type VoicePreferences = { enabled: boolean; overlayDismissMs: number; windowsPreviewKey?: string | null };
export type WorkbenchHistorySettings = { enabled: boolean; ttlDays: number; maxRecords: number; maxMib: number };
export type WorkbenchHistoryResult = { recordCount: number; byteCount: number; error: string };

type UsageCounts = { hanzi: number; chineseWords: number; englishWords: number; commits: number };
export type WorkbenchStatistics = {
  today: UsageCounts;
  recent7Days: UsageCounts;
  total: UsageCounts;
  activeDays: number;
  firstDay: number;
  seen: number;
  familiar: number;
  committed: number;
  used: number;
  newThisWeek: number;
  levels: { level: string; total: number; seen: number; familiar: number; committed: number }[];
  dataDirectory?: string | null;
  dataFiles?: number | null;
  dataBytes?: number | null;
};

export type LearningStatistics = {
  learningEnabled: boolean;
  statisticsClearPending: boolean;
  userWords: number;
  counts: number;
  ngrams: number;
  tick: number;
  droppedEntries: number;
  skippedLines: number;
  blockedFiles: number;
  corruptFiles: number;
};
export type LearningOperationStatus = {
  applied: boolean;
  error?: string | null;
};
export type LearningOperationResult = LearningOperationStatus & {
  statistics: LearningStatistics;
  snapshot: DesktopSnapshot;
};
export type LibraryDialogResult = {
  token: number;
  operation: LibraryDialogOperation;
  path: string;
  cancelled: boolean;
  error: string;
};

export type AiWord = { text: string; token: string; generation: number };
export type RewritePreview = { original: string; replacement: string; field: string; request: string };
export type AiState = {
  availability: string; cloudTarget: string; l2Status: string; l3Status: string; rewriteStatus: string;
  lookupAvailable?: boolean; lookupRequest: string; lookupOutcome: string;
  addedFirst?: boolean; promoted?: boolean; promotionIndex?: number | null; promotionToken?: string | null;
  markedIndices: number[]; words: AiWord[]; preview?: RewritePreview | null;
};
export const cloudScopes = {
  l2: "cloud-l2-v1:composition.keys,composition.candidates,context",
  l3: "cloud-l3-auto-v1:produced-sentence",
  rewrite: "cloud-rewrite-v1:produced-text",
} as const;


/** Native owns the final text; only the opaque ticket is accepted at confirmation. */
export type VoiceState = {
  session: string;
  generation: string;
  stage: string;
  language: string;
  availability: string;
  recording: boolean;
  partial: string;
  finalText: string;
  ticket: string;
  error: string;
};
