import { expect, test } from "nsh/test";
import { candidateDigit, mapKeystroke, moveCandidateRow, WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import { DesktopHost, developmentDictionaryPaths } from "./native";
import type { VoiceState, DesktopKey, DesktopSettings, DesktopSnapshot, AiPreferences, AiSettingsResult, AiSettingsUpdate, DictionaryLibrarySnapshot, DictionaryOperationResult, InputMode, InputState, LearningOperationResult, LearningStatistics, OutputProofStatus, OutputSnapshot, SupplementalSources, WindowInput } from "./native";

function snapshot(overrides: Partial<DesktopSnapshot> = {}): DesktopSnapshot {
  return {
    status: "ready",
    generation: 0,
    preedit: [],
    displayPinyin: "",
    rawInput: "",
    candidates: [],
    windowStart: 0,
    highlight: 0,
    hasMore: false,
    commit: "",
    error: "",
    ...overrides,
  };
}

class FakeHost implements WorkbenchHost {
  voice: VoiceState = { session: "", generation: "0", stage: "idle", language: "未验证", availability: "未验证", recording: false, partial: "", finalText: "", ticket: "", error: "" };
  voiceWaits = 0;
  voiceConfirms: string[] = [];
  voiceDelivery: ((state: VoiceState) => void) | null = null;
  voiceState() { return { ...this.voice }; }
  startVoice() { this.voice = { ...this.voice, session: "owner:1", generation: "0", stage: "capturing", recording: true }; return this.voiceState(); }
  finishVoice() { this.voice = { ...this.voice, stage: "finalizing", recording: false }; return this.voiceState(); }
  nextVoiceEvent() { this.voiceWaits += 1; return new Promise<VoiceState>((resolve) => { this.voiceDelivery = resolve; }); }
  emitVoice(patch: Partial<VoiceState>) { this.voice = { ...this.voice, generation: String(Number(this.voice.generation) + 1), ...patch }; this.voiceDelivery?.(this.voiceState()); this.voiceDelivery = null; }
  cancelVoice() { this.emitVoice({ stage: "cancelled", recording: false, partial: "", finalText: "", ticket: "" }); return this.voiceState(); }
  closeVoice() { return this.cancelVoice(); }
  confirmVoice(ticket: string) {
    this.voiceConfirms.push(ticket);
    if (!ticket || ticket !== this.voice.ticket) return { ...this.voiceState(), error: "stale ticket" };
    this.appendOutput(this.voice.finalText);
    this.pendingCommit = this.voice.finalText;
    this.voice = { ...this.voice, stage: "confirmed", finalText: "", ticket: "" };
    return this.voiceState();
  }
  setAiFirstRow() {}
  aiState() { return { availability: "test", cloudTarget: "", l2Status: "", lookupRequest: "", lookupOutcome: "", l3Status: "", rewriteStatus: "", markedIndices: [], words: [], preview: null }; }
  beginManualL2() { return 0; }
  async manualL2() { return this.aiState(); }
  async advanceAi() { return this.aiState(); }
  setCloudConsent() { return { preferences: this.ai, saved: true, error: "" }; }
  selectAi() { return this.frame; }
  cloudCheckTarget() { return ""; }
  async checkCloud() { return { models: [], message: "" }; }
  cancelCloudCheck() {}
  async startRewrite() { return this.aiState(); }
  confirmRewrite() { return this.aiState(); }
  cancelRewrite() { return this.aiState(); }
  frame = snapshot({
    candidates: [{ text: "你好", keySpan: 2, kind: 0, source: 0, flags: 0 }],
    rawInput: "nihao",
  });
  keys: DesktopKey[] = [];
  infoResult = {
    info: { dictionaryPath: "base.lx", entryCount: 1, keyCount: 1, hasLanguageModel: true, hasLearner: true, scheme: "quanpin", schemeCode: 0 },
    error: "",
  };
  persists = 0;
  persistResult = "";
  dictionary: DictionaryLibrarySnapshot = {
    entries: [], effectiveBaseId: "base", enabledExtensionIds: [], pendingDesiredBaseId: null,
    pendingEnabledExtensionIds: [], pendingMessage: null, libraryError: null,
  };
  private pendingCommit = "";
  private outputText = "";
  private outputRevision = 0;
  private outputHistory: string[] = [];
  learning: LearningStatistics = {
    learningEnabled: true, statisticsClearPending: false, userWords: 0, counts: 0, ngrams: 0,
    tick: 0, droppedEntries: 0, skippedLines: 0, blockedFiles: 0, corruptFiles: 0,
  };
  ai: AiPreferences = {
    masterEnabled: false, l2Enabled: false, l3AutoConsent: false, provider: "local", replacementSlots: 2,
    localEndpoint: "http://127.0.0.1:1234/v1/chat/completions", localModel: "local-model",
    cloudEndpoint: "https://api.example.com/v1/chat/completions", cloudModel: "cloud-model",
    responseSpeed: "fast",
    hasCloudKey: false, cloudConsent: null,
  };
  settings: DesktopSettings = {
    inputScheme: "quanpin",
    inputModeSwitchKey: "shift",
    chinesePunctuationMode: "fullwidth",
    englishPunctuationMode: "halfwidth",
    smartPunctuationEnabled: true,
    jianpinEnabled: true,
    fuzzyMask: 0,
    pageSize: 8,
    selectionThreshold: 1,
    learningPaused: true,
    englishCandidatesEnabled: true,
    emojiCandidatesEnabled: true,
    candidateOrientation: "horizontal",
    candidateHorizontalWidth: 398,
    showPinyinInCandidates: true,
  };

  inputs: WindowInput[] = [];
  mode: InputMode = "chinese";
  snapshot(): DesktopSnapshot { return { ...this.frame }; }
  aiPreferences(): AiPreferences { return { ...this.ai }; }
  setCandidateSlots(slots: number): AiSettingsResult {
    this.ai.replacementSlots = slots;
    return { preferences: this.aiPreferences(), saved: true, error: "" };
  }
  configureAi(update: AiSettingsUpdate): AiSettingsResult {
    this.ai = {
      ...this.ai,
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
      hasCloudKey: update.cloudKeyAction === "replace" ? Boolean(update.cloudKey) : update.cloudKeyAction === "clear" ? false : this.ai.hasCloudKey,
    };
    return { preferences: { ...this.ai }, saved: true, error: "" };
  }
  processInput(input: WindowInput): DesktopSnapshot {
    this.inputs.push(input);
    return this.processKey({ key: input.logicalKey || "char", text: input.decodedText, shift: input.shift, ctrl: input.ctrl, alt: input.alt });
  }
  inputState(): InputState { return { mode: this.mode, punctuationMode: this.mode === "chinese" ? "fullwidth" : "halfwidth" }; }
  setInputMode(mode: InputMode): DesktopSnapshot { this.mode = mode; return this.snapshot(); }
  consumeCommit(): string {
    const commit = this.pendingCommit;
    this.pendingCommit = "";
    return commit;
  }
  outputSnapshot(): OutputSnapshot {
    return { text: this.outputText, revision: this.outputRevision, digest: new Uint8Array(32), utf16Len: this.outputText.length, canUndo: this.outputHistory.length > 0, spans: [] };
  }
  outputProof(): OutputProofStatus {
    return { eligible: this.outputText.length > 0, readback: this.outputText, revision: this.outputRevision, startUtf16: 0, endUtf16: this.outputText.length, source: this.outputText.length > 0 ? "l1Candidate" : "" };
  }
  clearOutput(): OutputSnapshot {
    this.outputText = "";
    this.outputHistory = [];
    this.outputRevision += 1;
    return this.outputSnapshot();
  }
  undoOutput(expectedRevision: number): boolean {
    if (expectedRevision !== this.outputRevision || this.outputHistory.length === 0) return false;
    this.outputText = this.outputHistory.pop() ?? "";
    this.outputRevision += 1;
    return true;
  }
  private appendOutput(text: string): void {
    this.outputHistory.push(this.outputText);
    this.outputText += text;
    this.outputRevision += 1;
  }

  applySettings(next: DesktopSettings) {
    this.settings = { ...next };
    return { settings: { ...this.settings }, snapshot: this.snapshot(), persistenceError: "" };
  }
  reloadConfig() {
    return { settings: { ...this.settings }, snapshot: this.snapshot(), persistenceError: "" };
  }
  info() { return this.infoResult; }
  persist(): string { this.persists += 1; return this.persistResult; }
  supplementalSources(): SupplementalSources {
    return {
      english: { available: true, enabled: this.settings.englishCandidatesEnabled, path: "english.tsv", error: "" },
      emoji: { available: true, enabled: this.settings.emojiCandidatesEnabled, path: "emoji.tsv", error: "" },
      pending: false,
      pendingMessage: "",
    };
  }
  dictionaryLibrary(): DictionaryLibrarySnapshot { return { ...this.dictionary, entries: this.dictionary.entries.map((entry) => ({ ...entry })) }; }
  private dictionaryResult(): DictionaryOperationResult { return { library: this.dictionaryLibrary(), snapshot: this.snapshot(), entry: null, applied: true, saved: true, cancelled: false, error: null }; }
  importDictionary(): DictionaryOperationResult { return this.dictionaryResult(); }
  selectBaseDictionary(id: string): DictionaryOperationResult { this.dictionary.effectiveBaseId = id; return this.dictionaryResult(); }
  setExtensionEnabled(id: string, enabled: boolean): DictionaryOperationResult { this.dictionary.enabledExtensionIds = enabled ? [...this.dictionary.enabledExtensionIds, id] : this.dictionary.enabledExtensionIds.filter((value) => value !== id); return this.dictionaryResult(); }
  exportDictionary(): DictionaryOperationResult { return this.dictionaryResult(); }
  learningStatistics(): LearningOperationResult { return { statistics: { ...this.learning }, snapshot: this.snapshot(), applied: true, error: null }; }
  clearLearningStatistics(): LearningOperationResult { this.learning = { ...this.learning, counts: 0, ngrams: 0 }; return { statistics: { ...this.learning }, snapshot: this.snapshot(), applied: true, error: null }; }
  clearPersonalExpressions(): LearningOperationResult { this.learning = { ...this.learning, userWords: 0 }; return { statistics: { ...this.learning }, snapshot: this.snapshot(), applied: true, error: null }; }
  select(index: number): DesktopSnapshot {
    this.frame.generation += 1;
    this.frame.commit = this.frame.candidates[index - this.frame.windowStart]?.text ?? "";
    this.pendingCommit = this.frame.commit;
    if (this.frame.commit) this.appendOutput(this.frame.commit);
    return this.snapshot();
  }
  processKey(key: DesktopKey): DesktopSnapshot {
    this.keys.push(key);
    this.frame.generation += 1;
    this.frame.commit = "";
    if (key.key === "Escape") {
      this.frame.rawInput = "";
      this.frame.candidates = [];
    } else if (key.key === "Backspace") {
      this.frame.rawInput = this.frame.rawInput.slice(0, -1);
    } else if (key.key === "Enter") {
      this.frame.commit = this.frame.rawInput;
    } else if (key.key === " " && this.frame.candidates.length) {
      this.frame.commit = this.frame.candidates[this.frame.highlight]?.text ?? "";
    } else if (/^[1-9]$/.test(key.key) && this.frame.candidates.length) {
      return this.select(this.frame.windowStart + Number(key.key) - 1);
    } else if (key.key === "ArrowRight" || key.key === "Tab") {
      this.frame.highlight += key.shift ? -1 : 1;
    } else if (key.key === "ArrowLeft") {
      this.frame.highlight -= 1;
    } else if (["ArrowUp", "PageUp", "-", "["].includes(key.key)) {
      this.frame.windowStart -= 1;
    } else if (["ArrowDown", "PageDown", "=", "]"].includes(key.key)) {
      this.frame.windowStart += 1;
    } else if (key.text.length === 1) {
      this.frame.rawInput += key.text;
      this.frame.candidates = [];
    }
    if (this.frame.commit) {
      this.pendingCommit = this.frame.commit;
      this.appendOutput(this.frame.commit);
    }
    return this.snapshot();
  }
}

function controller(host = new FakeHost()) {
  const timers: { callback: () => void; cancelled: boolean }[] = [];
  const value = new WorkbenchController(host, (callback) => {
    const timer = { callback, cancelled: false };
    timers.push(timer);
    return () => { timer.cancelled = true; };
  });
  return { host, value, timers };
}

test("letters and zero digits append raw input", () => {
  const { host, value } = controller();
  host.frame.candidates = [];
  host.frame.rawInput = "";
  value.key("n"); value.key("i"); value.key("0");
  expect(value.state.snapshot.rawInput).toBe("ni0");
});

test("digit one and two select zero-based visible candidates", () => {
  const { host, value } = controller();
  host.frame.candidates.push({ text: "泥", keySpan: 1, kind: 0, source: 0, flags: 0 });
  value.key("2");
  expect(host.keys.at(-1)?.key).toBe("2");
  expect(value.state.committedText).toBe("泥");
});

test("an unavailable digit does not commit or report an engine error", () => {
  const { value } = controller();
  expect(value.key("9")).toBe(true);
  expect(value.state.committedText).toBe("");
  expect(value.state.snapshot.status).toBe("ready");
});

test("space selects the current candidate", () => {
  const { value } = controller();
  value.key("space");
  expect(value.state.committedText).toBe("你好");
});

test("enter commits raw input when there are no candidates", () => {
  const { host, value } = controller();
  host.frame.candidates = [];
  value.key("enter");
  expect(value.state.committedText).toBe("nihao");
});

test("shift enter and space preserve the shift raw-input request", () => {
  const { host, value } = controller();
  value.key("shift+enter"); value.key("shift+space");
  expect(host.keys[0].shift).toBe(true);
  expect(host.keys[1].shift).toBe(true);
});

test("escape and backspace edit through the host", () => {
  const { value } = controller();
  value.key("backspace");
  expect(value.state.snapshot.rawInput).toBe("niha");
  value.key("escape");
  expect(value.state.snapshot.rawInput).toBe("");
});

test("arrows, paging and tab map to native navigation", () => {
  const { host, value } = controller();
  value.key("right"); value.key("shift+tab"); value.key("pageup"); value.key("pagedown");
  expect(host.keys.map((key) => key.key)).toEqual(["ArrowRight", "Tab", "PageUp", "PageDown"]);
  expect(host.keys[1].shift).toBe(true);
});

test("ctrl alt meta and unsupported shifted printables are ignored", () => {
  const { host, value } = controller();
  expect(value.key("ctrl+a")).toBe(false);
  expect(value.key("alt+enter")).toBe(false);
  expect(value.key("meta+space")).toBe(false);
  expect(value.key("shift+a")).toBe(false);
  expect(host.keys.length).toBe(0);
});

test("candidate click selects by absolute index and rejects out-of-bounds", () => {
  const { host, value } = controller();
  host.frame = snapshot({
    candidates: [
      { text: "页二首项", keySpan: 2, kind: 0, source: 0, flags: 0 },
      { text: "页二末项", keySpan: 2, kind: 0, source: 0, flags: 0 },
    ],
    windowStart: 8,
    highlight: 8,
  });
  value.adoptSnapshot(host.snapshot());

  expect(value.select(7)).toBe(false);
  expect(value.select(8)).toBe(true);
  expect(value.state.committedText).toBe("页二首项");
  expect(value.select(9)).toBe(true);
  expect(value.state.committedText).toBe("页二首项页二末项");
  expect(value.select(10)).toBe(false);
});

test("replayed commit snapshots are consumed once", () => {
  const { value, timers } = controller();
  value.select(0);
  value.adoptSnapshot({ ...value.state.snapshot });
  value.adoptSnapshot({ ...value.state.snapshot });
  expect(value.state.committedText).toBe("你好");
  expect(timers.length).toBe(1);
});

test("commit persistence debounces and blur flushes immediately", () => {
  const { host, value, timers } = controller();
  value.select(0);
  expect(host.persists).toBe(0);
  expect(timers.length).toBe(1);
  timers[0].callback();
  expect(host.persists).toBe(1);
  value.select(0); value.select(0);
  expect(timers[1].cancelled).toBe(true);
  value.blur();
  expect(host.persists).toBe(2);
  expect(timers[2].cancelled).toBe(true);
});

test("persistence errors stay in controller state", () => {
  const { host, value } = controller();
  host.persistResult = "disk full";
  value.flushPersistence();
  expect(value.state.persistenceError).toBe("disk full");
});

test("clearing committed output does not clear the engine or allow duplicate commits", () => {
  const { value } = controller();
  value.select(0);
  value.clearCommitted();
  expect(value.state.committedText).toBe("");
  expect(value.state.snapshot.rawInput).toBe("nihao");
  value.adoptSnapshot({ ...value.state.snapshot });
  expect(value.state.committedText).toBe("");
});

test("native undo projects the owner output and keeps composition state", () => {
  const { host, value } = controller();
  value.select(0);
  const revision = value.state.output.revision;
  expect(value.state.committedText).toBe("你好");
  expect(value.undoCommitted()).toBe(true);
  expect(value.state.output.revision).toBeGreaterThan(revision);
  expect(value.state.committedText).toBe("");
  expect(value.state.proof.eligible).toBe(false);
  expect(value.state.snapshot.rawInput).toBe("nihao");
  expect(host.consumeCommit()).toBe("");
});
test("normalized native input and explicit mode changes use the host boundary", () => {
  const host = new FakeHost();
  const controller = new WorkbenchController(host);
  expect(controller.input({
    phase: "text", logicalKey: "你", decodedText: "你", shift: false, ctrl: false,
    alt: false, meta: false, capsLock: false, altGr: false, repeat: false,
  })).toBe(true);
  expect(host.inputs.length).toBe(1);
  expect(controller.inputState().mode).toBe("chinese");
  expect(controller.setInputMode("english")).toBe(true);
  expect(controller.inputState().mode).toBe("english");
});
test("resource errors disable key and selection input", () => {
  const { host, value } = controller();
  host.frame.status = "resourceError";
  host.frame.error = "missing dictionary";
  value.state.snapshot = host.snapshot();
  expect(value.key("n")).toBe(false);
  expect(value.select(0)).toBe(false);
  expect(host.keys.length).toBe(0);
});

test("paging punctuation is literal without candidates", () => {
  expect(mapKeystroke("minus", false)?.key).toBe("char");
  expect(mapKeystroke("minus", true)?.key).toBe("-");
  expect(mapKeystroke("plus", true)?.key).toBe("=");
});


test("real source replacements preserve distinct commits with reused generations", () => {
  const dictionaries = developmentDictionaryPaths();
  const host = new DesktopHost({
    inputScheme: "quanpin", jianpinEnabled: true, fuzzyMask: 0, pageSize: 8,
    inputModeSwitchKey: "shift",
    chinesePunctuationMode: "fullwidth",
    englishPunctuationMode: "halfwidth",
    smartPunctuationEnabled: true,
    selectionThreshold: 1, learningPaused: true,
    englishCandidatesEnabled: true, emojiCandidatesEnabled: true,
    candidateOrientation: "horizontal", candidateHorizontalWidth: 398,
    showPinyinInCandidates: true,
  }, dictionaries.basePath, dictionaries.domainPath,
  `${dictionaries.appPath}/.nsh/controller-commit-learning`,
  `${dictionaries.appPath}/.nsh/controller-commit-config.json`);
  const value = new WorkbenchController(host, () => () => {});
  let retainedSettings = host.settings().settings;
  const observed: { label: string; generation: number; commit: string; output: string }[] = [];
  const capture = (label: string) => observed.push({
    label,
    generation: value.state.snapshot.generation,
    commit: value.state.snapshot.commit,
    output: value.state.committedText,
  });
  const sources = (englishCandidatesEnabled: boolean, emojiCandidatesEnabled: boolean) => {
    const result = host.applySettings({
      ...retainedSettings,
      learningPaused: true,
      englishCandidatesEnabled,
      emojiCandidatesEnabled,
    });
    retainedSettings = result.settings;
    value.adoptSnapshot(result.snapshot);
  };
  const typeChinese = () => {
    value.key("Escape");
    value.clearCommitted();
    for (const letter of "nihao") value.key(letter);
    expect(value.state.snapshot.candidates[0].text).toBe("你好");
  };
  try {
    expect(value.state.startupError).toBe("");
    sources(false, true);
    typeChinese();
    value.select(value.state.snapshot.windowStart);
    capture("first-select");
    value.adoptSnapshot({ ...value.state.snapshot });
    capture("first-replayed-snapshot");
    sources(true, true);
    sources(true, false);
    capture("first-after-idle-replacement");
    typeChinese();
    value.select(value.state.snapshot.windowStart);
    capture("second-select");
    sources(true, true);
    capture("second-after-idle-replacement");
    typeChinese();
    sources(false, true);
    sources(true, false);
    value.key("1");
    capture("pending-pair-commit");
    value.adoptSnapshot({ ...value.state.snapshot });
    capture("pending-replayed-snapshot");
    console.log(JSON.stringify({ realHostCommitObservations: observed }));
    expect(observed.map((item) => item.output)).toEqual(Array(observed.length).fill("你好"));
    value.clearCommitted();
    value.adoptSnapshot({ ...value.state.snapshot });
    expect(value.state.committedText).toBe("");
  } finally {
    value.dispose();
    host.dispose();
  }
});


test("WorkbenchController refreshes metadata after a live base switch even before it is saved", () => {
  const host = new FakeHost();
  host.frame = snapshot();
  const { value } = controller(host);
  host.infoResult.info = { ...host.infoResult.info, dictionaryPath: "private.lx", entryCount: 12, keyCount: 8 };
  const result = host.selectBaseDictionary("private-base");
  value.applyDictionaryResult({ ...result, saved: false, error: "selection could not be saved" });

  expect(value.state.dictionary).toMatchObject({ dictionaryPath: "private.lx", entryCount: 12, keyCount: 8 });
  expect(value.state.maintenanceError).toBe("selection could not be saved");
});

test("WorkbenchController retains current metadata for import-only catalog updates", () => {
  const { host, value } = controller();
  host.infoResult.error = "engine metadata unavailable";
  host.dictionary.entries.push({
    id: "imported-base", role: "base", displayName: "Imported base", path: "imported.lx", byteLength: 1024,
    sha256: "imported-sha", entryCount: 12, keyCount: 8, bundled: false, available: true, error: null,
  });
  value.applyDictionaryResult(host.importDictionary());
  value.refreshMaintenance();

  expect(value.state.dictionaryLibrary.entries.map((entry) => entry.id)).toEqual(["imported-base"]);
  expect(value.state.dictionary).toMatchObject({ dictionaryPath: "base.lx", entryCount: 1, keyCount: 1 });
});

test("WorkbenchController retains current metadata for a save-only retry", () => {
  const { host, value } = controller();
  host.infoResult.error = "engine metadata unavailable";
  const retry = host.selectBaseDictionary("base");
  value.applyDictionaryResult({ ...retry, applied: false });

  expect(value.state.dictionary).toMatchObject({ dictionaryPath: "base.lx", entryCount: 1, keyCount: 1 });
});

test("WorkbenchController clears old metadata if the new effective extension selection cannot be read", () => {
  const { host, value } = controller();
  host.infoResult.error = "engine metadata unavailable";
  value.applyDictionaryResult(host.setExtensionEnabled("private-extension", true));

  expect(value.state.dictionary).toBe(null);
  expect(value.state.startupError).toBe("");
});

test("real pending catalog adoption refreshes maintenance after key2 reaches idle", () => {
  const dictionaries = developmentDictionaryPaths();
  const root = `${dictionaries.appPath}/.nsh/controller-maintenance-${Date.now()}`;
  const createHost = () => new DesktopHost({
    inputScheme: "quanpin", jianpinEnabled: true, fuzzyMask: 0, pageSize: 8,
    inputModeSwitchKey: "shift", chinesePunctuationMode: "fullwidth",
    englishPunctuationMode: "halfwidth", smartPunctuationEnabled: true,
    selectionThreshold: 1, learningPaused: false,
    englishCandidatesEnabled: true, emojiCandidatesEnabled: true,
    candidateOrientation: "horizontal", candidateHorizontalWidth: 398,
    showPinyinInCandidates: true,
  }, dictionaries.basePath, dictionaries.domainPath, `${root}/learning`, `${root}/config.json`);
  const host = createHost();
  const value = new WorkbenchController(host, () => () => {});
  try {
    const bundled = host.info().info;
    const imported = host.importDictionary("base", dictionaries.basePath);
    expect(imported.error).toBe(null);
    const privateBase = imported.entry!;
    const importedId = privateBase.id;
    value.applyDictionaryResult(imported);
    for (const letter of "ni") value.key(letter);
    value.applyDictionaryResult(host.selectBaseDictionary(importedId));
    expect(value.state.dictionaryLibrary.effectiveBaseId).toBe("bundled-base");
    expect(value.state.dictionaryLibrary.pendingDesiredBaseId).toBe(importedId);
    expect(value.state.dictionary).toMatchObject({ dictionaryPath: bundled.dictionaryPath, entryCount: bundled.entryCount, keyCount: bundled.keyCount });
    const settings = host.applySettings({ ...host.settings().settings, englishCandidatesEnabled: false, selectionThreshold: 2 });
    value.adoptSnapshot(settings.snapshot);
    value.refreshMaintenance();
    expect(value.state.snapshot.rawInput).toBe("ni");
    expect(value.state.dictionaryLibrary.pendingDesiredBaseId).toBe(importedId);
    value.key("2");
    expect(value.state.committedText.length).toBeGreaterThan(0);
    expect(value.state.snapshot.rawInput).toBe("");
    expect(host.dictionaryLibrary().effectiveBaseId).toBe(importedId);
    expect(value.state.dictionaryLibrary.effectiveBaseId).toBe(importedId);
    expect(value.state.dictionaryLibrary.pendingDesiredBaseId).toBe(null);
    expect(value.state.dictionary).toMatchObject({ dictionaryPath: privateBase.path, entryCount: privateBase.entryCount, keyCount: privateBase.keyCount });
    expect(value.state.learning).toEqual(host.learningStatistics().statistics);
    expect(value.state.learning.counts).toBeGreaterThan(0);
    value.flushPersistence();
    const restarted = createHost();
    try {
      expect(restarted.dictionaryLibrary().effectiveBaseId).toBe(importedId);
      expect(restarted.dictionaryLibrary().pendingDesiredBaseId).toBe(null);
    } finally { restarted.dispose(); }
  } finally {
    value.dispose();
    host.dispose();
  }
});


test("voice events keep partial/final independent and insert only a native ticket once", async () => {
  const host = new FakeHost();
  const controller = new WorkbenchController(host, () => () => {});
  const frame = JSON.stringify(controller.state.snapshot);
  const ai = JSON.stringify(host.aiState());
  const learning = JSON.stringify(host.learning);
  let partialReceived = () => {};
  const partial = new Promise<void>((resolve) => { partialReceived = resolve; });
  let finalReceived = () => {};
  const final = new Promise<void>((resolve) => { finalReceived = resolve; });
  const stream = controller.startVoice(() => {
    if (controller.state.voice.partial) partialReceived();
    if (controller.state.voice.ticket) finalReceived();
  });
  expect(host.voiceWaits).toBe(1);
  host.emitVoice({ partial: "正在识别" });
  await partial;
  expect(controller.state.voice.partial).toBe("正在识别");
  expect(controller.state.voice.finalText).toBe("");
  expect(controller.state.committedText).toBe("");
  expect(host.voiceWaits).toBe(2);
  host.emitVoice({ stage: "completed", recording: false, partial: "", finalText: "本地语音", ticket: "owner:1:final" });
  await final;
  expect(controller.state.voice.finalText).toBe("本地语音");
  expect(controller.state.committedText).toBe("");
  expect(JSON.stringify(controller.state.snapshot)).toBe(frame);
  expect(JSON.stringify(host.aiState())).toBe(ai);
  expect(JSON.stringify(host.learning)).toBe(learning);
  controller.confirmVoice();
  expect(controller.state.committedText).toBe("本地语音");
  controller.confirmVoice();
  expect(controller.state.committedText).toBe("本地语音");
  expect(host.voiceConfirms).toEqual(["owner:1:final"]);
  host.emitVoice({ finalText: "", ticket: "" });
  await stream;
  controller.dispose();
});

test("voice has one event subscription and cancellation ignores a late result", async () => {
  const host = new FakeHost();
  const controller = new WorkbenchController(host, () => () => {});
  const stream = controller.startVoice();
  const late = host.voiceDelivery!;
  host.cancelVoice = () => { host.voice = { ...host.voice, stage: "cancelled", recording: false, partial: "", finalText: "", ticket: "" }; return host.voiceState(); };
  await controller.startVoice();
  expect(host.voiceWaits).toBe(1);
  controller.cancelVoice();
  late({ ...host.voiceState(), stage: "completed", finalText: "迟到", ticket: "old" });
  await stream;
  expect(controller.state.voice.stage).toBe("cancelled");
  expect(controller.state.voice.ticket).toBe("");
  expect(controller.state.committedText).toBe("");
  controller.dispose();
});

test("voice close releases a pending wait and bridge rejection is visible", async () => {
  const host = new FakeHost();
  const controller = new WorkbenchController(host, () => () => {});
  const stream = controller.startVoice();
  controller.dispose();
  await stream;
  expect(host.voiceState().stage).toBe("cancelled");
  const failed = new FakeHost();
  failed.nextVoiceEvent = () => Promise.reject(new Error("native unavailable"));
  const other = new WorkbenchController(failed, () => () => {});
  await other.startVoice();
  expect(other.state.voice.stage).toBe("failed");
  expect(other.state.voice.error.length > 0).toBe(true);
  expect(other.state.committedText).toBe("");
  other.dispose();
});


test("voice rejects wrong native identity and a nonadvancing event without retrying", async () => {
  for (const wrongSession of [false, true]) {
    const host = new FakeHost();
    const controller = new WorkbenchController(host, () => () => {});
    const stream = controller.startVoice();
    host.voiceDelivery!({ ...host.voiceState(), session: wrongSession ? "other-owner" : host.voice.session });
    await stream;
    expect(controller.state.voice.stage).toBe("failed");
    expect(controller.state.voice.ticket).toBe("");
    expect(host.voiceWaits).toBe(1);
    expect(controller.state.committedText).toBe("");
    controller.dispose();
  }
});

test("voice refresh discards a final ticket when native settings or output invalidates it", async () => {
  const host = new FakeHost();
  const controller = new WorkbenchController(host, () => () => {});
  let finalReceived!: () => void;
  const final = new Promise<void>((resolve) => { finalReceived = resolve; });
  const stream = controller.startVoice(() => {
    if (controller.state.voice.ticket) finalReceived();
  });
  host.emitVoice({ stage: "completed", recording: false, finalText: "过期预览", ticket: "owner:1:final" });
  await final;
  host.voice = { ...host.voice, stage: "cancelled", finalText: "", ticket: "" };
  controller.adoptSnapshot(host.snapshot());
  expect(controller.state.voice.ticket).toBe("");
  controller.confirmVoice();
  expect(host.voiceConfirms).toEqual([]);
  expect(controller.state.committedText).toBe("");
  host.emitVoice({ stage: "cancelled" });
  await stream;
  controller.dispose();
});

test("dictionary polling recovers first initialization and keeps commits across generation resets", () => {
  const host = new FakeHost();
  host.frame.status = "resourceError"; host.frame.error = "missing dictionary";
  let release: string | null = null;
  const value = new WorkbenchController(Object.assign(host, {
    dictionaryUpdates: () => JSON.stringify({ phase: release ? "current" : "failed", activeReleaseId: release, policy: { automaticChecks: true, automaticInstall: false } }),
  }), () => () => {});
  value.pollDictionaryUpdates();
  expect(value.key("n")).toBe(false);
  host.frame.status = "ready"; host.frame.error = ""; release = "2026.11.13.1";
  value.pollDictionaryUpdates();
  value.select(0);
  expect(value.state.committedText).toBe("你好");
  host.frame = snapshot({ candidates: [{ text: "新版", keySpan: 1, kind: 0, source: 0, flags: 0 }] });
  release = "2026.11.13.2";
  value.pollDictionaryUpdates();
  value.select(0);
  expect(value.state.committedText).toBe("你好新版");
  expect(value.state.dictionaryUpdates?.activeReleaseId).toBe(release);
  value.dispose();
});

test("dictionary commands preserve explicit policy and stop after disposal", () => {
  const host = new FakeHost();
  const commands: string[] = [];
  const value = new WorkbenchController(Object.assign(host, {
    dictionaryUpdateCommand: (action: string, checks: boolean, install: boolean) => { commands.push(`${action}:${checks}:${install}`); return JSON.stringify({ phase: "available", policy: { automaticChecks: checks, automaticInstall: install } }); },
  }), () => () => {});
  value.dictionaryUpdate("policy", false, true);
  value.dictionaryUpdate("rollback");
  expect(commands.join(",")).toBe("policy:false:true,rollback:false:true");
  value.dispose(); value.dictionaryUpdate("check");
  expect(commands.length).toBe(2);
});

test("resource commands pass release ids and reload the library once the host has loaded them", () => {
  const host = new FakeHost();
  const commands: string[] = [];
  let loadedRevision = 0;
  let reads = 0;
  const library = host.dictionaryLibrary.bind(host);
  const state = () => JSON.stringify({ phase: "current", activeReleaseId: "2026.12.22.3", loadedRevision, policy: { automaticChecks: true, automaticInstall: false } });
  const value = new WorkbenchController(Object.assign(host, {
    dictionaryLibrary: () => { reads += 1; return library(); },
    dictionaryUpdates: state,
    dictionaryInstall: (dropped: string[]) => { commands.push(`install:${dropped.join("+")}`); return state(); },
    dictionaryResourceCommand: (action: string, id: string) => { commands.push(`${action}:${id}`); return state(); },
    dictionaryLicense: (id: string) => `license of ${id}`,
  }), () => () => {});
  value.pollDictionaryUpdates();
  const first = reads;
  value.pollDictionaryUpdates();
  expect(reads).toBe(first);
  loadedRevision = 1;
  value.pollDictionaryUpdates();
  expect(reads).toBe(first + 1);
  value.dictionaryResource("download", "moqi");
  value.dictionaryInstall(["moqi"]);
  expect(commands.join(",")).toBe("download:moqi,install:moqi");
  expect(value.dictionaryLicense("moqi")).toBe("license of moqi");
  value.dispose();
  value.dictionaryResource("remove", "moqi");
  value.dictionaryInstall([]);
  expect(commands.length).toBe(2);
});


test("eleventhItem", () => {
  const items = Array.from({ length: 11 }, (_, i) => i + 1);
  expect(candidateDigit(items, "0")).toBe(10);
  expect(candidateDigit(items.slice(0, 8), "9")).toBe(undefined);
  expect(candidateDigit(items.slice(0, 8), "0")).toBe(undefined);
});

test("shortRowKeepsIdentity", () => {
  expect(moveCandidateRow(34, 7, 37, 1)).toBe(36);
  expect(moveCandidateRow(36, 7, 37, 1)).toBe(36);
});
