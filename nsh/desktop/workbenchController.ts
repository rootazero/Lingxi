import { decodeDictionaryUpdate } from "./dictionaryUpdates";
import type { DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";
import type {
  DesktopInfo,
  DesktopKey,
  DesktopSettings,
  DesktopSnapshot,
  InfoResult,
  SettingsResult,
} from "./native";

export type WorkbenchHost = {
  snapshot(): DesktopSnapshot;
  processKey(key: DesktopKey): DesktopSnapshot;
  select(index: number): DesktopSnapshot;
  info(): InfoResult;
  persist(): string;
  applySettings(settings: DesktopSettings): SettingsResult;
  reloadConfig(): SettingsResult;
  dictionaryUpdates?(): string;
  dictionaryUpdateCommand?(action: string, checks: boolean, install: boolean): string;
};

export type Scheduler = (callback: () => void, delayMs: number) => () => void;

export class WorkbenchController {
  readonly state: {
    snapshot: DesktopSnapshot;
    committedText: string;
    dictionary: DesktopInfo | null;
    startupError: string;
    persistenceError: string;
    dictionaryUpdates: DictionaryUpdateState | null;
  };
  private committedGeneration = -1;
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
      committedText: "",
      dictionary: info.error ? null : info.info,
      startupError: info.error,
      persistenceError: "",
      dictionaryUpdates: null,
    };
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

  private readDictionaryUpdates(text: string): void {
    const previous = this.state.dictionaryUpdates?.activeReleaseId;
    const update = decodeDictionaryUpdate(text);
    this.state.dictionaryUpdates = update;
    if (update.activeReleaseId && update.activeReleaseId !== previous) {
      const info = this.host.info();
      this.state.dictionary = info.error ? null : info.info;
      this.state.startupError = info.error;
      this.committedGeneration = -1;
      this.apply(this.host.snapshot());
    }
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
      index < 0 ||
      index >= this.state.snapshot.candidates.length
    ) {
      return false;
    }
    this.apply(this.host.select(index));
    return true;
  }

  clearCommitted(): void {
    this.state.committedText = "";
  }

  adoptSnapshot(snapshot: DesktopSnapshot): void {
    this.apply(snapshot);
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

  private apply(snapshot: DesktopSnapshot): void {
    this.state.snapshot = snapshot;
    if (
      snapshot.commit &&
      snapshot.generation !== this.committedGeneration
    ) {
      this.state.committedText += snapshot.commit;
      this.committedGeneration = snapshot.generation;
      this.schedulePersist();
    }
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
