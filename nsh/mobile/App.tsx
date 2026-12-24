import { host, mount, Scroll, signal, Text, View } from "nsh";
import { BackHandler } from "nsh/mobile";
import { lightTheme } from "../shared/theme";

type ImeStatus = { enabled: boolean; selected: boolean };
type SettingsState = { scheme: string; learning: boolean; schemes: { id: string; label: string }[] };
type DictionaryStatus = {
  version: string | null; canImport: boolean; canDownload: boolean;
  phase: "idle" | "waiting" | "running" | "failed" | "confirm";
  error: string | null; dropped: string[]; hint: string | null;
};
type RowAction = "Download" | "Retry" | "Delete";
type ResourceRow = {
  id: string; table: boolean; name: string; source: string | null; recordCount: number | null; size: string;
  status: string; reason: string | null; selected: boolean; selectable: boolean; action: RowAction | null;
};
type Resources = { auxiliaryEnabled: boolean; notice: string | null; tables: ResourceRow[]; extensions: ResourceRow[] };

const actionLabels: Record<RowAction, string> = { Download: "下载", Retry: "重试", Delete: "删除" };

const reason = (error: unknown) => error instanceof Error ? error.message : String(error);

function SettingsAction(props: {
  label: string; spoken?: string; disabled?: boolean; checked?: boolean; onPress: () => void;
}) {
  return (
    <View accessible accessibilityLabel={props.spoken ?? props.label}
      role={props.checked === undefined ? "button" : "switch"}
      accessibilityState={{ checked: props.checked, disabled: props.disabled }} disabled={props.disabled}
      onPress={() => { if (!props.disabled) props.onPress(); }}
      style={{ minHeight: 48, minWidth: 48, paddingHorizontal: 12, justifyContent: "center", borderRadius: 6,
        backgroundColor: lightTheme.navigationBackground }}
      activeStyle={{ backgroundColor: lightTheme.navigationSelectedBackground }}>
      <Text style={{ color: props.disabled ? lightTheme.settingsSecondaryText : lightTheme.settingsText }}>
        {props.checked === undefined ? props.label : `${props.label}（${props.checked ? "开启" : "关闭"}）`}
      </Text>
    </View>
  );
}

function ResourceItem(props: {
  row: () => ResourceRow; confirming: boolean;
  onSelect: () => void; onAction: () => void; onDelete: () => void; onKeep: () => void; onNotice: () => void;
}) {
  const row = () => props.row();
  const caption = { color: lightTheme.statusText };
  const detail = () => [row().status, row().recordCount === null ? null : `${row().recordCount} 条`, row().size]
    .filter(part => part !== null).join(" · ");
  return (
    <View style={{ gap: 4 }}>
      <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
        <If when={row().table} else={<Text style={{ flexGrow: 1, color: lightTheme.settingsText }}>{row().name}</Text>}>
          <View accessible accessibilityLabel={row().name} role="radio"
            accessibilityState={{ checked: row().selected, selected: row().selected, disabled: !row().selectable }}
            disabled={!row().selectable} onPress={() => { if (row().selectable) props.onSelect(); }}
            style={{ minHeight: 48, minWidth: 48, flexGrow: 1, flexShrink: 1, justifyContent: "center" }}>
            <Text style={{ color: row().selectable ? lightTheme.settingsText : lightTheme.settingsSecondaryText }}>
              {`${row().selected ? "●" : "○"} ${row().name}`}
            </Text>
          </View>
        </If>
        <If when={row().action}>
          <SettingsAction label={actionLabels[row().action ?? "Download"]}
            spoken={`${actionLabels[row().action ?? "Download"]}${row().name}`} onPress={props.onAction} />
        </If>
      </View>
      <Text style={caption}>{`官方 · ${detail()}`}</Text>
      <If when={row().source}><Text style={caption}>{`来源：${row().source}`}</Text></If>
      <If when={row().reason}><Text style={{ color: lightTheme.errorText }}>{row().reason}</Text></If>
      <If when={props.confirming && row().action === "Delete"}>
        <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
          <Text style={{ color: lightTheme.settingsText }}>{`删除${row().name}？`}</Text>
          <SettingsAction label="确认删除" spoken={`确认删除${row().name}`} onPress={props.onDelete} />
          <SettingsAction label="取消" spoken={`取消删除${row().name}`} onPress={props.onKeep} />
        </View>
      </If>
      <If when={row().table}>
        <SettingsAction label="许可证和出处" spoken={`查看${row().name}许可证和出处`} onPress={props.onNotice} />
      </If>
    </View>
  );
}

function LicensePage(props: { name: string; text: string; onClose: () => void }) {
  // Listens only while this page is shown, so that back on the settings list still leaves it.
  BackHandler.on("press", () => { props.onClose(); return true; });
  return (
    <Scroll style={{ flex: 1, backgroundColor: lightTheme.settingsBackground }}
      contentStyle={{ padding: 20, gap: 16 }}>
      <SettingsAction label="返回设置" onPress={props.onClose} />
      <Text style={{ color: lightTheme.settingsText, fontSize: 18 }}>{`${props.name}的许可证和出处`}</Text>
      <Text style={{ color: lightTheme.settingsText }}>{props.text}</Text>
    </Scroll>
  );
}

function Settings() {
  const status = signal("正在检查输入法状态…");
  const settings = signal<SettingsState | null>(null);
  const dictionary = signal<DictionaryStatus | null>(null);
  const resources = signal<Resources | null>(null);
  const deleting = signal("");
  const license = signal<{ name: string; text: string } | null>(null);
  const saving = signal(false);
  const message = signal("");
  // Kept apart from [message]: the next successful read clears it, and only it.
  const loadError = signal("");
  const text = { color: lightTheme.settingsText };
  const caption = { color: lightTheme.statusText };
  const heading = { ...text, fontSize: 18 };
  const dictionaryBusy = () => dictionary()?.phase === "waiting" || dictionary()?.phase === "running";

  const readFailed = (error: unknown) => loadError.set(`无法读取设置。${reason(error)}`);

  async function loadResources() {
    dictionary.set(await host.call<DictionaryStatus>("dictionaryStatus"));
    resources.set(await host.call<Resources>("resources"));
    loadError.set("");
  }

  function reload() {
    return loadResources().catch(readFailed);
  }

  async function refresh() {
    try {
      const ime = await host.call<ImeStatus>("imeStatus");
      status.set(ime.selected ? "灵犀是当前输入法" : ime.enabled ? "灵犀已启用" : "灵犀未启用");
      settings.set(await host.call<SettingsState>("settings"));
      await loadResources();
    } catch (error) {
      readFailed(error);
    }
  }

  async function apply(patch: { scheme?: string; learning?: boolean; auxiliaryEnabled?: boolean; auxiliaryTable?: string }) {
    saving.set(true);
    message.set("");
    try {
      settings.set(await host.call<SettingsState>("applySettings", patch));
      await reload();
    } catch (error) {
      message.set(`保存失败。${reason(error)}`);
    } finally {
      saving.set(false);
    }
  }

  async function command(name: "dictionaryCommand" | "resourceCommand", payload: unknown) {
    message.set("");
    try {
      await host.call(name, payload);
      await reload();
    } catch (error) {
      message.set(`操作失败。${reason(error)}`);
    }
  }

  async function showNotice(row: ResourceRow) {
    try {
      license.set({ name: row.name, text: await host.call<string>("resourceNotice", row.id) });
    } catch (error) {
      license.set({ name: row.name, text: reason(error) });
    }
  }

  const item = (row: () => ResourceRow) => (
    <ResourceItem row={row} confirming={deleting() === row().id}
      onSelect={() => void apply({ auxiliaryTable: row().id })}
      onAction={() => {
        if (row().action === "Delete") deleting.set(row().id);
        else void command("resourceCommand", { id: row().id, action: "download" });
      }}
      onDelete={() => { deleting.set(""); void command("resourceCommand", { id: row().id, action: "remove" }); }}
      onKeep={() => deleting.set("")}
      onNotice={() => void showNotice(row())} />
  );

  host.on("settingsResumed", refresh);
  host.on("resourcesChanged", reload);
  void refresh();

  const page = () => (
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

      <SettingsAction label="启用辅助码" checked={resources()?.auxiliaryEnabled ?? false}
        disabled={!resources() || saving()}
        onPress={() => void apply({ auxiliaryEnabled: !resources()?.auxiliaryEnabled })} />
      <If when={resources()?.notice}>
        <Text style={{ color: lightTheme.errorText }}>{resources()?.notice}</Text>
      </If>

      <Text style={heading}>基础词库</Text>
      <Text style={caption}>{dictionary()?.phase === "running" ? "正在安装基础词库…" :
        dictionary()?.phase === "waiting" ? "基础词库等待中…" :
        dictionary()?.version ? `已安装 ${dictionary()?.version}` : "尚未安装基础词库"}</Text>
      <If when={dictionary()?.error}>
        <Text style={{ color: lightTheme.errorText }}>{dictionary()?.error}</Text>
      </If>
      <If when={dictionary()?.hint}><Text style={caption}>{dictionary()?.hint}</Text></If>
      <If when={dictionary()?.phase === "confirm"}>
        <View style={{ gap: 8 }}>
          <Text style={text}>{`新版本不再提供：${dictionary()?.dropped.join("、")}。确认去掉后才能更新。`}</Text>
          <SettingsAction label="确认去掉并更新" onPress={() => void command("dictionaryCommand", "confirm")} />
          <SettingsAction label="取消更新" onPress={() => void command("dictionaryCommand", "cancel")} />
        </View>
      </If>
      <If when={dictionary()?.canImport}>
        <SettingsAction label="导入 .lx 词库" disabled={dictionaryBusy()}
          onPress={() => void command("dictionaryCommand", "import")} />
      </If>
      <If when={dictionary()?.canDownload}>
        <SettingsAction disabled={dictionaryBusy()}
          label={dictionary()?.phase === "failed" ? "重试" : dictionary()?.version ? "从词库通道安装" : "下载基础词库"}
          spoken={dictionary()?.phase === "failed" ? "重试下载基础词库" : undefined}
          onPress={() => void command("dictionaryCommand", "download")} />
      </If>
      <If when={dictionary() && !dictionary()?.canDownload}><Text style={caption}>尚未配置 HTTPS 词库通道</Text></If>

      <Text style={heading}>辅助码表</Text>
      <If when={resources() && !resources()?.tables.length}>
        <Text style={caption}>当前词库没有可下载的辅助码表</Text>
      </If>
      <Each of={resources()?.tables ?? []} key={row => row.id}>{item}</Each>
      <If when={resources()?.extensions.length}>
        <Text style={heading}>可下载扩展</Text>
      </If>
      <Each of={resources()?.extensions ?? []} key={row => row.id}>{item}</Each>
      <If when={loadError()}><Text style={text}>{loadError()}</Text></If>
      <If when={message()}><Text style={text}>{message()}</Text></If>
    </Scroll>
  );

  return (
    <If when={license()} else={page()}>
      <LicensePage name={license()?.name ?? ""} text={license()?.text ?? ""} onClose={() => license.set(null)} />
    </If>
  );
}

mount(() => <Settings />);
