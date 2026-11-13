import { keymap, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { currentWindow } from "nsh/desktop";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement } from "./native";
import { Preferences } from "./Preferences";
import { activeTheme } from "./theme";
import { WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import type { DesktopSettings, DesktopSnapshot } from "./native";
import type { DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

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
}) {
  const host = props.host;
  const settings = signal(props.settings);
  const snapshot = signal(host.snapshot());
  const committedText = signal("");
  const persistenceError = signal("");
  const settingsError = signal(props.initialPersistenceError ?? "");
  const preferencesOpen = signal(snapshot().status === "resourceError");
  const controller = new WorkbenchController(host, (callback, delayMs) => {
    const timer = setTimeout(() => {
      callback();
      persistenceError.set(controller.state.persistenceError);
    }, delayMs);
    return () => clearTimeout(timer);
  });
  const dictionary = signal(controller.state.dictionary);
  const dictionaryUpdates = signal<DictionaryUpdateState | null>(null);
  const windowRef = currentWindow();
  let focusInput: (() => void) | null = null;

  function synchronize() {
    snapshot.set(controller.state.snapshot);
    committedText.set(controller.state.committedText);
    persistenceError.set(controller.state.persistenceError);
    dictionary.set(controller.state.dictionary);
    dictionaryUpdates.set(controller.state.dictionaryUpdates);
  }

  function pollDictionaryUpdates() {
    controller.pollDictionaryUpdates();
    synchronize();
    dictionaryTimer = setTimeout(pollDictionaryUpdates, 2000);
  }
  let dictionaryTimer = setTimeout(pollDictionaryUpdates, 0);

  function dictionaryCommand(action: DictionaryUpdateAction, checks?: boolean, install?: boolean) {
    controller.dictionaryUpdate(action, checks, install);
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

  for (const keystroke of keys) {
    keymap.bind(keystroke, (event) => {
      if (preferencesOpen()) return;
      controller.key(event.keystroke);
      synchronize();
    }, { when: "always" });
  }

  windowRef.on("focusChange", (event) => {
    if (!event.focused) {
      controller.blur();
      synchronize();
    }
  });
  windowRef.on("close", () => {
    clearTimeout(dictionaryTimer);
    controller.flushPersistence();
    controller.dispose();
  });

  function dictionaryInfo() {
    const info = dictionary();
    if (!info) return null;
    return {
      ...info,
      scheme: settings().inputScheme,
      schemeCode: ["quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"].indexOf(settings().inputScheme),
    };
  }

  const theme = activeTheme();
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
      <If when={snapshot().error || controller.state.startupError || persistenceError() || settingsError()}>
        <Text style={{ color: theme.errorText }}>
          {[snapshot().error, controller.state.startupError, persistenceError(), settingsError()].filter((error) => error).join(" · ")}
        </Text>
      </If>
      <If when={dictionaryUpdates()?.phase === "available" || dictionaryUpdates()?.activeWithdrawn}>
        <View style={{ flexDirection: "row", gap: 8 }}>
          <Text style={{ color: theme.candidateText }}>发现词库更新：{dictionaryUpdates()?.availableReleaseId ?? "当前版本已撤回"}</Text>
          <Button onPress={() => preferencesOpen.set(true)}><Text>查看词库更新</Text></Button>
        </View>
      </If>
      <If when={preferencesOpen()}>
        <Preferences
          settings={settings()}
          dictionary={dictionaryInfo()}
          dictionaryUpdates={dictionaryUpdates()}
          onDictionaryCommand={dictionaryCommand}
          onApply={applySettings}
          onReload={reloadConfig}
          onClose={() => preferencesOpen.set(false)}
        />
      </If>
      <If when={!preferencesOpen()}>
        <View style={{ flexDirection: "column", gap: 8 }}>
          <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
            <Text style={{ minHeight: 32, fontSize: 18, color: theme.candidateText }}>灵犀 Windows L1 工作台</Text>
            <Button onPress={() => preferencesOpen.set(true)}><Text>设置</Text></Button>
          </View>
          <Button onPress={() => focusInput?.()}><Text>点击此处输入</Text></Button>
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
