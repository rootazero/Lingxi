import type {
  DesktopInfo,
  DesktopKey,
  DesktopSettings,
  DesktopSnapshot,
  AiPreferences,
  AiState,
  AiSettingsResult,
  AiSettingsUpdate,
  InputMode,
  InputState,
  WindowInput,
  LearningOperationResult,
  LearningOperationStatus,
  LearningStatistics,
  DictionaryLibrarySnapshot,
  DictionaryOperationResult,
  DictionaryOperationStatus,
  DictionaryRole,
  InfoResult,
  SettingsResult,
  SupplementalSources,
  OutputProofStatus,
  OutputSnapshot,
} from "./native";

export type WorkbenchHost = {
  snapshot(): DesktopSnapshot;
  processKey(key: DesktopKey): DesktopSnapshot;
  select(index: number): DesktopSnapshot;
  outputSnapshot(): OutputSnapshot;
  outputProof(): OutputProofStatus;
  aiPreferences(): AiPreferences;
  aiState(): AiState;
  setAiFirstRow(generation: number, count: number): void;
  advanceAi(): Promise<AiState>;
  setCloudConsent(scope: string, granted: boolean): AiSettingsResult;
  selectAi(token: string, generation: number): DesktopSnapshot;
  startRewrite(): Promise<AiState>;
  confirmRewrite(field: string, request: string): AiState;
  cancelRewrite(): AiState;
  configureAi(update: AiSettingsUpdate): AiSettingsResult;
  clearOutput(): OutputSnapshot;
  undoOutput(expectedRevision: number): boolean;
  consumeCommit(): string;
  info(): InfoResult;
  processInput(input: WindowInput): DesktopSnapshot;
  inputState(): InputState;
  setInputMode(mode: InputMode): DesktopSnapshot;
  persist(): string;
  applySettings(settings: DesktopSettings): SettingsResult;
  reloadConfig(): SettingsResult;
  supplementalSources(): SupplementalSources;
  dictionaryLibrary(): DictionaryLibrarySnapshot;
  importDictionary(role: DictionaryRole, source: string): DictionaryOperationResult;
  selectBaseDictionary(id: string): DictionaryOperationResult;
  setExtensionEnabled(id: string, enabled: boolean): DictionaryOperationResult;
  exportDictionary(id: string, destination: string, overwriteConfirmed: boolean): DictionaryOperationResult;
  learningStatistics(): LearningOperationResult;
  clearLearningStatistics(): LearningOperationResult;
  clearPersonalExpressions(): LearningOperationResult;
};

export type Scheduler = (callback: () => void, delayMs: number) => () => void;

export class WorkbenchController {
  readonly state: {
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
  };
  private cancelPersist: (() => void) | null = null;
  private disposed = false;

  constructor(
    private readonly host: WorkbenchHost,
    private readonly schedule: Scheduler = (callback, delayMs) => {
      const timer = setTimeout(callback, delayMs);
      return () => clearTimeout(timer);
    },
  ) {
    const info = host.info();
    this.state = {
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
    };
  }

  refreshMaintenance(): void {
    if (this.disposed) return;
    const library = this.host.dictionaryLibrary();
    const learning = this.host.learningStatistics();
    this.updateDictionaryLibrary(library);
    this.state.learning = learning.statistics;
    this.state.maintenanceError = [library.libraryError, learning.error].filter((error): error is string => Boolean(error)).join("\n");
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

  key(keystroke: string): boolean {

    const mapped = mapKeystroke(keystroke, this.state.snapshot.candidates.length > 0);
    if (!mapped || this.disposed || this.state.snapshot.status === "resourceError") return false;
    this.apply(this.host.processKey(mapped));
    return true;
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
    this.cancelScheduledPersist();
    this.disposed = true;
  }

  private refreshOutput(): void {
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
