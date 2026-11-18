import { effect, keymap, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { currentWindow } from "nsh/desktop";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement, LibraryDialog, OwnedWindowInput } from "./native";
import { Preferences } from "./Preferences";
import { activeTheme } from "./theme";
import { WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import type {
  DesktopSettings,
  DesktopSnapshot,
  DictionaryRole,
  LibraryDialogResult,
  InputMode,
  SupplementalSources,
  WindowInput,
} from "./native";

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
  "ctrl+a", "alt+a",
];

export function Workbench(props: {
  host: WorkbenchHost;
  settings: DesktopSettings;
  initialPersistenceError?: string;
  /** Test-controlled capture seam; production defaults to the native owned component. */
  capture?: typeof OwnedWindowInput;
  /** Test-controlled dialog seam; production defaults to the native owned component. */
  libraryDialog?: typeof LibraryDialog;
}) {
  const host = props.host;
  const settings = signal(props.settings);
  const snapshot = signal(host.snapshot());
  const committedText = signal("");
  const persistenceError = signal("");
  const settingsError = signal(props.initialPersistenceError ?? "");
  const preferencesOpen = signal(false);
  const captureEnabled = signal(false);
  const captureRequested = signal(true);
  let captureGeneration = 0;
  const captureError = signal("");
  const controller = new WorkbenchController(host, (callback, delayMs) => {
    const timer = setTimeout(() => {
      callback();
      persistenceError.set(controller.state.persistenceError);
    }, delayMs);
    return () => clearTimeout(timer);
  });
  const outputProof = signal(controller.state.proof);
  committedText.set(controller.state.committedText);
  function requestNativeCapture() {
    releaseKeymap();
    captureError.set("");
    captureEnabled.set(false);
    captureGeneration += 1;
    captureRequested.set(true);
  }

  function releaseNativeCapture() {
    controller.focusLost();
    releaseKeymap();
    captureGeneration += 1;
    captureEnabled.set(false);
    captureRequested.set(false);
  }

  let releaseKeymap = () => {};
  function bindFallbackKeymap() {
    releaseKeymap();
    if (preferencesOpen() || captureRequested() || captureEnabled()) return;
    const unbind = keys.map((keystroke) => keymap.bind(keystroke, (event) => {
      controller.key(event.keystroke);
      synchronize();
    }, { when: "always" }));
    releaseKeymap = () => {
      unbind.forEach((remove) => remove());
      releaseKeymap = () => {};
    };
  }

  effect(() => {
    const open = preferencesOpen();
    const requested = captureRequested();
    const enabled = captureEnabled();
    releaseKeymap();
    if (!open && !requested && !enabled) bindFallbackKeymap();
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
    releaseNativeCapture();
  }

  const inputState = signal(controller.inputState());
  const supplementalSources = signal<SupplementalSources>(controller.state.supplementalSources);
  const windowRef = currentWindow();
  const dictionaryLibrary = signal(controller.state.dictionaryLibrary);
  const dictionaryOperation = signal(controller.state.dictionaryOperation);
  const learning = signal(controller.state.learning);
  const learningOperation = signal(controller.state.learningOperation);
  const maintenanceError = signal(controller.state.maintenanceError);
  const picker = signal<{ token: number; operation: "import" | "export"; role?: DictionaryRole; id?: string } | null>(null);
  const pendingExport = signal<{ token: number; id: string; destination: string } | null>(null);
  let nextPickerToken = 0;

  let focusInput: (() => void) | null = null;

  function synchronize() {
    snapshot.set(controller.state.snapshot);
    committedText.set(controller.state.committedText);
    outputProof.set(controller.state.proof);
    persistenceError.set(controller.state.persistenceError);
    supplementalSources.set(controller.state.supplementalSources);
    dictionaryLibrary.set(controller.state.dictionaryLibrary);
    dictionaryOperation.set(controller.state.dictionaryOperation);
    learning.set(controller.state.learning);
    learningOperation.set(controller.state.learningOperation);
    maintenanceError.set(controller.state.maintenanceError);
    inputState.set(controller.inputState());
  }

  function handleInput(input: { phase: string; logicalKey: string; decodedText: string; shift: boolean; ctrl: boolean; alt: boolean; meta: boolean; capsLock: boolean; altGr: boolean; repeat: boolean }) {
    controller.input({ ...input, phase: input.phase as WindowInput["phase"] });
    synchronize();
  }

  function refreshMaintenance() {
    controller.refreshMaintenance();
    synchronize();
  }

  function setMode(mode: InputMode) {
    controller.setInputMode(mode);
    synchronize();
  }


  function invalidatePickerContext() {
    nextPickerToken += 1;
    picker.set(null);
    pendingExport.set(null);
  }

  function startPicker(operation: "import" | "export", details: { role?: DictionaryRole; id?: string } = {}) {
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
    settings.set(result.settings);
    controller.adoptSnapshot(result.snapshot);
    synchronize();
    settingsError.set(result.persistenceError);
    refreshMaintenance();
  }

  function reloadConfig() {
    invalidatePickerContext();
    const result = host.reloadConfig();
    settings.set(result.settings);
    controller.adoptSnapshot(result.snapshot);
    synchronize();
    settingsError.set(result.persistenceError);
    refreshMaintenance();
  }

  windowRef.on("focusChange", (event) => {
    if (!event.focused) {
      controller.blur();
      synchronize();
    }
  });
  windowRef.on("close", () => {
    controller.flushPersistence();
    controller.dispose();
  });

  function dictionaryInfo() {
    if (!controller.state.dictionary) return null;
    return {
      ...controller.state.dictionary,
      scheme: settings().inputScheme,
      schemeCode: ["quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"].indexOf(settings().inputScheme),
    };
  }

  const theme = activeTheme();
  const Capture = props.capture ?? OwnedWindowInput;
  const Dialog = props.libraryDialog ?? LibraryDialog;
  return (
    <View
      focusable
      ref={(node) => {
        focusInput = () => node?.focus();
        setTimeout(() => node?.focus(), 250);
      }}
      style={{ flex: 1, flexDirection: "column", padding: 12, backgroundColor: theme.panelBackground }}
    >
      <CandidateTextMeasurement />
      <If when={captureRequested()}>
        <Capture
          windowId="input-preview"
          active={captureRequested() && !preferencesOpen()}
          session={captureGeneration}
          onInput={({ input }) => {
            if (input.session !== captureGeneration || !captureRequested()) return;
            handleInput(input.input);
          }}
          onStatus={({ status }) => handleCaptureStatus(status)}
        />
      </If>
      <If when={captureError()}>
        <Text style={{ color: theme.errorText }}>原生输入捕获不可用：{captureError()}；已回退到基础 L1 输入</Text>
      </If>
      <If when={snapshot().error || controller.state.startupError || persistenceError() || settingsError() || maintenanceError()}>
        <Text style={{ color: theme.errorText }}>
          {[snapshot().error, controller.state.startupError, persistenceError(), settingsError(), maintenanceError()].filter((error) => error).join(" · ")}
        </Text>
      </If>
      <If when={preferencesOpen()}>
        <Preferences
          settings={settings()}
          dictionary={dictionaryInfo()}
          supplementalSources={supplementalSources()}
          dictionaryLibrary={dictionaryLibrary()}
          learning={learning()}
          dictionaryOperation={dictionaryOperation()}
          learningOperation={learningOperation()}
          maintenanceError={maintenanceError()}
          pendingExport={pendingExport()}
          onImport={(role) => startPicker("import", { role })}
          onSelectBase={selectBase}
          onToggleExtension={toggleExtension}
          onExport={(id) => startPicker("export", { id })}
          onConfirmExport={confirmExport}
          onCancelExport={cancelExport}
          onClearStatistics={clearStatistics}
          onClearPersonalExpressions={clearExpressions}
          onApply={applySettings}
          onReload={reloadConfig}
          onClose={() => {
            invalidatePickerContext();
            preferencesOpen.set(false);
            requestNativeCapture();
          }}
        />
        <If when={picker() !== null}>
          <Dialog
            token={picker()?.token ?? 0}
            operation={picker()?.operation === "export" ? "export" : "import"}
            onResult={({ result }) => handleLibraryDialog(result as LibraryDialogResult)}
          />
        </If>
      </If>
      <If when={!preferencesOpen()}>
        <View style={{ flexDirection: "column", gap: 8 }}>
          <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
            <Text style={{ minHeight: 32, fontSize: 18, color: theme.candidateText }}>灵犀 Windows L1 工作台</Text>
            <Button onPress={() => {
            if (!preferencesOpen()) {
              releaseNativeCapture();
              preferencesOpen.set(true);
            }
          }}><Text>设置</Text></Button>
          </View>
          <Button onPress={() => focusInput?.()}><Text>点击此处输入</Text></Button>
          <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
            <Text style={{ color: theme.candidateSecondaryText }}>
              输入模式：{inputState().mode === "chinese" ? "中文" : "英文"} · {inputState().punctuationMode}
            </Text>
            <Button onPress={() => setMode("chinese")}><Text>中文</Text></Button>
            <Button onPress={() => setMode("english")}><Text>英文</Text></Button>
          </View>
          <View style={{ height: 28 }}>
            <Text style={{ color: theme.candidateText }}>编码：{editingText(snapshot()) || "—"}</Text>
          </View>
          <If when={settings().showPinyinInCandidates && (snapshot().displayPinyin || editingText(snapshot()))}>
            <Text style={{ color: theme.candidateSecondaryText }}>
              拼音：{snapshot().displayPinyin || editingText(snapshot())}
            </Text>
          </If>
          <CandidateView
            snapshot={snapshot()}
            settings={settings()}
            onSelect={(index) => {
              controller.select(index);
              synchronize();
            }}
            onPage={(delta) => {
              controller.key(delta < 0 ? "minus" : "plus");
              synchronize();
            }}
          />
          <View style={{ minHeight: 32, flexDirection: "row", alignItems: "center", gap: 12 }}>
            <Text style={{ color: theme.candidateText }}>已提交：{committedText() || "—"}</Text>
            <Button onPress={() => {
              controller.clearCommitted();
              synchronize();
            }}><Text>清空输出</Text></Button>
            <Button onPress={() => {
              controller.undoCommitted();
              synchronize();
            }}><Text>撤销输出</Text></Button>
          </View>
          <Text style={{ minHeight: 24, color: theme.candidateSecondaryText }}>
            原生证明：{outputProof().eligible ? `可读回 · ${outputProof().source}` : "不可用"} · 修订 {outputProof().revision}
          </Text>
          <Text style={{ minHeight: 24, color: theme.candidateSecondaryText }}>
            {dictionaryInfo()
              ? `${dictionaryInfo()?.scheme} · ${dictionaryInfo()?.entryCount} 词条`
              : "词库信息不可用"}
          </Text>
        </View>
      </If>
    </View>
  );
}
