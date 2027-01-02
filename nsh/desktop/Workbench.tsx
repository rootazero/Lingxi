import type { KeyEvent } from "nsh";
import { computed, cleanup, effect, keymap, signal, Scroll, Text, untracked, View } from "nsh";
import { Button, Input, MenuBar, TitleBar } from "nsh/base";
import { currentWindow, Menu, Window } from "nsh/desktop";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement, LibraryDialog, OwnedWindowInput } from "./native";
import type { WorkbenchHistoryResult, WorkbenchStatistics } from "./native";
import { Preferences } from "./Preferences";
import { activeTheme } from "./theme";
import { candidateDigit, moveCandidateRow, WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import type {
  VoiceState,
  DesktopSettings,
  DesktopSnapshot,
  AiPreferences,
  AiProvider,
  AiSettingsDraft,
  CloudCheckResult,
  AiSettingsUpdate,
  AiWord,
  DictionaryRole,
  AuxiliaryImportOptions,
  LibraryDialogOperation,
  LibraryDialogResult,
  InputMode,
  SupplementalSources,
  WindowInput,
  UtilityToolbarAction,
} from "./native";

function aiSettingsDraft(preferences: AiPreferences): AiSettingsDraft {
  const provider: AiProvider = preferences.provider === "cloud" ? "cloud" : "local";
  return {
    ...preferences,
    provider,
    cloudKey: "",
    cloudKeyAction: "keep",
  };
}

import { voiceStatus } from "./voiceStatus";
import type { DictionaryResourceAction, DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

function normalizeSelectionThreshold(settings: DesktopSettings): DesktopSettings {
  const value = settings.selectionThreshold;
  return Number.isInteger(value) && value >= 0 && value <= 4 ? settings : { ...settings, selectionThreshold: 2 };
}

function editingText(snapshot: DesktopSnapshot): string {
  const kind = snapshot.preedit.some((item) => item.kind === 2) ? 2 : 1;
  return snapshot.preedit.filter((item) => item.kind === kind).map((item) => item.text).join("") || snapshot.rawInput;
}

const keys = [
  ..."abcdefghijklmnopqrstuvwxyz".split(""),
  ..."0123456789".split(""),
  "minus", "plus", "[", "]", "\\", ";", "'", ",", ".", "/", "`",
  "backspace", "enter", "escape", "tab", "space",
  "up", "down", "left", "right", "pageup", "pagedown",
  "shift+tab", "shift+enter", "shift+space",
  "ctrl+a", "alt+a", "ctrl+/",
];

function WindowTitle(props: { title: string; showMenu?: boolean }) {
  const theme = computed(activeTheme);
  const menuItem = () => `text-[13px] text-[${theme().settingsText}] px-3 py-1 rounded border border-transparent
    hover:bg-[${theme().navigationSelectedBackground}] focus:border-[${theme().focusRing}]`;
  return (
    <TitleBar testID={props.title} style={{ backgroundColor: theme().settingsBackground }}>
      <Text style={{ marginHorizontal: 16, fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>{props.title}</Text>
      <If when={props.showMenu}>
        <MenuBar
          accessibilityLabel="应用菜单"
          titleClass={`${menuItem()} aria-expanded:bg-[${theme().navigationSelectedBackground}]`}
          popupClass={`w-56 p-1 rounded border border-[${theme().controlBorder}] bg-[${theme().settingsBackground}]`}
          itemClass={`${menuItem()} disabled:opacity-50`}
          shortcutClass={`text-[12px] text-[${theme().settingsSecondaryText}]`}
          separatorClass={`h-px my-1 bg-[${theme().divider}]`}
        />
      </If>
    </TitleBar>
  );
}

export function Workbench(props: {
  host: WorkbenchHost;
  settings: DesktopSettings;
  initialPersistenceError?: string;
  initialPreviewOpen?: boolean;
  /** Only the application entry point supplies the system shell action. */
  onOpenLocation?: Parameters<typeof Preferences>[0]["onOpenLocation"];
  /** Test-controlled capture seam; production defaults to the native owned component. */
  capture?: typeof OwnedWindowInput;
  /** Test-controlled dialog seam; production defaults to the native owned component. */
  libraryDialog?: typeof LibraryDialog;
}) {
  const host = props.host;
  const settings = signal(normalizeSelectionThreshold(props.settings));
  const aiPreferences = signal<AiPreferences>(host.aiPreferences());
  const aiDraft = signal<AiSettingsDraft>(aiSettingsDraft(aiPreferences()));
  const checkResult = signal<CloudCheckResult>({ models: [], message: "" });
  const checking = signal(false);
  let checkRevision = 0;
  function cancelCloudCheck() {
    checkRevision++;
    if (checking()) host.cancelCloudCheck();
    checking.set(false);
    checkResult.set({ models: [], message: "" });
  }

  async function checkCloud(models: boolean) {
    if (checking()) return;
    const draft = aiDraft();
    const revision = ++checkRevision;
    checking.set(true);
    checkResult.set({ models: [], message: "正在检查…" });
    try {
      const result = await host.checkCloud({ models, endpoint: draft.cloudEndpoint, model: draft.cloudModel,
        keyAction: draft.cloudKeyAction, key: draft.cloudKey });
      if (!alive || revision !== checkRevision) return;
      if (models && result.autoFill && result.models.length === 1) aiDraft.set({ ...aiDraft(), cloudModel: result.models[0] });
      checkResult.set(result);
    } catch {
      if (alive && revision === checkRevision) checkResult.set({ models: [], message: "检查失败，请稍后重试。" });
    } finally {
      if (alive && revision === checkRevision) checking.set(false);
    }
  }
  const aiSaveStatus = signal<{ saved: boolean; message: string; scope?: "master" | "l2" | "l3" | "all" }>({ saved: false, message: "" });
  const aiState = signal(host.aiState());
  const aiBridgeError = signal("");
  const rewriteBusy = signal(false);
  let alive = true;
  const snapshot = signal(host.snapshot());
  const committedText = signal("");
  const persistenceError = signal("");
  const settingsError = signal(props.initialPersistenceError ?? "");
  const offlinePublication = signal(host.offlinePublication?.().status ?? "unavailable");

  function retryOfflinePublication() {
    offlinePublication.set(host.retryOfflinePublication?.().status ?? "unavailable");
  }
  const inputPreviewOpen = signal(props.initialPreviewOpen ?? false);
  const inputPreviewFocused = signal(false);
  const captureEnabled = signal(false);
  const captureRequested = signal(false);
  let captureGeneration = 0;
  const captureError = signal("");
  const controller = new WorkbenchController(host, (callback, delayMs) => {
    const timer = setTimeout(() => {
      callback();
      persistenceError.set(controller.state.persistenceError);
    }, delayMs);
    return () => clearTimeout(timer);
  });
  const voice = signal(controller.state.voice);
  committedText.set(controller.state.committedText);
  function requestNativeCapture() {
    if (!inputPreviewOpen() || !inputPreviewFocused() || captureRequested() || captureEnabled()) return;
    releaseKeymap();
    captureError.set("");
    captureEnabled.set(false);
    captureGeneration += 1;
    captureRequested.set(true);
  }
  const dictionary = signal(controller.state.dictionary);
  const dictionaryUpdates = signal<DictionaryUpdateState | null>(null);

  const lookupFeedback = signal<{ generation: number; message: string; request?: string; polled?: boolean } | null>(null);
  const manualGeneration = signal<number | null>(null);
  const canLookup = () => !localView() && aiState().lookupAvailable !== false && inputPreviewFocused() && snapshot().preedit.length > 0 && inputState().mode === "chinese";
  function lookupMessage() {
    if (localView()) return "当前无法补查";
    const feedback = lookupFeedback();
    if (feedback?.generation === snapshot().generation) return feedback.message;
    return inputPreviewFocused() && snapshot().preedit.length && !canLookup() ? "当前无法补查" : "";
  }
  function manualLookup() {
    if (!canLookup()) return;
    const generation = snapshot().generation;
    let action: number | null;
    try { action = host.beginManualL2(generation); }
    catch { lookupFeedback.set({ generation, message: "补查失败" }); return; }
    if (action === 1 || action === 2 || action === 3) manualGeneration.set(generation);
    if (action !== 1 && action !== 2) {
      lookupFeedback.set(action === 3 ? null : { generation, message: action === 0 ? "当前无法补查" : "补查失败" });
      return;
    }
    const request = host.aiState().lookupRequest;
    lookupFeedback.set({ generation, request, message: "正在补查" });
    if (action === 1) void host.manualL2(generation, request).then(refreshNativeAi, refreshNativeAi);
  }

  function finishLookup(polled = false) {
    const feedback = lookupFeedback();
    if (!feedback) return;
    if (!inputPreviewFocused() || feedback.generation !== snapshot().generation) {
      lookupFeedback.set(null);
    } else if (!feedback.request) {
      if (polled) lookupFeedback.set(feedback.polled ? null : { ...feedback, polled: true });
    } else {
      const state = aiState();
      const outcome = state.lookupRequest === feedback.request ? state.lookupOutcome : "unavailable";
      if (outcome === "pending") return;
      const message = outcome === "unchanged" ? "没有新增" : outcome === "failed" ? "补查失败" : "当前无法补查";
      lookupFeedback.set(outcome === "displayed" ? null : { generation: feedback.generation, message, polled });
      if (outcome === "unchanged") {
        void host.advanceAi().then(refreshNativeAi, refreshNativeAi);
      }
    }
  }

  const heldChoices = new Set<string>();
  function releaseNativeCapture(keepLocalExpansion = false) {
    heldChoices.clear();
    lookupFeedback.set(null);
    manualGeneration.set(null);
    highlightedAi.set(null);
    if (!keepLocalExpansion) resetGrid();
    captureGeneration += 1;
    releaseKeymap();
    captureEnabled.set(false);
    captureRequested.set(false);
    controller.focusLost();
    if (keepLocalExpansion && grid()?.frame.generation !== controller.state.snapshot.generation) resetGrid();
  }

  const voiceShortcut = () => settings().voice?.windowsPreviewKey === "F9" ? "F9" : "F8";
  const shortcutFeedback = signal("");
  let heldVoiceKey = "";
  let voiceTargetFocused = false;
  function enterVoiceTarget() {
    voiceTargetFocused = true;
  }
  function leaveVoiceTarget() {
    voiceTargetFocused = false;
    cancelHeldVoice();
  }
  function cancelHeldVoice() {
    if (!heldVoiceKey) return;
    heldVoiceKey = "";
    controller.cancelVoice();
    shortcutFeedback.set("按住说话已取消，请重新按键。");
    if (alive) synchronize(false);
  }
  function pressVoiceKey(event: Pick<KeyEvent, "key" | "modifiers" | "repeat" | "isComposing">) {
    if (!inputPreviewFocused() || !inputPreviewOpen() || !voiceTargetFocused) return;
    if (event.key !== voiceShortcut() || event.repeat || heldVoiceKey || event.isComposing) return;
    if (Object.values(event.modifiers).some(Boolean) || keys.includes(event.key.toLowerCase())) {
      shortcutFeedback.set("快捷键冲突，请单独按下语音快捷键或改用手动录音。");
      return;
    }
    if (settings().voice?.enabled === false || settings().privacyMode) {
      shortcutFeedback.set("语音输入已关闭或处于隐私模式。");
      return;
    }
    if (voice().ticket || ["preparing", "capturing", "finalizing"].includes(voice().stage)) {
      shortcutFeedback.set("请先结束当前录音或处理语音预览。");
      return;
    }
    shortcutFeedback.set("");
    heldVoiceKey = event.key;
    void controller.startVoice(() => { if (alive) synchronize(false); });
  }
  function releaseVoiceKey(event: Pick<KeyEvent, "key" | "cancelled">) {
    if (!heldVoiceKey || event.key !== heldVoiceKey) return;
    if (event.cancelled || event.key !== voiceShortcut()) { cancelHeldVoice(); return; }
    heldVoiceKey = "";
    controller.finishVoice();
    synchronize(false);
  }

  function focusPreviewInput() {
    focusCompositionInput();
    // An explicit click can arrive after Win32 has completed a foreground change
    // that raced the first capture installation. The native proof still applies.
    if (captureError() === "owned_window_not_foreground") requestNativeCapture();
  }

  function setPreviewFocused(focused: boolean) {
    if (!focused) cancelHeldVoice();
    if (inputPreviewFocused() === focused) return false;
    inputPreviewFocused.set(focused);
    if (focused) requestNativeCapture();
    else releaseNativeCapture();
    return true;
  }

  let releaseKeymap = () => {};
  cleanup(() => {
    cancelCloudCheck();
    alive = false;
    clearTimeout(dictionaryTimer);
    setPreviewFocused(false);
    releaseKeymap();
    host.cancelRewrite();
    controller.dispose();
  });
  function bindFallbackKeymap() {
    releaseKeymap();
    if (!inputPreviewOpen() || !inputPreviewFocused() || captureRequested() || captureEnabled()) return;
    const unbind = keys.filter(key => key !== "ctrl+/" || canLookup()).map((keystroke) => keymap.bind(keystroke, (event) => {
      if (keystroke === "ctrl+/") { manualLookup(); return; }
      lookupFeedback.set(null);
      if (candidateKey(keystroke)) return;
      if (["tab", "shift+tab", "left", "right", "space"].includes(keystroke)) {
        const space = keystroke === "space";
        const move = supplementMove(keystroke === "left" || keystroke === "shift+tab", space);
        if (move) {
          if (space) chooseAi(move.target);
          else highlightedAi.set(move.highlight);
          return;
        }
        if (space && highlightedAi()) {
          highlightedAi.set(null);
          return;
        }
      }
      highlightedAi.set(null);
      controller.key(event.keystroke);
      synchronize();
    }, { when: "always" }));
    releaseKeymap = () => {
      unbind.forEach((remove) => remove());
      releaseKeymap = () => {};
    };
  }

  effect(() => {
    const open = inputPreviewOpen();
    const focused = inputPreviewFocused();
    const requested = captureRequested();
    const enabled = captureEnabled();
    releaseKeymap();
    if (open && focused && !requested && !enabled) bindFallbackKeymap();
    return () => releaseKeymap();
  });

  function handleCaptureStatus(status: { session: number; available: boolean; error: string }) {
    if (status.session !== captureGeneration || !captureRequested()) return;
    if (status.available) {
      captureError.set("");
      captureEnabled.set(true);
      return;
    }
    captureError.set(status.error);
    // Retrying fallback capture after a click does not mean the preview lost focus.
    const keepLocalExpansion = status.error === "owned_window_not_foreground" && !captureEnabled()
      && inputPreviewOpen() && inputPreviewFocused() && expanded();
    releaseNativeCapture(keepLocalExpansion);
  }

  const inputState = signal(controller.inputState());
  const supplementalSources = signal<SupplementalSources>(controller.state.supplementalSources);
  let focusCompositionInput = () => {};
  const windowRef = currentWindow();
  const candidateContainerWidth = signal<number | undefined>(undefined);
  const highlightedAi = signal<AiWord | null>(null);
  let lastVisibleL1 = -1;
  let visibleSupplements: AiWord[] = [];
  function sameAiWord(first: AiWord, second: AiWord) {
    return first.token === second.token && first.generation === second.generation;
  }
  function supplementMove(backwards: boolean, space: boolean) {
    const frame = snapshot();
    const focused = highlightedAi();
    const supplements = visibleSupplements.filter(word => word.generation === frame.generation
      && aiState().words.some(current => sameAiWord(word, current)));
    const selected = focused ? supplements.findIndex(word => sameAiWord(word, focused)) : -1;
    if (selected < 0 && (space || backwards || frame.highlight !== lastVisibleL1 || !supplements.length)) return null;
    const next = space ? -1 : Math.min(selected + (backwards ? -1 : 1), supplements.length - 1);
    const target = space ? supplements[selected] : supplements[Math.max(0, next)];
    return { target, highlight: next >= 0 ? target : null };
  }
  function reportCandidateNavigation(lastL1: number, supplements: AiWord[]) {
    lastVisibleL1 = lastL1;
    visibleSupplements = supplements;
  }
  const grid = signal<{ frame: DesktopSnapshot; expanded: boolean; navigated: boolean; firstRow: number } | null>(null);
  const localView = () => grid()?.frame.generation === snapshot().generation ? grid() : null;
  const expanded = () => localView()?.expanded === true;
  const candidateFrame = () => localView()?.frame ?? snapshot();
  let visibleIndices: number[] = [];
  let columns = 0;
  let firstRow = 0;
  function resetGrid() {
    const current = grid();
    if (current?.expanded) host.setCandidatesExpanded?.(current.frame.generation, false);
    grid.set(null);
    highlightedAi.set(null);
  }

  function extendGrid(frame: DesktopSnapshot, required: number) {
    while (frame.hasMore && frame.candidates.length < required) {
      const start = frame.windowStart + frame.candidates.length;
      const next = host.localCandidates?.(frame.generation, start, 40);
      if (!next || next.generation !== frame.generation || next.windowStart !== start || !next.candidates.length) break;
      frame = { ...frame, candidates: [...frame.candidates, ...next.candidates], hasMore: next.hasMore };
    }
    return frame;
  }

  let lastLocal: DesktopSnapshot | undefined;
  let openingColumns = 0;
  function toggleGrid(open: boolean) {
    const current = localView();
    const frame = candidateFrame();
    highlightedAi.set(null);
    lookupFeedback.set(null);
    host.setCandidatesExpanded?.(frame.generation, open);
    if (open) {
      openingColumns = columns;
      const slice = current?.frame ?? host.localCandidates?.(frame.generation, frame.windowStart, 40);
      const retained = lastLocal?.generation === frame.generation && lastLocal.windowStart === frame.windowStart ? lastLocal : null;
      const local = slice && slice.generation === frame.generation && slice.windowStart === frame.windowStart ? slice
        : !aiState().promoted ? frame : retained ?? { ...frame, candidates: [], hasMore: false };
      grid.set({ frame: extendGrid(local, (firstRow + 5) * columns), expanded: true, firstRow,
        navigated: current?.navigated ?? false });
    } else if (current && (current.navigated || (columns > 0 && openingColumns !== columns))) {
      if (!current.navigated) controller.navigateCandidates(frame.generation);
      grid.set({ ...current, navigated: true, expanded: false });
    } else grid.set(null);
    if (!open && !grid()) {
      controller.adoptSnapshot(host.snapshot());
      snapshot.set(controller.state.snapshot);
    }
    aiState.set(host.aiState());
    // Disclosure restores text focus. Only an explicit input click should retry failed capture here.
    focusCompositionInput();
  }

  const primaryIndex = () => aiState().promoted ? aiState().promotionIndex ?? -1 : -1;
  function choosePromoted(token: string, generation: number) {
    if (localView() || !host.selectPromoted || !visibleIndices.includes(primaryIndex())
      || generation !== snapshot().generation || token !== aiState().promotionToken) return;
    highlightedAi.set(null);
    controller.adoptSnapshot(host.selectPromoted(token, generation));
    synchronize();
    focusPreviewInput();
  }

  function chooseLocal(index: number) {
    const frame = candidateFrame();
    if (!visibleIndices.includes(index) || frame.status === "resourceError"
      || (!localView() && index === primaryIndex())) return;
    highlightedAi.set(null);
    if (localView() && host.selectLocalCandidate) {
      controller.adoptSnapshot(host.selectLocalCandidate(frame.generation, index));
    } else controller.select(index);
    synchronize();
    focusPreviewInput();
  }

  function chooseAi(word: AiWord) {
    if (localView() || !visibleSupplements.some(item => sameAiWord(item, word))
      || !aiState().words.some(item => sameAiWord(item, word))) return;
    highlightedAi.set(null);
    controller.adoptSnapshot(host.selectAi(word.token, word.generation));
    synchronize();
    focusPreviewInput();
  }

  function candidateKey(key: string, input?: WindowInput) {
    const view = candidateFrame();
    if (snapshot().utilityToolbar || !view.preedit.length || inputState().mode !== "chinese" || view.status === "resourceError") return false;
    const text = key === "minus" ? "-" : key === "plus" ? "=" : key === "space" ? " " : key;
    if (host.candidateTextKey && /^[0-9 =\[\]-]$/.test(text)) {
      const resolved = host.candidateTextKey(text);
      if (!resolved) return false;
      key = resolved;
    }
    const acknowledge = () => !input || !host.acknowledgeCandidateInput || host.acknowledgeCandidateInput(input);
    let current = localView();
    const empty = !view.candidates.length;
    if (current?.expanded && (text === "]" || (key === "up" && (empty || (view.windowStart === 0 && view.highlight < columns))))) {
      if (acknowledge()) toggleGrid(false);
      return true;
    }
    if (current?.expanded && empty && (/^[0-9]$/.test(key) || key === "space")) {
      acknowledge();
      return true;
    }
    if (!visibleIndices.length || !columns) return false;
    const horizontal = settings().candidateOrientation !== "vertical";
    if (horizontal) {
      // The host gates configured punctuation. Horizontal brackets depend on the current view.
      if (!current?.expanded && (key === "down" || text === "[")) {
        if (!view.hasMore && view.candidates.length <= columns) return false;
        if (acknowledge()) toggleGrid(true);
        return true;
      }
      if (text === "[" || text === "=") key = "pagedown";
      if (text === "]" || text === "-") key = "pageup";
    }
    const confirmChoice = () => {
      if (!acknowledge() || input?.repeat) return false;
      if (input?.phase === "text") heldChoices.add(input.decodedText);
      return true;
    };
    const chooseIndex = (index: number) => {
      if (!current && index === primaryIndex()) {
        const token = aiState().promotionToken;
        if (token) choosePromoted(token, snapshot().generation);
      } else chooseLocal(index);
    };
    if (/^[0-9]$/.test(key)) {
      if (!confirmChoice()) return true;
      const frame = candidateFrame();
      const start = frame.windowStart + Math.floor((frame.highlight - frame.windowStart) / columns) * columns;
      const targets: (number | AiWord)[] = expanded()
        ? visibleIndices.filter(index => index >= start && index < start + columns)
        : [...visibleIndices, ...visibleSupplements];
      const target = candidateDigit(targets, key);
      if (typeof target === "number") chooseIndex(target);
      else if (target) chooseAi(target);
      return true;
    }
    if (!current && horizontal && host.localCandidates
      && (key === "up" || key === "pageup" || key === "pagedown" || ((key === "right" || key === "tab")
        && snapshot().highlight === lastVisibleL1 && !visibleSupplements.length))) {
      const frame = host.localCandidates(snapshot().generation, snapshot().windowStart, 40);
      if (frame && (frame.windowStart > 0 || frame.candidates.length > columns)) current = { frame, expanded: false, navigated: false, firstRow: 0 };
    }
    if (key === "space" && (current || (aiState().addedFirst && !highlightedAi() && snapshot().highlight === primaryIndex()))) {
      if (confirmChoice()) chooseIndex(candidateFrame().highlight);
      return true;
    }
    if (!current) return false;
    if (!["down", "up", "left", "right", "tab", "shift+tab", "pageup", "pagedown"].includes(key)) return false;
    if (!acknowledge()) return true;
    const delta = ["up", "left", "shift+tab", "pageup"].includes(key) ? -1 : 1;
    const page = key.startsWith("page");
    const step = page && current.expanded ? 5 : 1;
    let frame = current.frame;
    if (delta < 0 && frame.windowStart > 0 && frame.highlight - frame.windowStart < columns * step) {
      const previous = Math.max(0, frame.windowStart - step * columns);
      const prefix = host.localCandidates?.(frame.generation, previous, frame.windowStart - previous);
      if (prefix && prefix.candidates.length === frame.windowStart - previous) {
        frame = { ...frame, windowStart: previous, candidates: [...prefix.candidates, ...frame.candidates] };
      }
    }
    const index = frame.highlight - frame.windowStart;
    frame = extendGrid(frame, index + columns * (step + 5) + 1);
    const count = frame.candidates.length;
    const next = page || key === "up" || key === "down"
      ? moveCandidateRow(index, columns, count, delta * Math.min(step, delta > 0
        ? Math.floor((count - 1) / columns) - Math.floor(index / columns) : Math.floor(index / columns)))
      : Math.min(count - 1, Math.max(0, index + delta));
    if (next === index) return true;
    controller.navigateCandidates(frame.generation);
    supplementalSources.set(controller.state.supplementalSources);
    const row = Math.floor(next / columns);
    grid.set({ expanded: current.expanded, navigated: true,
      firstRow: current.expanded ? Math.max(row - 4, Math.min(row, firstRow)) : row,
      frame: { ...frame, highlight: frame.windowStart + next } });
    aiState.set(host.aiState());
    return true;
  }

  effect(() => { captureEnabled(); host.setLookupAvailable?.(canLookup()); });
  effect(() => {
    if (settings().candidateOrientation === "vertical" && grid()) resetGrid();
  });
  const dictionaryLibrary = signal(controller.state.dictionaryLibrary);
  const dictionaryOperation = signal(controller.state.dictionaryOperation);
  const learning = signal(controller.state.learning);
  const learningOperation = signal(controller.state.learningOperation);
  const history = signal<WorkbenchHistoryResult | null>(null);
  const statistics = signal<WorkbenchStatistics | null>(null);
  const maintenanceError = signal(controller.state.maintenanceError);
  type PickerDetails = { role?: DictionaryRole; id?: string; auxiliary?: AuxiliaryImportOptions };
  const picker = signal<(PickerDetails & { token: number; operation: LibraryDialogOperation }) | null>(null);
  const pendingExport = signal<{ token: number; id: string; destination: string } | null>(null);
  let nextPickerToken = 0;

  const slotStatus = signal({ message: "", retry: false });
  function changeCandidateSlots(slots: number) {
    const result = host.setCandidateSlots(slots);
    if (result.saved) {
      const replacementSlots = result.preferences.replacementSlots;
      aiPreferences.set({ ...aiPreferences(), replacementSlots });
      aiDraft.set({ ...aiDraft(), replacementSlots });
      controller.adoptSnapshot(host.snapshot());
      synchronize();
    }
    slotStatus.set({
      message: !result.saved ? `保存失败：${result.error}` : result.error
        ? `AI 补充候选数已保存，当前宿主未应用。重启后生效。${result.error}` : "",
      retry: result.saved && Boolean(result.error),
    });
  }

  function updateAiDraft(patch: Partial<AiSettingsDraft>) {
    if (patch.cloudEndpoint !== undefined || patch.cloudKey !== undefined || patch.cloudModel !== undefined) cancelCloudCheck();
    const resetKey = patch.cloudEndpoint !== undefined && patch.cloudEndpoint !== aiDraft().cloudEndpoint;
    aiDraft.set({ ...aiDraft(), ...patch, ...(resetKey ? { cloudKey: "", cloudKeyAction: "keep" as const } : {}) });
    if (patch.masterEnabled !== undefined) saveAiSettings("master");
    if (patch.l3AutoConsent !== undefined) saveAiSettings("l3");
  }

  function saveAiSettings(scope: "master" | "l2" | "l3" | "all") {
    cancelCloudCheck();
    const currentDraft = aiDraft();
    const saved = aiPreferences();
    // Saving L2 must not send unsaved endpoint or credential edits to the native store.
    const draft = scope === "all" ? currentDraft : scope === "l2" ? {
      ...currentDraft,
      l3AutoConsent: saved.l3AutoConsent,
      cloudEndpoint: saved.cloudEndpoint,
      cloudModel: saved.cloudModel,
      cloudKeyAction: "keep" as const,
      cloudKey: "",
    } : {
      ...aiSettingsDraft(saved),
      masterEnabled: scope === "master" ? currentDraft.masterEnabled : saved.masterEnabled,
      l3AutoConsent: scope === "l3" ? currentDraft.l3AutoConsent : saved.l3AutoConsent,
    };
    const update: AiSettingsUpdate = {
      masterEnabled: draft.masterEnabled,
      l2Enabled: draft.l2Enabled,
      l3AutoConsent: draft.l3AutoConsent,
      provider: draft.provider,
      replacementSlots: aiPreferences().replacementSlots,
      localEndpoint: draft.localEndpoint,
      localModel: draft.localModel,
      cloudEndpoint: draft.cloudEndpoint,
      cloudModel: draft.cloudModel,
      responseSpeed: draft.responseSpeed,
      cloudKeyAction: draft.cloudKeyAction,
      cloudKey: draft.cloudKey,
    };
    const result = host.configureAi(update);
    controller.adoptSnapshot(host.snapshot());
    synchronize();
    aiPreferences.set(result.preferences);
    if (!result.saved) {
      if (scope === "all") {
        aiDraft.set({ ...currentDraft, cloudKey: "", cloudKeyAction: "keep", hasCloudKey: result.preferences.hasCloudKey });
      }
      if (scope === "master" || scope === "l3") {
        aiDraft.set({
          ...currentDraft,
          masterEnabled: result.preferences.masterEnabled,
          l3AutoConsent: result.preferences.l3AutoConsent,
        });
      }
      const retryKey = draft.cloudKeyAction === "replace" ? " 如需替换密钥，请重新输入。" : "";
      aiSaveStatus.set({ saved: false, message: `保存失败：${result.error}${retryKey}`, scope });
      return;
    }
    const refreshed = aiSettingsDraft(result.preferences);
    if (scope === "master" || scope === "l3") {
      aiDraft.set({
        ...currentDraft,
        masterEnabled: refreshed.masterEnabled,
        l3AutoConsent: refreshed.l3AutoConsent,
      });
    } else {
      aiDraft.set(scope === "all" ? refreshed : {
        ...refreshed,
        cloudEndpoint: currentDraft.cloudEndpoint,
        cloudModel: currentDraft.cloudModel,
        cloudKeyAction: currentDraft.cloudKeyAction,
        cloudKey: currentDraft.cloudKey,
      });
    }
    const message = {
      master: "AI 总开关已保存。",
      l2: "候选增强设置已保存。",
      l3: "自动句界纠错设置已保存。",
      all: "AI 设置已保存。",
    }[scope];
    aiSaveStatus.set({ saved: true, message, scope });
  }

  function synchronize(runAi = true) {
    // A change refused for want of dictionaries has nothing left to say once they are loaded.
    if (snapshot().status === "resourceError" && controller.state.snapshot.status !== "resourceError"
      && settingsError() === snapshot().error) settingsError.set("");
    voice.set(controller.state.voice);
    if (!grid() && !aiState().promoted) lastLocal = snapshot();
    if (grid() && grid()?.frame.generation !== controller.state.snapshot.generation) resetGrid();
    snapshot.set(controller.state.snapshot);
    committedText.set(controller.state.committedText);
    persistenceError.set(controller.state.persistenceError);
    if (host.offlinePublication) offlinePublication.set(host.offlinePublication().status);
    supplementalSources.set(controller.state.supplementalSources);
    dictionaryLibrary.set(controller.state.dictionaryLibrary);
    dictionaryOperation.set(controller.state.dictionaryOperation);
    learning.set(controller.state.learning);
    learningOperation.set(controller.state.learningOperation);
    maintenanceError.set(controller.state.maintenanceError);
    inputState.set(controller.inputState());
    aiState.set(host.aiState());
    if (runAi && alive) {
      void host.advanceAi().then(refreshNativeAi, refreshNativeAi);
    }
    dictionary.set(controller.state.dictionary);
    dictionaryUpdates.set(controller.state.dictionaryUpdates);
  }

  function pollDictionaryUpdates() {
    if (!alive) return;
    controller.pollDictionaryUpdates();
    if (lookupFeedback()) controller.adoptSnapshot(host.snapshot());
    synchronize(false);
    finishLookup(true);
    dictionaryTimer = setTimeout(pollDictionaryUpdates, 2000);
  }
  let dictionaryTimer = setTimeout(pollDictionaryUpdates, 0);

  function dictionaryCommand(action: DictionaryUpdateAction, checks?: boolean, install?: boolean) {
    controller.dictionaryUpdate(action, checks, install);
    synchronize(false);
  }

  function dictionaryInstall(confirmedDropped: string[]) {
    controller.dictionaryInstall(confirmedDropped);
    synchronize(false);
  }

  function dictionaryResource(action: DictionaryResourceAction, id: string) {
    controller.dictionaryResource(action, id);
    synchronize(false);
  }

  function refreshNativeAi() {
    if (!alive) return;
    controller.adoptSnapshot(host.snapshot());
    synchronize(false);
    finishLookup();
  }

  function setCloudConsent(scope: string, granted: boolean, target: string) {
    cancelCloudCheck();
    const result = host.setCloudConsent(scope, granted, target);
    aiPreferences.set(result.preferences);
    aiDraft.set(aiSettingsDraft(result.preferences));
    aiSaveStatus.set({ saved: result.saved, message: result.saved ? "云端授权已保存。" : `保存失败：${result.error}；云端发送门保持关闭` });
    refreshNativeAi();
  }

  function startRewrite() {
    rewriteBusy.set(true);
    void host.startRewrite().then(() => refreshNativeAi()).catch(() => {
      if (alive) aiBridgeError.set("原生改写任务未完成；输出未变");
    }).finally(() => { if (alive) rewriteBusy.set(false); });
  }

  function handleInput(input: { phase: string; logicalKey: string; decodedText: string; shift: boolean; ctrl: boolean; alt: boolean; meta: boolean; capsLock: boolean; altGr: boolean; repeat: boolean }) {
    if (input.logicalKey === voiceShortcut() && inputPreviewFocused()) {
      if (input.phase === "key_down") pressVoiceKey({
        key: input.logicalKey, repeat: input.repeat, isComposing: false,
        modifiers: { control: input.ctrl, shift: input.shift, alt: input.alt, platform: input.meta, altGraph: input.altGr },
      });
      if (input.phase === "key_up") releaseVoiceKey({ key: input.logicalKey, cancelled: false });
      return;
    }
    const nativeInput = { ...input, phase: input.phase as WindowInput["phase"] };
    // A selection clears the preedit before Win32 delivers the next repeated WM_CHAR.
    if (input.phase === "focus_lost") heldChoices.clear();
    if (input.phase === "key_up") heldChoices.delete(input.logicalKey);
    if (input.phase === "text" && heldChoices.has(input.decodedText)) {
      if (input.repeat) {
        host.acknowledgeCandidateInput?.(nativeInput);
        return;
      }
      heldChoices.delete(input.decodedText);
    }
    if (input.phase === "key_down" && input.logicalKey === "Slash" && input.ctrl && !input.shift && !input.alt && !input.meta) {
      controller.input(nativeInput);
      if (!input.repeat) manualLookup();
      return;
    }
    const modifier = /^(Shift|Control|Alt|Meta)(Left|Right)?$|^CapsLock$/.test(input.logicalKey);
    if (input.phase === "focus_lost" || input.phase === "text" || (input.phase === "key_down" && !modifier)) {
      lookupFeedback.set(null);
    }
    const unmodified = !input.ctrl && !input.alt && !input.meta && !input.altGr;
    if (input.phase === "focus_lost") resetGrid();
    if (unmodified && (input.phase === "text" || input.phase === "key_down")) {
      const key = input.phase === "text" ? (input.decodedText === " " ? "space" : input.decodedText)
        : input.logicalKey === "Tab" && input.shift ? "shift+tab" : input.logicalKey.replace(/^Arrow/, "").toLowerCase();
      if (!(input.shift && key !== "shift+tab") && candidateKey(key, nativeInput)) return;
    }
    const focused = highlightedAi();
    const navigation = unmodified && input.phase === "key_down"
      && ["Tab", "ArrowLeft", "ArrowRight"].includes(input.logicalKey);
    const space = unmodified && input.phase === "text" && input.decodedText === " ";
    if (space && !input.repeat && (focused || (inputState().mode === "chinese"
      && !snapshot().utilityToolbar && snapshot().candidates.length > 0))) {
      heldChoices.add(input.decodedText);
    }
    if (host.processL2Key && (navigation || (space && focused))) {
      const backwards = input.logicalKey === "ArrowLeft" || (input.logicalKey === "Tab" && input.shift);
      const move = supplementMove(backwards, space);
      if (move) {
        const { target, highlight } = move;
        controller.adoptSnapshot(host.processL2Key(nativeInput, target.token, target.generation));
        synchronize(false);
        highlightedAi.set(highlight && aiState().words.some(word => sameAiWord(word, highlight)) ? highlight : null);
        return;
      }
      if (space && focused) {
        // Consume a stale confirmation instead of sending Space to a different candidate.
        controller.adoptSnapshot(host.processL2Key(nativeInput, focused.token, focused.generation));
        synchronize(false);
        highlightedAi.set(null);
        return;
      }
    }
    if (input.phase === "text" || input.phase === "focus_lost"
      || (input.phase === "key_down" && !["Unidentified", "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight"].includes(input.logicalKey))) {
      highlightedAi.set(null);
    }
    controller.input(nativeInput);
    if (input.phase === "key_up" && modifier && controller.inputState().mode !== inputState().mode) lookupFeedback.set(null);
    synchronize();
  }

  function useTool(action: UtilityToolbarAction, value = "") {
    if (!host.utilityToolbarAction) return;
    controller.adoptSnapshot(host.utilityToolbarAction(action, value));
    synchronize(false);
  }

  function refreshMaintenance() {
    controller.refreshMaintenance();
    history.set(host.workbenchHistoryStatus?.() ?? null);
    synchronize();
  }

  function setMode(mode: InputMode) {
    highlightedAi.set(null);
    controller.setInputMode(mode);
    synchronize();
  }


  function invalidatePickerContext() {
    nextPickerToken += 1;
    picker.set(null);
    pendingExport.set(null);
  }

  function startPicker(operation: LibraryDialogOperation, details: PickerDetails = {}) {
    nextPickerToken += 1;
    pendingExport.set(null);
    picker.set({ token: nextPickerToken, operation, ...details });
  }

  function handleLibraryDialog(result: LibraryDialogResult) {
    const request = picker();
    if (!request || request.token !== result.token || request.operation !== result.operation) return;
    picker.set(null);
    if (result.cancelled) return;
    if (result.error) {
      maintenanceError.set(result.error);
      return;
    }
    if (request.operation === "import" && request.role) {
      controller.applyDictionaryResult(host.importDictionary(request.role, result.path));
      synchronize();
      return;
    }
    if (request.operation === "importAuxiliary" && request.auxiliary && host.importAuxiliaryDictionary) {
      controller.applyDictionaryResult(host.importAuxiliaryDictionary(result.path, request.auxiliary));
      synchronize();
      return;
    }
    if (request.operation === "export" && request.id) {
      const preview = host.exportDictionary(request.id, result.path, false);
      controller.applyDictionaryResult(preview);
      synchronize();
      if (preview.cancelled) {
        pendingExport.set({ token: request.token, id: request.id, destination: result.path });
      } else {
        pendingExport.set(null);
      }
      return;
    }
  }

  function confirmExport() {
    const pending = pendingExport();
    if (!pending) return;
    const result = host.exportDictionary(pending.id, pending.destination, true);
    pendingExport.set(null);
    controller.applyDictionaryResult(result);
    synchronize();
  }

  function cancelExport() {
    pendingExport.set(null);
  }

  function selectBase(id: string) {
    invalidatePickerContext();
    controller.applyDictionaryResult(host.selectBaseDictionary(id));
    synchronize();
  }

  function toggleExtension(id: string, enabled: boolean) {
    invalidatePickerContext();
    controller.applyDictionaryResult(host.setExtensionEnabled(id, enabled));
    synchronize();
  }

  function clearStatistics() {
    controller.applyLearningResult(host.clearLearningStatistics());
    synchronize();
  }

  function clearExpressions() {
    controller.applyLearningResult(host.clearPersonalExpressions());
    synchronize();
  }


  function applySettings(next: DesktopSettings) {
    invalidatePickerContext();
    const result = host.applySettings(next);
    settings.set(normalizeSelectionThreshold(result.settings));
    controller.adoptSnapshot(result.snapshot);
    synchronize();
    settingsError.set(result.persistenceError);
    refreshMaintenance();
    return result;
  }

  function reloadConfig() {
    cancelCloudCheck();
    invalidatePickerContext();
    const result = host.reloadConfig();
    slotStatus.set({ message: "", retry: false });
    settings.set(normalizeSelectionThreshold(result.settings));
    controller.adoptSnapshot(result.snapshot);
    const ai = host.aiPreferences();
    aiPreferences.set(ai);
    aiDraft.set(aiSettingsDraft(ai));
    aiSaveStatus.set({ saved: false, message: "" });
    synchronize();
    settingsError.set(result.persistenceError);
    refreshMaintenance();
  }

  effect(() => {
    const open = inputPreviewOpen();
    // Read initial focus even when the host emits no focusChange event.
    const focused = open && Window.get("input-preview")?.state()?.focused === true;
    untracked(() => {
      if (setPreviewFocused(focused) && !focused) synchronize(open);
    });
  });

  windowRef.on("focusChange", (event) => {
    if (event.focused && offlinePublication() === "failed") retryOfflinePublication();
    // The open preview owns its focus boundary, including transfers from Settings.
    if (!event.focused && !inputPreviewOpen()) {
      controller.focusLost();
      controller.blur();
      synchronize();
    }
  });
  windowRef.on("close", () => {
    setPreviewFocused(false);
    inputPreviewOpen.set(false);
    controller.flushPersistence();
    cancelCloudCheck();
    alive = false;
    clearTimeout(dictionaryTimer);
    host.cancelRewrite();
    controller.dispose();
  });

  function openInputPreview() {
    if (inputPreviewOpen()) {
      const preview = Window.get("input-preview");
      preview?.show();
      preview?.focus();
      return;
    }
    inputPreviewOpen.set(true);
  }

  function focusSettingsWindow() {
    if (host.retryOfflinePublication) retryOfflinePublication();
    windowRef.show();
    windowRef.focus();
  }

  Menu.setApplicationMenu([
    {
      label: "灵犀",
      submenu: [
        { label: "设置", shortcut: "ctrl+,", onSelect: focusSettingsWindow },
        { label: "重新读取配置", shortcut: "ctrl+r", onSelect: reloadConfig },
      ],
    },
    {
      label: "窗口",
      submenu: [{ label: "输入预览", shortcut: "ctrl+shift+p", onSelect: openInputPreview }],
    },
  ]);

  function dictionaryInfo() {
    const info = dictionary();
    if (!info) return null;
    return {
      ...info,
      scheme: settings().inputScheme,
      schemeCode: ["quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"].indexOf(settings().inputScheme),
    };
  }

  const theme = computed(activeTheme);
  const Capture = props.capture ?? OwnedWindowInput;
  const Dialog = props.libraryDialog ?? LibraryDialog;
  return (
    <View style={{ flex: 1, backgroundColor: theme().panelBackground }}>
      <WindowTitle title="灵犀偏好设置" showMenu />
      <CandidateTextMeasurement />
      <If when={snapshot().error || controller.state.startupError || persistenceError() || settingsError() || maintenanceError() || offlinePublication() === "failed"}>
        <View style={{ paddingHorizontal: 16, paddingTop: 8 }}>
          <Text style={{ fontSize: 12, color: theme().errorText }}>
            {[...new Set([snapshot().error, controller.state.startupError, persistenceError(), settingsError(), maintenanceError(), offlinePublication() === "failed" ? "系统输入法配置未更新；可在高级设置中重试" : ""])].filter((error) => error).join(" · ")}
          </Text>
        </View>
      </If>
      <Preferences
        voice={voice()}
        lookupStatus={lookupMessage() || (canLookup() ? "可补查当前组合。" : "请在输入预览中聚焦中文组合。")}
        onLeavePage={cancelHeldVoice}
        onRetryVoiceShortcut={() => { openInputPreview(); focusPreviewInput(); }}
        onOpenMicrophoneSettings={typeof host.openMicrophoneSettings === "function" ? () => host.openMicrophoneSettings!() : undefined}
        settings={settings()}
        aiPreferences={aiPreferences()}
        aiState={aiState()}
        aiDraft={aiDraft()}
        checkTarget={models => host.cloudCheckTarget(aiDraft().cloudEndpoint, models)}
        checkResult={checkResult()}
        checking={checking()}
        onCheckCloud={checkCloud}
        aiSaveStatus={aiSaveStatus()}
        dictionary={dictionaryInfo()}
        dictionaryUpdates={dictionaryUpdates()}
        onDictionaryCommand={dictionaryCommand}
        onDictionaryInstall={dictionaryInstall}
        onDictionaryResource={dictionaryResource}
        onDictionaryLicense={(id) => controller.dictionaryLicense(id)}
        supplementalSources={supplementalSources()}
        dictionaryLibrary={dictionaryLibrary()}
        learning={learning()}
        dictionaryOperation={dictionaryOperation()}
        learningOperation={learningOperation()}
        history={history()}
        statistics={statistics()}
        onRefreshStatistics={() => statistics.set(host.workbenchStatistics?.() ?? null)}
        onRefreshHistory={() => history.set(host.workbenchHistoryStatus?.() ?? null)}
        onClearHistory={() => history.set(host.clearWorkbenchHistory?.() ?? null)}
        maintenanceError={maintenanceError()}
        pendingExport={pendingExport()}
        onImport={(role) => startPicker("import", { role })}
        onSelectBase={selectBase}
        onImportAuxiliary={host.importAuxiliaryDictionary && (auxiliary => startPicker("importAuxiliary", { auxiliary }))}
        onSelectAuxiliary={host.selectAuxiliaryDictionary && (id => {
          invalidatePickerContext();
          controller.applyDictionaryResult(host.selectAuxiliaryDictionary!(id));
          synchronize();
        })}
        onRemoveAuxiliary={host.removeAuxiliaryDictionary && (id => {
          invalidatePickerContext();
          controller.applyDictionaryResult(host.removeAuxiliaryDictionary!(id));
          synchronize();
        })}
        onToggleExtension={toggleExtension}
        onExport={(id) => startPicker("export", { id })}
        onConfirmExport={confirmExport}
        onCancelExport={cancelExport}
        onClearStatistics={clearStatistics}
        onClearPersonalExpressions={clearExpressions}
        onApply={applySettings}
        offlinePublication={offlinePublication()}
        onRetryOfflinePublication={host.retryOfflinePublication ? retryOfflinePublication : undefined}
        onOpenLocation={props.onOpenLocation}
        onCandidateSlotsChange={changeCandidateSlots}
        slotStatus={slotStatus()}
        onAiDraftChange={updateAiDraft}
        onSaveAi={saveAiSettings}
        onCloudConsent={setCloudConsent}
      />
      <If when={picker() !== null}>
        <Dialog
          token={picker()?.token ?? 0}
          operation={picker()?.operation ?? "import"}
          onResult={({ result }) => handleLibraryDialog(result as LibraryDialogResult)}
        />
      </If>
      <Window
        id="input-preview"
        parent={windowRef}
        title="灵犀输入预览"
        titleBar={{ style: "hidden", controls: "system" }}
        defaultSize={{ width: 680, height: 700 }}
        minSize={{ width: 560, height: 420 }}
        defaultPosition="center"
        open={inputPreviewOpen()}
        onFocusChange={({ focused }) => {
          if (setPreviewFocused(focused) && !focused) synchronize(false);
        }}
        onOpenChange={(event) => {
          if (!event.open) {
            setPreviewFocused(false);
            synchronize(false);
          }
          inputPreviewOpen.set(event.open);
        }}
      >
        <WindowTitle title="灵犀输入预览" />
        <Scroll accessibilityLabel="输入预览内容" style={{ flex: 1, backgroundColor: theme().panelBackground }} contentStyle={{ flexDirection: "column", gap: 16, padding: 20 }}>
          <View style={{ flexDirection: "row", alignItems: "center", justifyContent: "space-between" }}>
            <Text style={{ fontSize: 15, fontWeight: "bold", color: theme().candidateText }}>输入预览</Text>
            <Button onPress={focusSettingsWindow}><Text style={{ fontSize: 13, color: theme().candidateText }}>设置</Text></Button>
          </View>
          <If when={captureError()}>
            <Text style={{ fontSize: 12, color: theme().errorText }}>原生输入捕获不可用：{captureError()}；已回退到基础 L1 输入</Text>
          </If>
          <If when={captureRequested()}>
            <Capture
              windowId="input-preview"
              active={captureRequested() && inputPreviewOpen() && inputPreviewFocused()}
              session={captureGeneration}
              onInput={({ input }) => {
                if (input.session !== captureGeneration || !captureRequested()) return;
                handleInput(input.input);
              }}
              onStatus={({ status }) => handleCaptureStatus(status)}
            />
          </If>
          <View
            captureKeys={[voiceShortcut()]} onKeyDown={pressVoiceKey} onKeyUp={releaseVoiceKey}
            onFocusIn={enterVoiceTarget} onFocusOut={leaveVoiceTarget}
            onPress={focusPreviewInput}
            focusWithinStyle={{ borderColor: theme().selectionBackground }}
            style={{ minHeight: 42, justifyContent: "center", borderWidth: 1, borderColor: theme().divider, paddingHorizontal: 10 }}
          >
            <Input
              ref={(input) => { focusCompositionInput = () => input.focus(); }}
              accessibilityLabel="拼音输入框"
              onPress={focusPreviewInput}
              value={editingText(snapshot())}
              placeholder="在这里输入拼音"
              readonly
              caret={false}
              autoFocus
              style={{ fontSize: 18, color: theme().candidateText, placeholderColor: theme().candidateSecondaryText }}
            />
          </View>
          <View style={{ minHeight: 24, justifyContent: "center" }}>
            <Text style={{ fontSize: 13, color: theme().candidateSecondaryText }}>编码：{editingText(snapshot()) || "—"}</Text>
          </View>
          <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
            <Text style={{ fontSize: 13, color: theme().candidateSecondaryText }}>
              {inputState().mode === "chinese" ? "中文" : "英文"} · {inputState().punctuationMode === "fullwidth" ? "全角标点" : "半角标点"}
            </Text>
            <Button selected={inputState().mode === "chinese"} selectedStyle={{ backgroundColor: theme().selectionBackground }} onPress={() => setMode("chinese")}><Text style={{ fontSize: 13, color: inputState().mode === "chinese" ? theme().selectionText : theme().candidateText }}>中文</Text></Button>
            <Button selected={inputState().mode === "english"} selectedStyle={{ backgroundColor: theme().selectionBackground }} onPress={() => setMode("english")}><Text style={{ fontSize: 13, color: inputState().mode === "english" ? theme().selectionText : theme().candidateText }}>英文</Text></Button>
          </View>
          <If when={snapshot().utilityToolbar}>
            {(toolbar) => <View accessibilityLabel="输入工具栏" style={{ flexDirection: "column", gap: 8 }}>
              <View style={{ flexDirection: "row", gap: 6 }}>
                <Button selected={toolbar().kind === "emoji"} onPress={() => useTool("open", "emoji")}><Text>Emoji</Text></Button>
                <Button selected={toolbar().kind === "symbol"} onPress={() => useTool("open", "symbol")}><Text>符号</Text></Button>
                <Button onPress={() => useTool("close")}><Text>关闭工具栏</Text></Button>
              </View>
              <Text style={{ fontSize: 13, color: theme().candidateText }}>搜索：{toolbar().query || "直接键入关键词"}</Text>
              <If when={toolbar().notice}>
                <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{toolbar().notice}</Text>
              </If>
              <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
                {toolbar().items.map((item) =>
                  <Button accessibilityLabel={`${item.text} ${item.label}`} onPress={() => useTool("select", item.token)}>
                    <Text style={{ fontSize: 16, color: theme().candidateText }}>{item.text}</Text>
                  </Button>
                )}
              </View>
              <View style={{ flexDirection: "row", gap: 6 }}>
                <Button onPress={() => useTool("previous")}><Text>上一页</Text></Button>
                <Button disabled={!toolbar().hasMore} onPress={() => useTool("next")}><Text>下一页</Text></Button>
              </View>
            </View>}
          </If>
          <View style={{ width: "100%", minWidth: 0, alignItems: "flex-start" }}
            onLayout={({ bounds }) => candidateContainerWidth.set(bounds.size.width)}>
            <CandidateView
              availablePanelWidth={candidateContainerWidth()}
              replacementSlots={aiPreferences().replacementSlots}
              preeditText={snapshot().auxiliaryActive
                ? `${snapshot().displayPinyin || editingText(snapshot())} · ${snapshot().auxiliaryCode || "辅助码"}`
                : snapshot().displayPinyin || editingText(snapshot())}
              expanded={expanded()}
              localNavigation={!!localView()}
              firstVisibleRow={localView()?.firstRow}
              onExpand={toggleGrid}
              onGrid={(count, start, indices) => { columns = count; firstRow = start; visibleIndices = indices; }}
              aiWords={localView() ? [] : aiState().words}
              aiPromoted={!localView() && aiState().promoted}
              promotionIndex={primaryIndex()}
              promotionToken={aiState().promotionToken}
              onSelectPromoted={choosePromoted}
              addedFirst={!localView() && aiState().addedFirst}
              markedIndices={localView() ? [] : aiState().markedIndices}
              manualLookup={manualGeneration() === snapshot().generation}
              highlightedAi={highlightedAi()}
              onNavigation={reportCandidateNavigation}
              onFirstRow={(generation, count) => host.setAiFirstRow(generation, count)}
              onSelectAi={(token, generation) => {
                const word = visibleSupplements.find(item => token === item.token && generation === item.generation);
                if (word) chooseAi(word);
              }}
              snapshot={candidateFrame()}
              settings={settings()}
              onSelect={chooseLocal}
              onPage={(delta) => {
                focusPreviewInput();
                if (candidateKey(delta < 0 ? "pageup" : "pagedown")) return;
                highlightedAi.set(null);
                controller.key(delta < 0 ? "pageup" : "pagedown");
                synchronize();
              }}
            />
          </View>
          <View style={{ minHeight: 32, flexDirection: "column", gap: 8 }}>
            <View accessibilityLabel="本地语音预览" style={{ flexDirection: "column", gap: 8 }}>
              <Text style={{ fontSize: 14, fontWeight: "bold", color: theme().candidateText }}>本地语音输入</Text>
              <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>识别语言：{voice().language}</Text>
              <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{voice().availability}</Text>
              <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>录音状态：{voiceStatus(voice())}</Text>
              <Text style={{ fontSize: 12, color: theme().errorText }}>{voice().error}</Text>
              <View focusable accessibilityLabel="按住说话" captureKeys={[voiceShortcut()]}
                onKeyDown={pressVoiceKey} onKeyUp={releaseVoiceKey}
                onFocusIn={enterVoiceTarget} onFocusOut={leaveVoiceTarget}
                style={{ minHeight: 24, justifyContent: "center", borderWidth: 1, borderColor: theme().divider, paddingHorizontal: 8 }}
                focusStyle={{ borderColor: theme().focusRing }}>
                <Text style={{ fontSize: 13, color: theme().candidateText }}>按住 {voiceShortcut()} 说话，松开结束</Text>
              </View>
              <If when={shortcutFeedback()}><Text style={{ color: theme().errorText }}>{shortcutFeedback()}</Text></If>
              <Button accessibilityLabel="开始本地语音" disabled={settings().voice?.enabled === false || settings().privacyMode === true || ["preparing", "capturing", "finalizing"].includes(voice().stage) || Boolean(voice().ticket)} onPress={() => { void controller.startVoice(() => { if (alive) synchronize(false); }); }}>
                <Text style={{ fontSize: 13, color: theme().candidateText }}>开始本地语音</Text>
              </Button>
              <Button accessibilityLabel="结束录音" disabled={!["preparing", "capturing"].includes(voice().stage)} onPress={() => { controller.finishVoice(); synchronize(false); }}>
                <Text style={{ fontSize: 13, color: theme().candidateText }}>结束录音</Text>
              </Button>
              <Text style={{ fontSize: 13, color: theme().candidateText }}>语音临时预览：{voice().partial || "—"}</Text>
              <Text style={{ fontSize: 13, color: theme().candidateText }}>语音最终预览：{voice().finalText || "—"}</Text>
              <Button accessibilityLabel="确认插入语音" disabled={!voice().ticket} onPress={() => { controller.confirmVoice(); synchronize(false); }}>
                <Text style={{ fontSize: 13, color: theme().candidateText }}>确认插入语音</Text>
              </Button>
              <Button accessibilityLabel="取消语音" disabled={!["preparing", "capturing", "finalizing", "completed"].includes(voice().stage)} onPress={() => { controller.cancelVoice(); synchronize(false); }}>
                <Text style={{ fontSize: 13, color: theme().candidateText }}>取消语音</Text>
              </Button>
            </View>
            <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{aiState().availability}</Text>
            <View style={{ flexDirection: "row", alignItems: "center", flexWrap: "wrap", gap: 8 }}>
              <Button accessibilityLabel="AI 补查" disabled={!canLookup()}
                onPress={manualLookup}><Text style={{ fontSize: 13, color: theme().candidateText }}>AI 补查</Text></Button>
              <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{lookupMessage()}</Text>
              <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{aiState().l3Status}</Text>
            </View>
            <Text style={{ fontSize: 12, color: theme().errorText }}>{aiBridgeError()}</Text>
            <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 12 }}>
            <Text style={{ fontSize: 13, color: theme().candidateText }}>已提交：{committedText() || "—"}</Text>
            <Button onPress={() => {
              controller.clearCommitted();
              synchronize();
            }}><Text style={{ fontSize: 13, color: theme().candidateText }}>清空输出</Text></Button>
            <Button onPress={() => {
              controller.undoCommitted();
              synchronize();
            }}><Text style={{ fontSize: 13, color: theme().candidateText }}>撤销输出</Text></Button>
            </View>
            <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>自动纠错与显式改写仅支持云端已证明的 L1 输出；本地服务不自动回退云端。</Text>
            <Button accessibilityLabel="请求显式改写预览" disabled={rewriteBusy()} onPress={startRewrite}><Text style={{ fontSize: 13, color: theme().candidateText }}>显式改写（仅预览）</Text></Button>
            <Text style={{ fontSize: 12, color: theme().candidateSecondaryText }}>{aiState().rewriteStatus}</Text>
            <If when={aiState().preview}>
              <Text style={{ fontSize: 13, color: theme().candidateText }}>改写原文：{aiState().preview?.original}</Text>
              <Text style={{ fontSize: 13, color: theme().candidateText }}>完整替换文本：{aiState().preview?.replacement}</Text>
              <Button accessibilityLabel="确认应用改写" onPress={() => {
                const preview = aiState().preview;
                if (preview) host.confirmRewrite(preview.field, preview.request);
                refreshNativeAi();
              }}><Text style={{ fontSize: 13, color: theme().candidateText }}>确认应用改写</Text></Button>
            </If>
            <Button accessibilityLabel="取消改写" onPress={() => { host.cancelRewrite(); refreshNativeAi(); }}><Text style={{ fontSize: 13, color: theme().candidateText }}>取消改写</Text></Button>
          </View>
        </Scroll>
      </Window>
    </View>
  );
}
