import { host, mount, Scroll, signal, Text, View } from "nsh";
import { lightTheme } from "../shared/theme";

type ImeStatus = { enabled: boolean; selected: boolean };
type SettingsState = { scheme: string; learning: boolean; schemes: { id: string; label: string }[] };
type DictionaryStatus = { version: string | null; canImport: boolean; canDownload: boolean };

function SettingsAction(props: { label: string; disabled?: boolean; checked?: boolean; onPress: () => void }) {
  return (
    <View accessible accessibilityLabel={props.label} role={props.checked === undefined ? "button" : "switch"}
      accessibilityState={{ checked: props.checked, disabled: props.disabled }} disabled={props.disabled}
      onPress={() => { if (!props.disabled) props.onPress(); }}
      style={{ minHeight: 48, paddingHorizontal: 12, justifyContent: "center", borderRadius: 6,
        backgroundColor: lightTheme.navigationBackground }}
      activeStyle={{ backgroundColor: lightTheme.navigationSelectedBackground }}>
      <Text style={{ color: props.disabled ? lightTheme.settingsSecondaryText : lightTheme.settingsText }}>
        {props.checked === undefined ? props.label : `${props.label}（${props.checked ? "开启" : "关闭"}）`}
      </Text>
    </View>
  );
}

function Settings() {
  const status = signal("正在检查输入法状态…");
  const settings = signal<SettingsState | null>(null);
  const dictionary = signal<DictionaryStatus | null>(null);
  const dictionaryBusy = signal(false);
  const saving = signal(false);
  const message = signal("");
  const text = { color: lightTheme.settingsText };
  const caption = { color: lightTheme.statusText };
  const heading = { ...text, fontSize: 18 };

  async function refresh() {
    try {
      const ime = await host.call<ImeStatus>("imeStatus");
      status.set(ime.selected ? "灵犀是当前输入法" : ime.enabled ? "灵犀已启用" : "灵犀未启用");
      settings.set(await host.call<SettingsState>("settings"));
      dictionary.set(await host.call<DictionaryStatus>("dictionaryStatus"));
    } catch (error) {
      message.set(`无法读取设置。${String(error)}`);
    }
  }

  async function apply(patch: { scheme?: string; learning?: boolean }) {
    saving.set(true);
    message.set("");
    try {
      settings.set(await host.call<SettingsState>("applySettings", patch));
    } catch (error) {
      message.set(`保存失败。${String(error)}`);
    } finally {
      saving.set(false);
    }
  }

  async function dictionaryCommand(command: "download" | "import") {
    message.set("");
    if (command === "download") dictionaryBusy.set(true);
    try {
      const result = await host.call<DictionaryStatus | null>("dictionaryCommand", command);
      if (result) dictionary.set(result);
    } catch (error) {
      message.set(`词库安装失败。${String(error)}`);
    } finally {
      if (command === "download") dictionaryBusy.set(false);
    }
  }

  host.on("settingsResumed", refresh);
  host.on("dictionaryImportStarted", () => dictionaryBusy.set(true));
  host.on("dictionaryImportFinished", (error) => {
    dictionaryBusy.set(false);
    if (error) message.set(`词库导入失败。${String(error)}`);
    void refresh();
  });
  void refresh();

  return (
    <Scroll style={{ flex: 1, backgroundColor: lightTheme.settingsBackground }}
      contentStyle={{ padding: 20, gap: 16 }}>
      <Text style={{ ...text, fontSize: 26 }}>灵犀输入法</Text>
      <Text accessibilityLabel={status()} style={caption}>{status()}</Text>
      <SettingsAction label="打开系统输入法设置" onPress={() => void host.call("openImeSettings")} />
      <SettingsAction label="切换输入法" onPress={() => void host.call("showImePicker")} />

      <Text style={heading}>输入方案</Text>
      <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 8 }}>
        <Each of={settings()?.schemes ?? []} key={scheme => scheme.id}>{scheme => (
          <SettingsAction disabled={saving() || scheme().id === settings()?.scheme}
            label={scheme().id === settings()?.scheme ? `${scheme().label}（当前）` : scheme().label}
            onPress={() => void apply({ scheme: scheme().id })} />
        )}</Each>
      </View>
      <SettingsAction label="允许普通文本框的本地学习" checked={settings()?.learning ?? false}
        disabled={!settings() || saving()} onPress={() => void apply({ learning: !settings()?.learning })} />

      <Text style={heading}>基础词库</Text>
      <Text style={caption}>{dictionaryBusy() ? "正在安装基础词库…" :
        dictionary()?.version ? `已安装 ${dictionary()?.version}` : "尚未安装基础词库"}</Text>
      <If when={dictionary()?.canImport}>
        <SettingsAction label="导入 .lx 词库" disabled={dictionaryBusy()} onPress={() => void dictionaryCommand("import")} />
      </If>
      <If when={dictionary()?.canDownload}>
        <SettingsAction label="从词库通道安装" disabled={dictionaryBusy()} onPress={() => void dictionaryCommand("download")} />
      </If>
      <If when={dictionary() && !dictionary()?.canDownload}><Text style={caption}>尚未配置 HTTPS 词库通道</Text></If>
      <If when={message()}><Text style={text}>{message()}</Text></If>
    </Scroll>
  );
}

mount(() => <Settings />);
