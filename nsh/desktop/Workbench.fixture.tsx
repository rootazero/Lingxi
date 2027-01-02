import { cleanup, host, keymap, mount, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { SettingsWindow } from "./SettingsWindow";
import { Workbench } from "./Workbench";
import { CandidateTextMeasurement, LibraryDialog, OwnedWindowInput, measureCandidateText } from "./native";
import { candidateMetrics } from "./theme";
import { CANDIDATE_CELL_RESERVED_WIDTH, HORIZONTAL_CELL_SPACING } from "./candidate/candidate-layout";
import type { WorkbenchHost } from "./workbenchController";
import type {
  VoiceState,
  DesktopSettings,
  DesktopSnapshot,
  AiPreferences,
  AiState,
  AiSettingsResult,
  AiSettingsUpdate,
  DictionaryLibrarySnapshot,
  DictionaryOperationResult,
  DictionaryRole,
  InputMode,
  InputState,
  LearningOperationResult,
  LearningStatistics,
  OutputProofStatus,
  OutputSnapshot,
  SupplementalSources,
  WindowInput,
} from "./native";

type FixtureLibraryDialogProps = {
  token: number;
  operation: "import" | "export";
  onResult: (event: { result: {
    token: number;
    operation: "import" | "export";
    path: string;
    cancelled: boolean;
    error: string;
  } }) => void;
};
const scheduledLibraryDialogKeys = new Set<string>();
function DelayedLibraryDialog(props: FixtureLibraryDialogProps) {
  const key = `${String(host.params.delayedLibraryDialogKey ?? "default")}:${props.token}:${props.operation}`;
  if (!scheduledLibraryDialogKeys.has(key)) {
    scheduledLibraryDialogKeys.add(key);
    setTimeout(() => {
      props.onResult({ result: {
      token: props.token,
      operation: props.operation,
      path: "stale-import.lx",
      cancelled: false,
      error: "",
    } });
    }, 1000);
  }
  return <Text>fixture-dialog-open</Text>;
}
const delayedLibraryDialog = DelayedLibraryDialog as unknown as typeof LibraryDialog;

type CaptureStatus = { session: number; available: boolean; error: string };
type CaptureInput = { session: number; input: WindowInput };
type ControlledCaptureProps = {
  windowId: string;
  active: boolean;
  session: number;
  onInput: (event: { input: CaptureInput }) => void;
  onStatus: (event: { status: CaptureStatus }) => void;
};

let failAutomatic: (() => void) | undefined;
const manualRequests = signal(0);
const acknowledgements = signal(0);
const textEvents = signal(0);
const promotedSelections = signal(0);
const followUps = signal(0);
let finishManual: (() => void) | undefined;
let poll: (() => void) | undefined;
if (host.params.controlLookup) {
  const schedule = globalThis.setTimeout;
  globalThis.setTimeout = ((callback: () => void, delay: number) => {
    if (delay !== 2000) return schedule(callback, delay);
    poll = callback;
    return 0;
  }) as typeof setTimeout;
}
let emitVoiceKey: (phase: "key_down" | "key_up") => void;
let controlledCaptureSession: number | null = null;
const observedCaptureSession = signal(-1);
const observedCaptureActive = signal(false);
const observedCaptureWindowId = signal("");
function ControlledCapture(props: ControlledCaptureProps) {
  observedCaptureWindowId.set(props.windowId);
  const previous = controlledCaptureSession;
  if (previous !== props.session) {
    if (previous !== null) {
      props.onInput({ input: { session: previous, input: {
        phase: "text", logicalKey: "", decodedText: "STALE", shift: false, ctrl: false,
        alt: false, meta: false, capsLock: false, altGr: false, repeat: false,
      } } });
      props.onStatus({ status: { session: previous, available: false, error: "stale_capture" } });
    }
    const unavailable = Array.isArray(host.params.unavailableCaptureSessions)
      && (host.params.unavailableCaptureSessions as unknown[]).includes(props.session);
    props.onStatus({ status: {
      session: props.session,
      available: !unavailable,
      error: unavailable ? (host.params.backgroundCapture ? "owned_window_not_foreground" : "fixture_capture_unavailable") : "",
    } });
    observedCaptureSession.set(props.session);
    observedCaptureActive.set(props.active);
    controlledCaptureSession = props.session;
  }
  if (host.params.controlVoiceKey === true) {
    const { session, onInput } = props;
    emitVoiceKey = phase => onInput({ input: { session, input: {
      phase, logicalKey: "F8", decodedText: "", shift: false, ctrl: false, alt: false,
      meta: false, capsLock: false, altGr: false, repeat: false,
    } } });
    // Inject the down transition without moving focus off the composition input.
    cleanup(keymap.bind("ctrl+shift+8", () => emitVoiceKey("key_down"), { when: "always" }));
    return <Button onPress={() => {}}><Text>fixture-other-control</Text></Button>;
  }
  if (host.params.injectLookup === true) {
    const emit = (phase: WindowInput["phase"], repeat = false, logicalKey = "Slash") => props.onInput({
      input: { session: props.session, input: { phase, logicalKey, decodedText: phase === "text" ? logicalKey : "",
        ctrl: phase !== "focus_lost" && phase !== "text" && logicalKey !== "Tab" && logicalKey !== "Unidentified" && !logicalKey.startsWith("Arrow"),
        shift: false, alt: false, meta: false, capsLock: false, altGr: false, repeat } },
    });
    const punctuation = (text: string) => {
      emit("key_down", false, "Unidentified");
      emit("text", false, text);
      emit("key_up", false, "Unidentified");
    };
    return <View>
      <Button accessibilityLabel="fixture-control-slash" onPress={() => emit("key_down")}><Text>fixture-control-slash</Text></Button>
      <If when={!!host.params.controlLookup}>
        <Button onPress={() => emit("key_down", true)}><Text>repeat</Text></Button>
        <Button onPress={() => emit("key_up")}><Text>release</Text></Button>
        <Button onPress={() => emit("key_down", false, "ControlLeft")}><Text>control</Text></Button>
        <Button onPress={() => emit("focus_lost", false, "")}><Text>blur</Text></Button>
        <Button onPress={() => failAutomatic?.()}><Text>fail-auto</Text></Button>
        <Button onPress={() => emit("key_down", false, "Tab")}><Text>next-word</Text></Button>
        <Button onPress={() => emit("key_down", false, "ArrowLeft")}><Text>previous-word</Text></Button>
        <Button onPress={() => emit("text", false, " ")}><Text>confirm-word</Text></Button>
        <If when={host.params.grid === true}>
          <Text>{`consumed ${acknowledgements()} text ${textEvents()} promoted ${promotedSelections()}`}</Text>
          <Button onPress={() => emit("text", false, "1")}><Text>digit1</Text></Button>
          <Button onPress={() => emit("text", false, "2")}><Text>digit2</Text></Button>
          <Button onPress={() => emit("text", true, "1")}><Text>repeat1</Text></Button>
          <Button onPress={() => emit("text", true, "9")}><Text>repeat9</Text></Button>
          <Button onPress={() => emit("text", true, " ")}><Text>repeatSpace</Text></Button>
          <Button onPress={() => emit("key_up", false, "Unidentified")}><Text>releaseOther</Text></Button>
          <Button onPress={() => emit("key_up", false, "1")}><Text>release1</Text></Button>
          <Button onPress={() => emit("key_up", false, "9")}><Text>release9</Text></Button>
          <Button onPress={() => emit("key_up", false, " ")}><Text>releaseSpace</Text></Button>
          <Button onPress={() => emit("text", false, "0")}><Text>digit0</Text></Button>
          <Button onPress={() => emit("text", false, "8")}><Text>digit8</Text></Button>
          <Button onPress={() => emit("text", false, "9")}><Text>digit9</Text></Button>
          <Button onPress={() => emit("key_down", false, "ArrowDown")}><Text>row-down</Text></Button>
          <Button onPress={() => emit("key_down", false, "ArrowUp")}><Text>row-up</Text></Button>
          <If when={!!host.params.navigationKeys}>
            <Button onPress={() => punctuation("[")}><Text>open-bracket</Text></Button>
            <Button onPress={() => punctuation("]")}><Text>close-bracket</Text></Button>
            <Button onPress={() => punctuation("=")}><Text>equals</Text></Button>
            <Button onPress={() => punctuation("-")}><Text>minus-key</Text></Button>
          </If>
        </If>
        <Text>{`manualRequests ${manualRequests()}`}</Text>
        <Text>{`follow-ups ${followUps()}`}</Text>
        <Button onPress={() => finishManual?.()}><Text>finish</Text></Button>
        <Button onPress={() => { fixtureAi.lookupOutcome = "unavailable"; fixtureAi.l2Status = "L2：请求中"; }}><Text>invalidate</Text></Button>
        <Button onPress={() => poll?.()}><Text>poll</Text></Button>
      </If>
    </View>;
  }
  return <View />;
}
const controlledCapture = ControlledCapture as unknown as typeof OwnedWindowInput;

const candidates = ["你好", "你号", "尼好", "尼号", "拟好", "泥蒿", "倪好", "妮好", "您", "逆差"].map((text) => ({
  text, keySpan: 2, kind: 0, source: 0, flags: 0,
}));
if (host.params.longGrid) {
  for (let i = 11; i <= 42; i++) candidates.push({ ...candidates[0], text: `完整候选文本第${i}项` });
}
const distinctPreedit = host.params.distinctPreedit === true;
const rawPreedit = host.params.rawPreedit === true;
let frame: DesktopSnapshot = {
  status: host.params.resourceError === true
    ? "resourceError"
    : host.params.configError === true ? "configError" : "ready",
  generation: 0,
  preedit: [{ text: distinctPreedit ? rawPreedit ? "raw-segments" : "pending-segments" : "nihao", kind: rawPreedit ? 2 : 1 }],
  displayPinyin: host.params.noPinyin === true ? "" : "ni hao",
  rawInput: distinctPreedit ? "raw-fallback" : "nihao",
  candidates: candidates.slice(0, 8),
  windowStart: 0,
  highlight: 0,
  hasMore: true,
  commit: "",
  error: host.params.resourceError === true
    ? "fixture resources unavailable"
    : host.params.configError === true ? "fixture config invalid" : "",
};
let sourceState: SupplementalSources = typeof host.params.supplementalSources === "object" && host.params.supplementalSources !== null
  ? host.params.supplementalSources as SupplementalSources
  : {
      english: { available: true, enabled: true, path: "english-words.tsv", error: "" },
      emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
      pending: false,
      pendingMessage: "",
    };
const defaultDictionaryLibrary: DictionaryLibrarySnapshot = {
  entries: [
    { id: "bundled-base", role: "base", displayName: "Bundled base", path: "fixture-base.lx", byteLength: 1024, sha256: "fixture-base-sha", entryCount: 10, keyCount: 2, bundled: true, available: true, error: null },
    { id: "bundled-domain", role: "extension", displayName: "Bundled domain", path: "fixture-domain.lx", byteLength: 512, sha256: "fixture-domain-sha", entryCount: 4, keyCount: 1, bundled: true, available: true, error: null },
  ],
  effectiveBaseId: "bundled-base",
  enabledExtensionIds: ["bundled-domain"],
  pendingDesiredBaseId: null,
  pendingEnabledExtensionIds: [],
  pendingMessage: null,
  libraryError: null,
};
const defaultLearningStatistics: LearningStatistics = {
  learningEnabled: true,
  statisticsClearPending: false,
  userWords: 3,
  counts: 8,
  ngrams: 2,
  tick: 4,
  droppedEntries: 0,
  skippedLines: 0,
  blockedFiles: 0,
  corruptFiles: 0,
};
let dictionaryLibraryState: DictionaryLibrarySnapshot = typeof host.params.dictionaryLibrary === "object" && host.params.dictionaryLibrary !== null
  ? host.params.dictionaryLibrary as DictionaryLibrarySnapshot
  : defaultDictionaryLibrary;
let learningStatisticsState: LearningStatistics = typeof host.params.learningStatistics === "object" && host.params.learningStatistics !== null
  ? host.params.learningStatistics as LearningStatistics
  : defaultLearningStatistics;
const defaultAiPreferences: AiPreferences = {
  masterEnabled: false,
  l2Enabled: false,
  l3AutoConsent: false,
  provider: "local",
  replacementSlots: 2,
  localEndpoint: "http://127.0.0.1:1234/v1/chat/completions",
  localModel: "local-model",
  cloudEndpoint: "https://api.example.com/v1/chat/completions",
  cloudModel: "cloud-model",
  responseSpeed: "fast",
  hasCloudKey: false,
  cloudConsent: null,
};
let aiPreferencesState: AiPreferences = typeof host.params.aiPreferences === "object" && host.params.aiPreferences !== null
  ? { ...defaultAiPreferences, ...host.params.aiPreferences as Partial<AiPreferences> }
  : defaultAiPreferences;
let persistCount = 0;
let applyCount = 0;
let reloadCount = 0;
const dictionaryImportCount = signal(0);
const dictionaryExportCount = signal(0);
const processKeyCount = signal(0);
const focusLostCount = signal(0);

function settingOverrides(name: string): Partial<DesktopSettings> {
  const value = host.params[name];
  return typeof value === "object" && value !== null ? value as Partial<DesktopSettings> : {};
}

function snapshotOverrides(name: string): Partial<DesktopSnapshot> {
  const value = host.params[name];
  return typeof value === "object" && value !== null ? value as Partial<DesktopSnapshot> : {};
}

let pendingCommit = "";
let outputText = "";
let outputRevision = 0;
let outputHistory: string[] = [];
let inputMode: InputMode = "chinese";

function fixtureInputKey(input: WindowInput) {
  if (input.phase === "text") return { key: input.decodedText === " " ? " " : "char", text: input.decodedText, shift: input.shift, ctrl: input.ctrl, alt: input.alt };
  const logical: Record<string, string> = {
    Enter: "Enter", Backspace: "Backspace", Escape: "Escape", Tab: "Tab",
    ArrowLeft: "ArrowLeft", ArrowRight: "ArrowRight", ArrowUp: "ArrowUp", ArrowDown: "ArrowDown",
    PageUp: "PageUp", PageDown: "PageDown", " ": " ",
  };
  const key = logical[input.logicalKey] ?? input.decodedText;
  return { key, text: input.decodedText, shift: input.shift, ctrl: input.ctrl, alt: input.alt };
}


function commitFrame(text: string): DesktopSnapshot {
  if (typeof host.params.dictionaryAfterCommit === "object" && host.params.dictionaryAfterCommit !== null) {
    dictionaryLibraryState = host.params.dictionaryAfterCommit as DictionaryLibrarySnapshot;
  }
  if (typeof host.params.learningAfterCommit === "object" && host.params.learningAfterCommit !== null) {
    learningStatisticsState = host.params.learningAfterCommit as LearningStatistics;
  }
  pendingCommit = text;
  outputHistory.push(outputText);
  outputText += text;
  outputRevision += 1;
  frame = {
    ...frame, generation: frame.generation + 1, preedit: [], displayPinyin: "",
    rawInput: "", candidates: [], windowStart: 0, highlight: 0, hasMore: false,
    commit: text, error: "",
  };
  return { ...frame };
}

const outputSnapshot = (): OutputSnapshot => ({
  text: outputText,
  revision: outputRevision,
  digest: new Uint8Array(32),
  utf16Len: outputText.length,
  canUndo: outputHistory.length > 0,
  spans: [],
});
const outputProof = (): OutputProofStatus => ({
  eligible: outputText.length > 0,
  readback: outputText,
  revision: outputRevision,
  startUtf16: 0,
  endUtf16: outputText.length,
  source: outputText.length > 0 ? "l1Candidate" : "",
});

let previewRevision = -1;
function fixtureCloudTarget(endpoint: string) {
  const [address, ...query] = endpoint.trim().split("?");
  let base = address.replace(/\/+$/, "");
  if (/^https?:\/\/[^/]+$/.test(base)) base += "/v1";
  if (!base.endsWith("/chat/completions")) base += "/chat/completions";
  return base + (query.length ? "?" + query.join("?") : "");
}
let fixtureAi: AiState = { lookupRequest: "", lookupOutcome: "", availability: "fixture AI 未联网", cloudTarget: fixtureCloudTarget(aiPreferencesState.cloudEndpoint), l2Status: "", l3Status: "", rewriteStatus: "", markedIndices: [], promoted: false, words: host.params.aiWords ? [{ text: "妮你", token: "42", generation: frame.generation }, ...(host.params.twoAiWords ? [{ text: "你妮", token: "43", generation: frame.generation }] : [])] : [], preview: null };
if (host.params.secondPrimary) {
  fixtureAi = { ...fixtureAi, markedIndices: [0, 1], promoted: true, promotionIndex: 1 };
}
if (host.params.addedFirst) {
  frame = { ...frame, candidates: [{ ...candidates[0], text: "新增" }, ...frame.candidates] };
  fixtureAi = { ...fixtureAi, markedIndices: [0], promoted: true, promotionIndex: 0, addedFirst: true };
}
const fixtureAiState = () => {
  if (fixtureAi.preview && previewRevision !== outputRevision) fixtureAi = { ...fixtureAi, preview: null, rewriteStatus: "预览已失效；请重新请求" };
  return { ...fixtureAi, promotionToken: fixtureAi.promoted ? "fixture-promotion" : null };
};
async function publishLookupWord() {
  await new Promise<void>(resolve => { finishManual = resolve; });
  fixtureAi.lookupOutcome = "displayed";
  if (host.params.controlLookup === "promotion-reuse") {
    fixtureAi.markedIndices = [1];
  } else {
    frame = { ...frame, candidates: [candidates[0]] };
    fixtureAi.words = [{ text: "妮你", token: "42", generation: frame.generation }];
  }
  return fixtureAiState();
}
const initialVoiceState = typeof host.params.initialVoiceState === "object" && host.params.initialVoiceState !== null
  ? host.params.initialVoiceState as Partial<VoiceState> : {};
let fixtureVoice: VoiceState = { session: "", generation: "0", stage: "idle", language: "fixture zh-CN", availability: "fixture：未使用麦克风", recording: false, partial: "", finalText: "", ticket: "", error: "", ...initialVoiceState };
let voiceRevision = 0;
let voiceResolve: ((state: VoiceState) => void) | null = null;
function voiceEvent(patch: Partial<VoiceState>) {
  fixtureVoice = { ...fixtureVoice, generation: String(Number(fixtureVoice.generation) + 1), ...patch };
  const resolve = voiceResolve;
  voiceResolve = null;
  resolve?.({ ...fixtureVoice });
  return { ...fixtureVoice };
}
function cancelFixtureVoice() {
  if (host.params.observeVoice === true) host.post("persist", { voiceOperation: "cancel" });
  return voiceEvent({ stage: "cancelled", recording: false, partial: "", finalText: "", ticket: "" });
}
function fixtureVoiceState() {
  if (fixtureVoice.session && voiceRevision !== outputRevision && fixtureVoice.stage !== "confirmed") cancelFixtureVoice();
  return { ...fixtureVoice };
}
// The optional-table bindings exist only for the tests that ask for them.
let strokesDownloaded = false;
let loadedRevision = 0;
const strokesUpdates = () => JSON.stringify({
  phase: "current", activeReleaseId: "2026.12.22.3", loadedRevision, policy: { automaticChecks: true, automaticInstall: false },
  optionalResources: [{
    id: "builtin-strokes", kind: "auxiliary", byteLength: 2048, phase: strokesDownloaded ? "installed" : "notDownloaded", removable: strokesDownloaded,
    message: null, name: "笔画", recordCount: 3, source: "fixture", downloadedBytes: 0, unavailableReason: null,
  }],
});
function auxiliaryResult(): DictionaryOperationResult {
  return { library: fakeHost.dictionaryLibrary(), snapshot: { ...frame }, entry: null, applied: true, saved: true, cancelled: false, error: null };
}
// The first download: nothing works until the check asked for by the test installs a release.
const firstInstallUpdates = () => JSON.stringify({
  phase: frame.status === "ready" ? "current" : "failed", activeReleaseId: frame.status === "ready" ? "2026.12.22.3" : null,
  loadedRevision: 0, policy: { automaticChecks: true, automaticInstall: false },
});
const firstInstallBindings: Partial<WorkbenchHost> = {
  dictionaryUpdates: firstInstallUpdates,
  dictionaryUpdateCommand: () => {
    frame = { ...frame, status: "ready", error: "" };
    return firstInstallUpdates();
  },
};
const auxiliaryBindings: Partial<WorkbenchHost> = {
  dictionaryUpdates: strokesUpdates,
  dictionaryLicense: (id: string) => `${id} 许可证全文`,
  dictionaryResourceCommand: (action: string, id: string) => {
    host.post("dictionaryResourceCommand", { action, id });
    strokesDownloaded = action === "download";
    loadedRevision += 1;
    const others = dictionaryLibraryState.entries.filter((entry) => entry.id !== `released-auxiliary-${id}`);
    dictionaryLibraryState = { ...dictionaryLibraryState, entries: !strokesDownloaded ? others : [...others, {
      id: `released-auxiliary-${id}`, role: "auxiliary", displayName: "笔画", path: "aux-strokes.tsv", byteLength: 2048,
      sha256: "sha", entryCount: 3, keyCount: 1, auxiliaryOptions: { rule: "stroke" }, bundled: true, available: true, error: null,
    }] };
    return strokesUpdates();
  },
  importAuxiliaryDictionary: () => auxiliaryResult(),
  selectAuxiliaryDictionary: (id: string) => {
    dictionaryLibraryState = { ...dictionaryLibraryState, selectedAuxiliaryId: id || null, effectiveAuxiliaryId: id || null };
    return auxiliaryResult();
  },
  removeAuxiliaryDictionary: () => auxiliaryResult(),
};

let resolveCloudCheck: (() => void) | undefined;
function applySourcesAfterKey() {
  if (typeof host.params.sourceAfterKey === "object" && host.params.sourceAfterKey !== null) {
    sourceState = host.params.sourceAfterKey as SupplementalSources;
  }
}

const openFixtureLocation = host.params.observeLocations === true ? (target: "file" | "directory") => {
    host.post("persist", { location: target });
    const missing = target === "file" && applyCount === 0;
    return { opened: !missing, error: missing ? "配置文件不存在" : "" };
  } : undefined;
const fakeHost: WorkbenchHost = {
  workbenchStatistics: () => {
    if (!host.params.zeroStatistics) return null;
    const empty = { hanzi: 0, chineseWords: 0, englishWords: 0, commits: 0 };
    return { today: empty, recent7Days: empty, total: empty, activeDays: 0, firstDay: 0,
      seen: 0, familiar: 0, committed: 0, used: 0, newThisWeek: 0, levels: [] };
  },
  openMicrophoneSettings: () => ({
    opened: false,
    error: "测试：Windows 麦克风设置不可用",
  }),
  voiceState: fixtureVoiceState,
  startVoice: () => {
    if (host.params.observeVoice === true) host.post("persist", { voiceOperation: "start" });
    voiceRevision = outputRevision;
    const error = typeof host.params.voiceError === "string" ? host.params.voiceError : "";
    fixtureVoice = { ...fixtureVoice, session: "fixture-voice:1", generation: "0", stage: error ? "failed" : "capturing", recording: !error, partial: error ? "" : "本地临时文本", finalText: "", ticket: "", error };
    return fixtureVoiceState();
  },
  finishVoice: () => {
    if (host.params.observeVoice === true) host.post("persist", { voiceOperation: "finish" });
    return voiceEvent({ stage: "completed", recording: false, partial: "", finalText: "本地最终文本", ticket: "fixture-voice:1:final" });
  },
  cancelVoice: cancelFixtureVoice,
  closeVoice: cancelFixtureVoice,
  nextVoiceEvent: () => new Promise<VoiceState>((resolve) => { voiceResolve = resolve; }),
  confirmVoice: (ticket) => {
    if (ticket && ticket === fixtureVoiceState().ticket) {
      outputHistory.push(outputText); outputText += fixtureVoice.finalText; outputRevision += 1;
      pendingCommit = fixtureVoice.finalText;
      return voiceEvent({ stage: "confirmed", finalText: "", ticket: "" });
    }
    return { ...fixtureVoice, error: "fixture stale ticket" };
  },
  aiState: fixtureAiState,
  setAiFirstRow: () => {},
  advanceAi: async () => {
    if (["word-reuse", "word-manual", "promotion-reuse"].includes(String(host.params.controlLookup))) {
      if (fixtureAi.lookupOutcome === "displayed") {
        followUps.set(followUps() + 1);
        fixtureAi.words = [];
        if (fixtureAi.markedIndices.length) {
          fixtureAi.markedIndices = [];
          frame = { ...frame, candidates: candidates.slice(0, 8) };
        }
        await new Promise<void>(resolve => { finishManual = resolve; });
      } else if (host.params.controlLookup !== "word-manual") return publishLookupWord();
      return fixtureAiState();
    }
    if (host.params.controlLookup === "reuse" && fixtureAi.lookupOutcome === "unchanged") {
      followUps.set(followUps() + 1);
      return fixtureAiState();
    }
    if (host.params.controlLookup === "reuse" || host.params.controlLookup === "replace") {
      await new Promise<void>(resolve => { finishManual = resolve; });
      fixtureAi.lookupOutcome = host.params.controlLookup === "replace" ? "unavailable" : "unchanged";
      fixtureAi.l2Status = host.params.controlLookup === "replace" ? "L2：请求中" : "没有新增";
    }
    if (host.params.controlLookup === "reject-reuse") {
      await new Promise<void>((_, reject) => { failAutomatic = () => {
        fixtureAi.lookupOutcome = "failed";
        reject(new Error("reused"));
      }; });
    }
    if (host.params.controlLookup === "pending") {
      await new Promise<void>((_, reject) => { failAutomatic = () => reject(new Error("automatic")); });
    }
    if (host.params.rejectAutomatic) throw new Error("fixture unavailable");
    return fixtureAiState();
  },
  beginManualL2: () => {
    manualRequests.update(count => count + 1);
    if (fixtureAi.words.length) return 3;
    if (host.params.controlLookup === "unavailable") return 0;
    const reused = fixtureAi.lookupOutcome === "pending";
    fixtureAi.lookupRequest = "91";
    fixtureAi.lookupOutcome = "pending";
    if (reused || ["reuse", "word-reuse", "promotion-reuse", "replace", "reject-reuse", "silent"].includes(String(host.params.controlLookup))) {
      fixtureAi.l2Status = "正在补查";
      return 2;
    }
    return 1;
  },
  manualL2: async () => {
    if (host.params.controlLookup === "word-manual") return publishLookupWord();
    if (host.params.controlLookup === "twice") {
      await new Promise<void>((_, reject) => { failAutomatic = () => {
        fixtureAi.lookupOutcome = "failed";
        reject(new Error("original"));
      }; });
    }
    if (host.params.controlLookup === "reuse") throw new Error("duplicate provider start");
    if (host.params.controlLookup === "pending") {
      await new Promise<void>(resolve => { finishManual = resolve; });
    }
    fixtureAi.lookupOutcome = fixtureAi.l2Status === "没有新增" ? "unavailable" : "unchanged";
    fixtureAi.l2Status = fixtureAi.l2Status === "没有新增" ? "当前无法补查" : "没有新增";
    return fixtureAiState();
  },
  setCloudConsent: (scope, granted, target) => {
    host.post("setCloudConsent", { scope, granted, target });
    if (typeof host.params.targetAtConsent === "string") fixtureAi = { ...fixtureAi, cloudTarget: host.params.targetAtConsent };
    if (!target || target !== fixtureAi.cloudTarget) {
      return { preferences: { ...aiPreferencesState }, saved: false, error: "目的地址已变化" };
    }
    const origin = target.split("/").slice(0, 3).join("/");
    aiPreferencesState = { ...aiPreferencesState, cloudConsent: { origin, target, policyRevision: 1, fieldScope: scope, granted } };
    return { preferences: { ...aiPreferencesState }, saved: true, error: "" };
  },
  selectPromoted: (token, generation) => {
    if (generation !== frame.generation || !fixtureAi.promoted || token !== "fixture-promotion") return frame;
    promotedSelections.update(count => count + 1);
    fixtureAi = { ...fixtureAi, promoted: false, addedFirst: false, words: [] };
    return commitFrame(frame.candidates[fixtureAi.promotionIndex ?? 0].text);
  },
  selectAi: (token, generation) => {
    const word = fixtureAi.words.find((word) => word.token === token && word.generation === generation);
    if (!word || generation !== frame.generation) return { ...frame };
    fixtureAi = { ...fixtureAi, words: [] };
    return commitFrame(word.text);
  },
  cloudCheckTarget: (endpoint, models) => {
    const chat = fixtureCloudTarget(endpoint);
    return models ? chat.replace("/chat/completions", "/models") : chat;
  },
  checkCloud: async input => {
    host.post("checkCloud", { models: input.models, model: input.model, replacement: input.keyAction === "replace" });
    if (host.params.delayedCheck === true) await new Promise<void>(resolve => { resolveCloudCheck = resolve; });
    const models = input.models && Array.isArray(host.params.models) ? host.params.models.map(String) : [];
    if (host.params.delayedCheck === true) host.post("checkCloud", { finished: true });
    return { models, autoFill: models.length === 1 && host.params.filtered !== true, message: input.models ? (models.length ? "请选择模型" : "请直接手填模型 ID") : "已收到聊天内容" };
  },
  cancelCloudCheck: () => {
    resolveCloudCheck?.();
    resolveCloudCheck = undefined;
  },
  startRewrite: async () => {
    if (host.params.rewritePreview) {
      previewRevision = outputRevision;
      fixtureAi = { ...fixtureAi, preview: { original: outputText, replacement: "你好，世界", field: "fixture-field", request: "fixture-request" }, rewriteStatus: "改写预览：请核对完整替换文本后明确确认" };
    }
    return fixtureAiState();
  },
  confirmRewrite: (field, request) => {
    const preview = fixtureAiState().preview;
    if (preview?.field === field && preview.request === request) {
      outputHistory.push(outputText); outputText = preview.replacement; outputRevision += 1;
      fixtureAi = { ...fixtureAi, preview: null, rewriteStatus: "改写已确认；可撤销原生输出" };
    }
    return fixtureAiState();
  },
  cancelRewrite: () => { fixtureAi = { ...fixtureAi, preview: null, rewriteStatus: "改写已取消；输出未变" }; return fixtureAiState(); },
  snapshot: () => ({ ...frame }),
  outputSnapshot,
  outputProof,
  aiPreferences: () => ({ ...aiPreferencesState, cloudConsent: aiPreferencesState.cloudConsent ? { ...aiPreferencesState.cloudConsent } : null }),
  setCandidateSlots: (slots): AiSettingsResult => {
    host.post("setCandidateSlots", { slots });
    const error = String(host.params.aiSaveError ?? "");
    if (error) return { preferences: { ...aiPreferencesState }, saved: false, error };
    aiPreferencesState = { ...aiPreferencesState, replacementSlots: slots };
    return { preferences: { ...aiPreferencesState }, saved: true, error: String(host.params.slotApplyError ?? "") };
  },
  configureAi: (update): AiSettingsResult => {
    host.post("configureAi", {
      provider: update.provider,
      masterEnabled: update.masterEnabled,
      l2Enabled: update.l2Enabled,
      l3AutoConsent: update.l3AutoConsent,
      replacementSlots: update.replacementSlots,
      responseSpeed: update.responseSpeed,
      cloudEndpoint: update.cloudEndpoint,
      cloudKeyAction: update.cloudKeyAction,
      cloudKeyProvided: update.cloudKeyAction === "replace",
    });
    const error = typeof host.params.aiSaveError === "string" ? host.params.aiSaveError : "";
    if (error) return { preferences: { ...aiPreferencesState }, saved: false, error };
    const cloudTarget = fixtureCloudTarget(update.cloudEndpoint);
    const changed = cloudTarget !== fixtureAi.cloudTarget;
    fixtureAi = { ...fixtureAi, cloudTarget };
    aiPreferencesState = {
      ...aiPreferencesState,
      cloudConsent: changed ? null : aiPreferencesState.cloudConsent,
      masterEnabled: update.masterEnabled,
      l2Enabled: update.l2Enabled,
      l3AutoConsent: update.l3AutoConsent,
      provider: update.provider,
      replacementSlots: update.replacementSlots,
      localEndpoint: update.localEndpoint,
      localModel: update.localModel,
      cloudEndpoint: update.cloudEndpoint,
      cloudModel: update.cloudModel,
      responseSpeed: update.responseSpeed,
      hasCloudKey: update.cloudKeyAction === "replace" ? Boolean(update.cloudKey) : update.cloudKeyAction === "clear" || changed ? false : aiPreferencesState.hasCloudKey,
    };
    return { preferences: { ...aiPreferencesState }, saved: true, error: "" };
  },
  clearOutput: () => {
    outputText = "";
    outputHistory = [];
    outputRevision += 1;
    return outputSnapshot();
  },
  undoOutput: (expectedRevision) => {
    if (expectedRevision !== outputRevision || outputHistory.length === 0) return false;
    outputText = outputHistory.pop() ?? "";
    outputRevision += 1;
    return true;
  },
  consumeCommit: () => {
    const commit = pendingCommit;
    pendingCommit = "";
    return commit;
  },
  navigateCandidates: applySourcesAfterKey,
  processKey: (key) => {
    applySourcesAfterKey();
    if (host.params.observeKeys === true) processKeyCount.update((count) => count + 1);
    if (key.ctrl || key.alt) return { ...frame };
    if (key.key === "=" || key.key === "]" || key.key === "PageDown") {
      if (!frame.hasMore) return { ...frame };
      frame = { ...frame, generation: frame.generation + 1, candidates: candidates.slice(8, 16), windowStart: 8, hasMore: false, commit: "" };
      return { ...frame };
    }
    if (key.key === "-" || key.key === "[" || key.key === "PageUp") {
      if (frame.windowStart === 0) return { ...frame };
      frame = { ...frame, generation: frame.generation + 1, candidates: candidates.slice(0, 8), windowStart: 0, hasMore: true, commit: "" };
      return { ...frame };
    }
    if (["Tab", "ArrowLeft", "ArrowRight"].includes(key.key) && frame.candidates.length) {
      const backwards = key.key === "ArrowLeft" || (key.key === "Tab" && key.shift);
      const highlight = Math.max(frame.windowStart, Math.min(frame.highlight + (backwards ? -1 : 1),
        frame.windowStart + frame.candidates.length - 1));
      const previous = frame.generation;
      frame = { ...frame, generation: highlight === frame.highlight ? previous : previous + 1, highlight, commit: "" };
      fixtureAi = { ...fixtureAi, words: fixtureAi.words.filter(word => word.generation === previous)
        .map(word => ({ ...word, generation: frame.generation })) };
      return { ...frame };
    }
    if (key.key === "Escape") {
      frame = { ...frame, generation: frame.generation + 1, preedit: [], displayPinyin: "", rawInput: "", candidates: [], commit: "" };
      return { ...frame };
    }
    if (key.key === "Backspace") {
      const rawInput = frame.rawInput.slice(0, -1);
      frame = { ...frame, generation: frame.generation + 1, preedit: [{ text: rawInput, kind: 1 }], rawInput, commit: "" };
      return { ...frame };
    }
    if (key.key === "Enter") return commitFrame(key.shift ? frame.rawInput : frame.candidates[frame.highlight]?.text ?? frame.rawInput);
    if (key.key === " ") return commitFrame(frame.candidates[frame.highlight]?.text ?? "");
    if (/^[0-9]$/.test(key.key) && frame.candidates.length) {
      const offset = Number(key.key) - 1;
      return offset < frame.candidates.length
        ? commitFrame(frame.candidates[offset].text)
        : { ...frame };
    }
    if (key.text.length === 1) {
      const rawInput = frame.rawInput + key.text;
      frame = { ...frame, generation: frame.generation + 1, preedit: [{ text: rawInput, kind: 1 }], rawInput, commit: "" };
    }
    return { ...frame };
  },
  localCandidates: (generation, start, limit) => host.params.sliceFailure || generation !== frame.generation ? null : {
    ...frame, windowStart: start, candidates: candidates.slice(start, start + limit), hasMore: start + limit < candidates.length,
  },
  selectLocalCandidate: (generation, index) => generation === frame.generation ? commitFrame(candidates[index].text) : frame,
  select: (index) => commitFrame(frame.candidates[index - frame.windowStart]?.text ?? ""),
  candidateTextKey: text => text === "[" || text === "-" ? "pageup" : text === "]" || text === "=" ? "pagedown" : text === " " ? "space" : text,
  acknowledgeCandidateInput: () => { acknowledgements.update(count => count + 1); return true; },
  processInput: (input) => {
    if (input.phase === "text") textEvents.update(count => count + 1);
    if (input.phase === "key_up" || (input.phase === "key_down" && !input.decodedText && input.logicalKey === "Unidentified")) return { ...frame };
    if (input.phase === "focus_lost") {
      if (host.params.observeFocusLost === true) focusLostCount.update((count) => count + 1);
      return { ...frame };
    }
    return fakeHost.processKey(fixtureInputKey(input));
  },
  processL2Key: (input, token, generation) => input.phase === "text" && input.decodedText === " " && !input.repeat
    ? fakeHost.selectAi(token, generation) : { ...frame },
  inputState: () => ({ mode: inputMode, punctuationMode: inputMode === "chinese" ? "fullwidth" : "halfwidth" } as InputState),
  setInputMode: (mode) => {
    inputMode = mode;
    return { ...frame };
  },
  info: () => {
    const privateBase = dictionaryLibraryState.entries.find((entry) =>
      entry.id === dictionaryLibraryState.effectiveBaseId && entry.role === "base" && !entry.bundled);
    return {
      info: {
        dictionaryPath: privateBase?.path ?? (typeof host.params.dictionaryPath === "string" ? host.params.dictionaryPath : "fixture.lx"),
        entryCount: privateBase?.entryCount ?? 10, keyCount: privateBase?.keyCount ?? 2,
        hasLanguageModel: true, hasLearner: true, scheme: "quanpin", schemeCode: 0,
      },
      error: typeof host.params.infoError === "string" ? host.params.infoError : "",
    };
  },
  supplementalSources: () => ({
    english: { ...sourceState.english },
    emoji: { ...sourceState.emoji },
    pending: sourceState.pending,
    pendingMessage: sourceState.pendingMessage,
  }),
  persist: () => {
    persistCount += 1;
    if (host.params.observePersistence === true) host.post("persist", { count: persistCount });
    return "";
  },
  dictionaryLibrary: () => ({ ...dictionaryLibraryState, entries: dictionaryLibraryState.entries.map((entry) => ({ ...entry })) }),
  importDictionary: (role: DictionaryRole, source: string): DictionaryOperationResult => {
    dictionaryImportCount.update((count) => count + 1);
    const entry = { ...dictionaryLibraryState.entries[role === "base" ? 0 : 1], id: `${role.toLowerCase()}-imported`, role, path: source, bundled: false };
    dictionaryLibraryState = { ...dictionaryLibraryState, entries: [...dictionaryLibraryState.entries, entry] };
    return { library: fakeHost.dictionaryLibrary(), snapshot: { ...frame }, entry, applied: true, saved: true, cancelled: false, error: null };
  },
  selectBaseDictionary: (id: string): DictionaryOperationResult => {
    const saveOnly = host.params.dictionarySelectionSaveRetry === true && dictionaryLibraryState.effectiveBaseId === id;
    dictionaryLibraryState = { ...dictionaryLibraryState, effectiveBaseId: id };
    return { library: fakeHost.dictionaryLibrary(), snapshot: { ...frame }, entry: dictionaryLibraryState.entries.find((entry) => entry.id === id) ?? null, applied: !saveOnly, saved: saveOnly || host.params.dictionaryOperationUnsaved !== true, cancelled: false, error: null };
  },
  setExtensionEnabled: (id: string, enabled: boolean): DictionaryOperationResult => {
    const ids = dictionaryLibraryState.enabledExtensionIds.filter((entryId) => entryId !== id);
    dictionaryLibraryState = { ...dictionaryLibraryState, enabledExtensionIds: enabled ? [...ids, id] : ids };
    return { library: fakeHost.dictionaryLibrary(), snapshot: { ...frame }, entry: dictionaryLibraryState.entries.find((entry) => entry.id === id) ?? null, applied: true, saved: true, cancelled: false, error: null };
  },
  exportDictionary: (id: string, destination: string, overwriteConfirmed: boolean): DictionaryOperationResult => {
    dictionaryExportCount.update((count) => count + 1);
    return { library: fakeHost.dictionaryLibrary(), snapshot: { ...frame }, entry: dictionaryLibraryState.entries.find((entry) => entry.id === id) ?? null, applied: overwriteConfirmed, saved: overwriteConfirmed, cancelled: !overwriteConfirmed, error: overwriteConfirmed ? null : "overwrite confirmation required" };
  },
  learningStatistics: (): LearningOperationResult => ({ statistics: { ...learningStatisticsState }, snapshot: { ...frame }, applied: false,
    error: frame.status === "resourceError" ? "engine is unavailable" : null }),
  clearLearningStatistics: (): LearningOperationResult => {
    learningStatisticsState = { ...learningStatisticsState, counts: 0, ngrams: 0, tick: 0 };
    return { statistics: { ...learningStatisticsState }, snapshot: { ...frame }, applied: true, error: null };
  },
  clearPersonalExpressions: (): LearningOperationResult => {
    return { statistics: { ...learningStatisticsState }, snapshot: { ...frame }, applied: true, error: null };
  },
  applySettings: (next) => {
    applyCount += 1;
    host.post("applySettings", { count: applyCount, settings: { ...next } });
    if (host.params.engineUnavailable === true || frame.status === "resourceError") {
      return {
        settings: { ...actualSettings }, snapshot: { ...frame },
        persistenceError: "fixture resources unavailable",
      };
    }
    if (typeof host.params.sourceAfterApply === "object" && host.params.sourceAfterApply !== null) {
      sourceState = host.params.sourceAfterApply as SupplementalSources;
    }
    const pageSizeFailed = next.pageSize !== actualSettings.pageSize && typeof host.params.saveError === "string";
    const returnedSettings = { ...(pageSizeFailed ? actualSettings : next), ...settingOverrides("returnedSettings") };
    const effectiveSettings: DesktopSettings = {
      ...returnedSettings,
      englishCandidatesEnabled: sourceState.english.available && returnedSettings.englishCandidatesEnabled,
      emojiCandidatesEnabled: sourceState.emoji.available && returnedSettings.emojiCandidatesEnabled,
    };
    actualSettings = effectiveSettings;
    frame = {
      ...frame,
      generation: frame.generation + 1,
      ...snapshotOverrides("returnedSnapshot"),
      commit: "",
    };
    return {
      settings: { ...actualSettings },
      snapshot: { ...frame },
      persistenceError: pageSizeFailed ? `保存失败：${host.params.saveError}`
        : typeof host.params.saveError === "string" ? `已生效但未保存：${host.params.saveError}` : "",
    };
  },
  reloadConfig: () => {
    reloadCount += 1;
    host.post("reloadConfig", { count: reloadCount });
    if (typeof host.params.reloadError === "string") {
      return {
        settings: { ...actualSettings },
        snapshot: { ...frame },
        persistenceError: `配置加载失败：${host.params.reloadError}`,
      };
    }
    actualSettings = { ...actualSettings, ...settingOverrides("reloadSettings") };
    frame = {
      ...frame,
      generation: frame.generation + 1,
      ...snapshotOverrides("reloadSnapshot"),
      commit: "",
    };
    return { settings: { ...actualSettings }, snapshot: { ...frame }, persistenceError: "" };
  },
};

const useControlledCapture = host.params.controlledCapture === true;
const captureComponent = useControlledCapture ? controlledCapture : undefined;
const dialogComponent = host.params.delayedLibraryDialog === true ? delayedLibraryDialog : undefined;

let actualSettings: DesktopSettings = {
  inputScheme: "quanpin",
  inputModeSwitchKey: "shift",
  chinesePunctuationMode: "fullwidth",
  englishPunctuationMode: "halfwidth",
  smartPunctuationEnabled: true,
  jianpinEnabled: true,
  fuzzyMask: 0,
  pageSize: 8,
  selectionThreshold: 2,
  learningPaused: true,
  englishCandidatesEnabled: sourceState.english.enabled,
  emojiCandidatesEnabled: sourceState.emoji.enabled,
  candidateOrientation: host.params.vertical === true ? "vertical" : "horizontal",
  candidateHorizontalWidth: typeof host.params.width === "number" ? host.params.width : 398,
  showPinyinInCandidates: true,
};

if (host.params.missingThreshold === true) delete (actualSettings as Partial<DesktopSettings>).selectionThreshold;

const ready = signal(false);
if (host.params.auxiliaryTables === true) Object.assign(fakeHost, auxiliaryBindings);
if (host.params.firstInstall === true) Object.assign(fakeHost, firstInstallBindings);

// `appRoot` mounts what App.tsx does. The other tests add Workbench later, inside the window NSH opens for a root
// without a `<Window>`, so they cannot tell whether the app opens a window itself.
mount(() => host.params.appRoot === true ? (
  <SettingsWindow onOpenLocation={openFixtureLocation} host={fakeHost} settings={actualSettings} capture={captureComponent} libraryDialog={dialogComponent} />
) : (
  <View>
    <CandidateTextMeasurement />
    <If when={host.params.observeDictionaryOperations === true}>
      <Text>dictionary import calls: {dictionaryImportCount()}</Text>
      <Text>dictionary export calls: {dictionaryExportCount()}</Text>
    </If>
    <If when={host.params.controlVoiceKey === true}>
      <Button onPress={() => emitVoiceKey("key_down")}><Text>fixture-stale-F8-down</Text></Button>
      <Button onPress={() => emitVoiceKey("key_up")}><Text>fixture-F8-up</Text></Button>
    </If>
    <If when={host.params.observeFocusLost === true}><Text>focusLost calls: {focusLostCount()}</Text></If>
    <If when={host.params.observeKeys === true}><Text>processKey calls: {processKeyCount()}</Text></If>
    <If when={host.params.observeKeys === true}><Text>capture session: {observedCaptureSession()} active: {observedCaptureActive() ? "true" : "false"}</Text></If>
    <If when={host.params.observeKeys === true}><Text>capture window: {observedCaptureWindowId()}</Text></If>
    <If when={ready()}><Workbench onOpenLocation={openFixtureLocation} host={fakeHost} settings={actualSettings} initialPreviewOpen={host.params.startPreviewClosed !== true} capture={captureComponent} libraryDialog={dialogComponent} /></If>
  </View>
));
setTimeout(() => {
  // The test runner and Windows can use different fonts. Fit exactly seven words.
  if (host.params.sevenColumns) {
    const { contentInsets, tailControlWidth } = candidateMetrics;
    const width = candidates.slice(0, 7).reduce((sum, item) =>
      sum + measureCandidateText(item.text) + CANDIDATE_CELL_RESERVED_WIDTH,
      contentInsets.left + contentInsets.right + tailControlWidth + 6 * HORIZONTAL_CELL_SPACING);
    actualSettings = { ...actualSettings, candidateHorizontalWidth: Math.ceil(width) };
  }
  ready.set(true);
}, 0);
