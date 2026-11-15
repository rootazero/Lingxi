import { effect, keymap, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { currentWindow } from "nsh/desktop";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement, OwnedWindowInput } from "./native";
import { Preferences } from "./Preferences";
import { activeTheme } from "./theme";
import { WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import type { DesktopSettings, DesktopSnapshot, InputMode, SupplementalSources, WindowInput } from "./native";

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
  function requestNativeCapture() {
    releaseKeymap();
    if (captureError()) {
      captureEnabled.set(false);
      captureRequested.set(false);
      bindFallbackKeymap();
      return;
    }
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
    captureError.set(status.error);
    if (status.available) {
      captureEnabled.set(true);
      return;
    }
    releaseNativeCapture();
  }

  const inputState = signal(controller.inputState());
  const supplementalSources = signal<SupplementalSources>(controller.state.supplementalSources);
  const windowRef = currentWindow();
  let focusInput: (() => void) | null = null;

  function synchronize() {
    snapshot.set(controller.state.snapshot);
    committedText.set(controller.state.committedText);
    persistenceError.set(controller.state.persistenceError);
    supplementalSources.set(controller.state.supplementalSources);
    inputState.set(controller.inputState());
  }

  function handleInput(input: { phase: string; logicalKey: string; decodedText: string; shift: boolean; ctrl: boolean; alt: boolean; meta: boolean; capsLock: boolean; altGr: boolean; repeat: boolean }) {
    controller.input({ ...input, phase: input.phase as WindowInput["phase"] });
    synchronize();
  }

  function setMode(mode: InputMode) {
    controller.setInputMode(mode);
    synchronize();
  }

  function applySettings(next: DesktopSettings) {
    const result = host.applySettings(next);
    settings.set(result.settings);
    controller.adoptSnapshot(result.snapshot);
    synchronize();
    settingsError.set(result.persistenceError);
  }

  function reloadConfig() {
    const result = host.reloadConfig();
    settings.set(result.settings);
    controller.adoptSnapshot(result.snapshot);
    synchronize();
    settingsError.set(result.persistenceError);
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
      <If when={snapshot().error || controller.state.startupError || persistenceError() || settingsError()}>
        <Text style={{ color: theme.errorText }}>
          {[snapshot().error, controller.state.startupError, persistenceError(), settingsError()].filter((error) => error).join(" · ")}
        </Text>
      </If>
      <If when={preferencesOpen()}>
        <Preferences
          settings={settings()}
          dictionary={dictionaryInfo()}
          supplementalSources={supplementalSources()}
          onApply={applySettings}
          onReload={reloadConfig}
          onClose={() => {
            preferencesOpen.set(false);
            requestNativeCapture();
          }}
        />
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
          </View>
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
