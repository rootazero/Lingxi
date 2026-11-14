import { host, mount, signal, Text, View } from "nsh";
import { Workbench } from "./Workbench";
import { CandidateTextMeasurement } from "./native";
import type { WorkbenchHost } from "./workbenchController";
import type { DesktopSettings, DesktopSnapshot, SupplementalSources } from "./native";

const candidates = ["你好", "你号", "尼好", "尼号", "拟好", "泥蒿", "倪好", "妮好", "您", "逆差"].map((text) => ({
  text, keySpan: 2, kind: 0, source: 0, flags: 0,
}));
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
let sourceState: SupplementalSources = {
  english: { available: true, enabled: true, path: "english-words.tsv", error: "" },
  emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
  pending: false,
  pendingMessage: "",
};
const sourceOverride = host.params.supplementalSources;
if (typeof sourceOverride === "object" && sourceOverride !== null) sourceState = sourceOverride as SupplementalSources;


let persistCount = 0;
let applyCount = 0;
let reloadCount = 0;
const processKeyCount = signal(0);

function settingOverrides(name: string): Partial<DesktopSettings> {
  const value = host.params[name];
  return typeof value === "object" && value !== null ? value as Partial<DesktopSettings> : {};
}

function snapshotOverrides(name: string): Partial<DesktopSnapshot> {
  const value = host.params[name];
  return typeof value === "object" && value !== null ? value as Partial<DesktopSnapshot> : {};
}

let pendingCommit = "";

function commitFrame(text: string): DesktopSnapshot {
  pendingCommit = text;
  frame = {
    ...frame, generation: frame.generation + 1, preedit: [], displayPinyin: "",
    rawInput: "", candidates: [], windowStart: 0, highlight: 0, hasMore: false,
    commit: text, error: "",
  };
  return { ...frame };
}

const fakeHost: WorkbenchHost = {
  snapshot: () => ({ ...frame }),
  consumeCommit: () => {
    const commit = pendingCommit;
    pendingCommit = "";
    return commit;
  },
  processKey: (key) => {
    if (typeof host.params.sourceAfterKey === "object" && host.params.sourceAfterKey !== null) {
      sourceState = host.params.sourceAfterKey as SupplementalSources;
    }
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
  select: (index) => commitFrame(frame.candidates[index - frame.windowStart]?.text ?? ""),
  info: () => ({
    info: {
      dictionaryPath: typeof host.params.dictionaryPath === "string" ? host.params.dictionaryPath : "fixture.lx", entryCount: 10, keyCount: 2,
      hasLanguageModel: true, hasLearner: true, scheme: "quanpin", schemeCode: 0,
    },
    error: typeof host.params.infoError === "string" ? host.params.infoError : "",
  }),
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
  applySettings: (next) => {
    applyCount += 1;
    host.post("applySettings", { count: applyCount, settings: { ...next } });
    if (host.params.engineUnavailable === true) {
      return {
        settings: { ...actualSettings }, snapshot: { ...frame },
        persistenceError: "fixture resources unavailable",
      };
    }
    if (typeof host.params.sourceAfterApply === "object" && host.params.sourceAfterApply !== null) {
      sourceState = host.params.sourceAfterApply as SupplementalSources;
    }
    const returnedSettings = { ...next, ...settingOverrides("returnedSettings") };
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
      persistenceError: typeof host.params.saveError === "string" ? `已生效但未保存：${host.params.saveError}` : "",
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

let actualSettings: DesktopSettings = {
  inputScheme: "quanpin",
  jianpinEnabled: true,
  fuzzyMask: 0,
  pageSize: 8,
  selectionThreshold: 1,
  learningPaused: true,
  englishCandidatesEnabled: sourceState.english.enabled,
  emojiCandidatesEnabled: sourceState.emoji.enabled,
  candidateOrientation: host.params.vertical === true ? "vertical" : "horizontal",
  candidateHorizontalWidth: typeof host.params.width === "number" ? host.params.width : 398,
  showPinyinInCandidates: true,
};

const ready = signal(false);
mount(() => (
  <View>
    <CandidateTextMeasurement />
    <If when={host.params.observeKeys === true}><Text>processKey calls: {processKeyCount()}</Text></If>
    <If when={ready()}><Workbench host={fakeHost} settings={actualSettings} /></If>
  </View>
));
setTimeout(() => ready.set(true), 0);
