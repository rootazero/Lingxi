import { decodeDictionaryUpdate } from "./dictionaryUpdates";
import type { DictionaryResourceAction, DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";
import type {
  VoiceState,
  DesktopInfo,
  DesktopKey,
  DesktopSettings,
  DesktopSnapshot,
  AiPreferences,
  AiState,
  AiSettingsResult,
  CloudCheckResult,
  AiSettingsUpdate,
  InputMode,
  InputState,
  WindowInput,
  WorkbenchHistoryResult,
  WorkbenchStatistics,
  LearningOperationResult,
  LearningOperationStatus,
  LearningStatistics,
  DictionaryLibrarySnapshot,
  DictionaryOperationResult,
  DictionaryOperationStatus,
  DictionaryRole,
  InfoResult,
  SettingsResult,
  OfflinePublicationStatus,
  SupplementalSources,
  OutputProofStatus,
  OutputSnapshot,
  PreferencesLocation,
  PreferencesLocationResult,
  UtilityToolbarAction,
} from "./native";

export type WorkbenchHost = {
  openMicrophoneSettings?(): PreferencesLocationResult;
  voiceState(): VoiceState;
  startVoice(): VoiceState;
  finishVoice(session: string): VoiceState;
  cancelVoice(session: string): VoiceState;
  closeVoice(): VoiceState;
  nextVoiceEvent(session: string, generation: string): Promise<VoiceState>;
  confirmVoice(ticket: string): VoiceState;
  snapshot(): DesktopSnapshot;
  processKey(key: DesktopKey): DesktopSnapshot;
  select(index: number): DesktopSnapshot;
  localCandidates?(generation: number, start: number, limit: number): DesktopSnapshot | null;
  selectLocalCandidate?(generation: number, index: number): DesktopSnapshot;
  setCandidatesExpanded?(generation: number, expanded: boolean): void;
  navigateCandidates?(generation: number): void;
  candidateTextKey?(text: string): string | null;
  acknowledgeCandidateInput?(input: WindowInput): boolean;
  setLookupAvailable?(available: boolean): void;
  utilityToolbarAction?(action: UtilityToolbarAction, value: string): DesktopSnapshot;
  outputSnapshot(): OutputSnapshot;
  outputProof(): OutputProofStatus;
  aiPreferences(): AiPreferences;
  cloudCheckTarget(endpoint: string, models: boolean): string;
  checkCloud(input: { endpoint: string; model: string; models: boolean; keyAction: string; key: string }): Promise<CloudCheckResult>;
  cancelCloudCheck(): void;
  aiState(): AiState;
  setAiFirstRow(generation: number, count: number): void;
  advanceAi(): Promise<AiState>;
  beginManualL2(generation: number): number | null;
  manualL2(generation: number, request: string): Promise<AiState>;
  setCloudConsent(scope: string, granted: boolean, target: string): AiSettingsResult;
  selectAi(token: string, generation: number): DesktopSnapshot;
  startRewrite(): Promise<AiState>;
  confirmRewrite(field: string, request: string): AiState;
  cancelRewrite(): AiState;
  setCandidateSlots(slots: number): AiSettingsResult;
  configureAi(update: AiSettingsUpdate): AiSettingsResult;
  clearOutput(): OutputSnapshot;
  undoOutput(expectedRevision: number): boolean;
  consumeCommit(): string;
  info(): InfoResult;
  processInput(input: WindowInput): DesktopSnapshot;
  processL2Key?(input: WindowInput, token: string, generation: number): DesktopSnapshot;
  inputState(): InputState;
  setInputMode(mode: InputMode): DesktopSnapshot;
  persist(): string;
  applySettings(settings: DesktopSettings): SettingsResult;
  reloadConfig(): SettingsResult;
  offlinePublication?(): { status: OfflinePublicationStatus };
  retryOfflinePublication?(): { status: OfflinePublicationStatus };
  openPreferencesLocation?(target: PreferencesLocation): PreferencesLocationResult;
  supplementalSources(): SupplementalSources;
  dictionaryLibrary(): DictionaryLibrarySnapshot;
  importDictionary(role: DictionaryRole, source: string): DictionaryOperationResult;
  selectBaseDictionary(id: string): DictionaryOperationResult;
  importAuxiliaryDictionary?(source: string, options: import("./native").AuxiliaryImportOptions): DictionaryOperationResult;
  selectAuxiliaryDictionary?(id: string): DictionaryOperationResult;
  removeAuxiliaryDictionary?(id: string): DictionaryOperationResult;
  setExtensionEnabled(id: string, enabled: boolean): DictionaryOperationResult;
  exportDictionary(id: string, destination: string, overwriteConfirmed: boolean): DictionaryOperationResult;
  workbenchStatistics?(): WorkbenchStatistics | null;
  workbenchHistoryStatus?(): WorkbenchHistoryResult;
  clearWorkbenchHistory?(): WorkbenchHistoryResult;
  learningStatistics(): LearningOperationResult;
  clearLearningStatistics(): LearningOperationResult;
  clearPersonalExpressions(): LearningOperationResult;
  dictionaryUpdates?(): string;
  dictionaryUpdateCommand?(action: string, checks: boolean, install: boolean): string;
  dictionaryInstall?(confirmedDropped: string[]): string;
  dictionaryResourceCommand?(action: string, id: string): string;
  dictionaryLicense?(id: string): string;
};

export type Scheduler = (callback: () => void, delayMs: number) => () => void;

export class WorkbenchController {
  readonly state: {
    voice: VoiceState;
    snapshot: DesktopSnapshot;
    output: OutputSnapshot;
    proof: OutputProofStatus;
    committedText: string;
    dictionary: DesktopInfo | null;
    startupError: string;
    persistenceError: string;
    supplementalSources: SupplementalSources;
    dictionaryLibrary: DictionaryLibrarySnapshot;
    dictionaryOperation: DictionaryOperationStatus | null;
    learning: LearningStatistics;
    learningOperation: LearningOperationStatus | null;
    maintenanceError: string;
    dictionaryUpdates: DictionaryUpdateState | null;
  };
  private cancelPersist: (() => void) | null = null;
  private disposed = false;
  private voiceEpoch = 0;

  constructor(
    private readonly host: WorkbenchHost,
    private readonly schedule: Scheduler = (callback, delayMs) => {
      const timer = setTimeout(callback, delayMs);
      return () => clearTimeout(timer);
    },
  ) {
    const info = host.info();
    this.state = {
      voice: host.voiceState(),
      snapshot: host.snapshot(),
      output: host.outputSnapshot(),
      proof: host.outputProof(),
      committedText: host.outputSnapshot().text,
      dictionary: info.error ? null : info.info,
      startupError: info.error,
      persistenceError: "",
      supplementalSources: host.supplementalSources(),
      dictionaryLibrary: host.dictionaryLibrary(),
      dictionaryOperation: null,
      learning: host.learningStatistics().statistics,
      learningOperation: null,
      maintenanceError: "",
      dictionaryUpdates: null,
    };
  }

  async startVoice(onChange: () => void = () => {}): Promise<void> {
    if (this.disposed || voiceActive(this.state.voice) || this.state.voice.ticket) return;
    const epoch = ++this.voiceEpoch;
    this.state.voice = this.host.startVoice();
    onChange();
    const session = this.state.voice.session;
    while (!this.disposed && epoch === this.voiceEpoch && (voiceActive(this.state.voice) || this.state.voice.ticket)) {
      const generation = this.state.voice.generation;
      try {
        // One native event wait; no render/timer polling or transcript delivery from JS.
        const next = await this.host.nextVoiceEvent(session, generation);
        if (this.disposed || epoch !== this.voiceEpoch) return;
        if (next.session !== session || (voiceActive(next) && BigInt(next.generation) <= BigInt(generation))) {
          this.host.closeVoice();
          this.state.voice = { ...this.state.voice, stage: "failed", recording: false, ticket: "", partial: "", finalText: "", error: "原生语音事件身份或代次无效，请重新开始" };
          onChange();
          return;
        }
        this.state.voice = next;
        onChange();
      } catch {
        if (this.disposed || epoch !== this.voiceEpoch) return;
        this.host.closeVoice();
        this.state.voice = { ...this.state.voice, stage: "failed", recording: false, ticket: "", partial: "", finalText: "", error: "原生语音事件等待失败，请重新开始" };
        onChange();
        return;
      }
    }
  }

  finishVoice(): void {
    if (this.disposed || !voiceActive(this.state.voice)) return;
    this.state.voice = this.host.finishVoice(this.state.voice.session);
  }

  cancelVoice(): void {
    if (this.disposed) return;
    ++this.voiceEpoch;
    this.state.voice = this.host.cancelVoice(this.state.voice.session);
  }

  confirmVoice(): void {
    if (this.disposed || !this.state.voice.ticket) return;
    ++this.voiceEpoch;
    this.state.voice = this.host.confirmVoice(this.state.voice.ticket);
    this.apply(this.host.snapshot());
  }

  refreshMaintenance(): void {
    if (this.disposed) return;
    const library = this.host.dictionaryLibrary();
    const learning = this.host.learningStatistics();
    this.updateDictionaryLibrary(library);
    this.state.learning = learning.statistics;
    // Without dictionaries both only repeat what the snapshot already explains.
    this.state.maintenanceError = learning.snapshot.status === "resourceError" ? ""
      : [library.libraryError, learning.error].filter((error): error is string => Boolean(error)).join("\n");
    this.apply(learning.snapshot);
  }

  applyDictionaryResult(result: DictionaryOperationResult): void {
    if (this.disposed) return;
    this.updateDictionaryLibrary(result.library);
    this.state.dictionaryOperation = { applied: result.applied, saved: result.saved, cancelled: result.cancelled, error: result.error };
    this.state.maintenanceError = result.error ?? result.library.libraryError ?? "";
    this.apply(result.snapshot);
  }

  applyLearningResult(result: LearningOperationResult): void {
    if (this.disposed) return;
    this.state.learning = result.statistics;
    this.state.learningOperation = { applied: result.applied, error: result.error };
    this.state.maintenanceError = result.error ?? "";
    this.apply(result.snapshot);
  }

  pollDictionaryUpdates(): void {
    if (this.disposed || !this.host.dictionaryUpdates) return;
    this.readDictionaryUpdates(this.host.dictionaryUpdates());
  }

  dictionaryUpdate(action: DictionaryUpdateAction, checks?: boolean, install?: boolean): void {
    if (this.disposed || !this.host.dictionaryUpdateCommand) return;
    const policy = this.state.dictionaryUpdates?.policy;
    this.readDictionaryUpdates(this.host.dictionaryUpdateCommand(action, checks ?? policy?.automaticChecks ?? true, install ?? policy?.automaticInstall ?? false));
  }

  dictionaryInstall(confirmedDropped: string[]): void {
    if (this.disposed || !this.host.dictionaryInstall) return;
    this.readDictionaryUpdates(this.host.dictionaryInstall(confirmedDropped));
  }

  dictionaryResource(action: DictionaryResourceAction, id: string): void {
    if (this.disposed || !this.host.dictionaryResourceCommand) return;
    this.readDictionaryUpdates(this.host.dictionaryResourceCommand(action, id));
  }

  dictionaryLicense(id: string): string {
    return (!this.disposed && this.host.dictionaryLicense?.(id)) || "无法读取许可证";
  }

  private readDictionaryUpdates(text: string): void {
    const previous = this.state.dictionaryUpdates;
    const update = decodeDictionaryUpdate(text);
    this.state.dictionaryUpdates = update;
    if (update.activeReleaseId && (update.activeReleaseId !== previous?.activeReleaseId || update.loadedRevision !== previous.loadedRevision)) {
      const info = this.host.info();
      this.state.dictionary = info.error ? null : info.info;
      this.state.startupError = info.error;
      this.refreshMaintenance();
    }
  }

  key(keystroke: string): boolean {

    const mapped = mapKeystroke(keystroke, this.state.snapshot.candidates.length > 0);
    if (!mapped || this.disposed || this.state.snapshot.status === "resourceError") return false;
    this.apply(this.host.processKey(mapped));
    return true;
  }

  navigateCandidates(generation: number) {
    this.host.navigateCandidates?.(generation);
    if (this.state.supplementalSources.pending) this.state.supplementalSources = this.host.supplementalSources();
  }

  select(index: number): boolean {
    if (
      this.disposed ||
      this.state.snapshot.status === "resourceError" ||
      !Number.isInteger(index) ||
      index < this.state.snapshot.windowStart ||
      index - this.state.snapshot.windowStart >= this.state.snapshot.candidates.length
    ) {
      return false;
    }
    this.apply(this.host.select(index));
    return true;
  }

  input(input: WindowInput): boolean {
    if (this.disposed || this.state.snapshot.status === "resourceError") return false;
    this.apply(this.host.processInput(input));
    return true;
  }

  setInputMode(mode: InputMode): boolean {
    if (this.disposed || this.state.snapshot.status === "resourceError") return false;
    this.apply(this.host.setInputMode(mode));
    return true;
  }

  inputState(): InputState {
    return this.host.inputState();
  }

  clearCommitted(): void {
    this.host.clearOutput();
    this.refreshOutput();
  }

  undoCommitted(): boolean {
    const applied = this.host.undoOutput(this.state.output.revision);
    this.refreshOutput();
    return applied;
  }

  adoptSnapshot(snapshot: DesktopSnapshot): void {
    this.apply(snapshot);
  }

  focusLost(): void {
    if (this.disposed) return;
    this.apply(this.host.processInput({
      phase: "focus_lost",
      logicalKey: "",
      decodedText: "",
      shift: false,
      ctrl: false,
      alt: false,
      meta: false,
      capsLock: false,
      altGr: false,
      repeat: false,
    }));
  }

  blur(): void {
    if (this.disposed) return;
    this.apply(this.host.processKey(namedKey("Escape")));
    this.flushPersistence();
  }

  flushPersistence(): void {
    this.cancelScheduledPersist();
    if (this.disposed) return;
    this.state.persistenceError = this.host.persist();
  }

  dispose(): void {
    ++this.voiceEpoch;
    this.host.closeVoice();
    this.cancelScheduledPersist();
    this.disposed = true;
  }

  private refreshOutput(): void {
    this.state.voice = this.host.voiceState();
    this.state.output = this.host.outputSnapshot();
    this.state.proof = this.host.outputProof();
    this.state.committedText = this.state.output.text;
  }

  private updateDictionaryLibrary(library: DictionaryLibrarySnapshot): void {
    const previous = this.state.dictionaryLibrary;
    this.state.dictionaryLibrary = library;
    const extensions = library.enabledExtensionIds;
    if (library.effectiveBaseId !== previous.effectiveBaseId ||
      extensions.length !== previous.enabledExtensionIds.length ||
      extensions.some((id, index) => id !== previous.enabledExtensionIds[index])) {
      const info = this.host.info();
      this.state.dictionary = info.error ? null : info.info;
    }
  }

  private apply(snapshot: DesktopSnapshot): void {
    const becameIdle = this.state.snapshot.rawInput.length > 0 && snapshot.rawInput.length === 0;
    this.state.snapshot = snapshot;
    this.refreshOutput();
    this.state.supplementalSources = this.host.supplementalSources();
    if (becameIdle) {
      this.updateDictionaryLibrary(this.host.dictionaryLibrary());
      this.state.learning = this.host.learningStatistics().statistics;
    }
    const commit = this.host.consumeCommit();
    if (commit) this.schedulePersist();
  }

  private schedulePersist(): void {
    this.cancelScheduledPersist();
    this.cancelPersist = this.schedule(() => {
      this.cancelPersist = null;
      if (!this.disposed) this.state.persistenceError = this.host.persist();
    }, 2000);
  }

  private cancelScheduledPersist(): void {
    this.cancelPersist?.();
    this.cancelPersist = null;
  }
}

export function mapKeystroke(
  keystroke: string,
  hasCandidates: boolean,
): DesktopKey | null {
  const parts = keystroke.toLowerCase().split("+");
  const key = parts.at(-1) ?? "";
  const modifiers = new Set(parts.slice(0, -1));
  if (modifiers.has("ctrl") || modifiers.has("alt") || modifiers.has("meta")) {
    return null;
  }
  const shift = modifiers.has("shift");
  if (key === "enter") return { ...namedKey("Enter"), shift };
  if (key === "space") return { ...namedKey(" "), shift };
  if (shift && key !== "tab") return null;
  if (key === "tab") return { ...namedKey("Tab"), shift };
  if (key === "backspace") return namedKey("Backspace");
  if (key === "escape") return namedKey("Escape");
  if (key === "left") return namedKey("ArrowLeft");
  if (key === "right") return namedKey("ArrowRight");
  if (key === "up") return namedKey("ArrowUp");
  if (key === "down") return namedKey("ArrowDown");
  if (key === "pageup") return namedKey("PageUp");
  if (key === "pagedown") return namedKey("PageDown");
  const aliases: Record<string, string> = {
    minus: "-",
    plus: "=",
    bracketleft: "[",
    bracketright: "]",
  };
  const character = aliases[key] ?? key;
  if (character.length !== 1 || character < " " || character > "~") return null;
  if (
    hasCandidates &&
    (["-", "=", "[", "]"].includes(character) || /^[1-9]$/.test(character))
  ) {
    return { key: character, text: character, shift: false, ctrl: false, alt: false };
  }
  return { key: "char", text: character, shift: false, ctrl: false, alt: false };
}

function namedKey(key: string): DesktopKey {
  return { key, text: key === " " ? " " : "", shift: false, ctrl: false, alt: false };
}

function voiceActive(state: VoiceState): boolean {
  return state.stage === "preparing" || state.stage === "capturing" || state.stage === "finalizing";
}

export function candidateDigit<T>(items: readonly T[], key: string): T | undefined {
  return /^[0-9]$/.test(key) ? items[key === "0" ? 9 : Number(key) - 1] : undefined;
}

export function moveCandidateRow(index: number, columns: number, count: number, delta: number): number {
  const row = Math.floor(index / columns) + delta;
  if (row < 0 || row * columns >= count) return index;
  return Math.min(count - 1, row * columns + index % columns);
}
