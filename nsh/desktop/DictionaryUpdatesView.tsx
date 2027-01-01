import { signal, Text, View } from "nsh";
import { preferenceButtonStyle, SettingsSwitch, preferenceLayout } from "./PreferenceLayout";
import { Button } from "nsh/base";
import { activeTheme } from "./theme";
import type { DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

const labels: Record<string, string> = {
  idle: "等待检查", checking: "正在检查词库更新", available: "发现可用词库更新", downloading: "正在下载词库",
  readyToActivate: "下载完成，输入结束后生效", current: "词库已就绪", incompatible: "没有可用的新词库", failed: "词库更新未完成",
};
export function DictionaryUpdatesView(props: {
  state: DictionaryUpdateState | null;
  onCommand: (action: DictionaryUpdateAction, checks?: boolean, install?: boolean) => void;
  /** `confirmedDropped` are the downloaded resources the user agreed to lose. */
  onInstall: (confirmedDropped: string[]) => void;
}) {
  // What the user was asked about; a different release or set needs a new question.
  const asked = signal<string | null>(null);
  const offer = () => JSON.stringify([props.state?.availableReleaseId, props.state?.droppedResourceIds]);
  const dropped = () => props.state?.phase === "available" ? props.state.droppedResourceIds : [];
  const droppedNames = () => dropped()
    .map((id) => props.state?.optionalResources.find((resource) => resource.id === id)?.name ?? id).join("、");
  function install() {
    if (dropped().length) asked.set(offer());
    else props.onInstall([]);
  }
  const theme = activeTheme();
  const text = { fontSize: 13, color: theme.settingsText };
  const secondary = { fontSize: 13, color: theme.settingsSecondaryText };
  return (
    <View style={{ flexDirection: "column", gap: 8 }}>
      <Text style={{ fontSize: preferenceLayout.sectionTitleSize, fontWeight: "bold", color: theme.settingsText }}>词库初始化与更新</Text>
      <Text style={text}>{labels[props.state?.phase ?? "idle"] ?? "正在读取词库状态"}</Text>
      <Text style={secondary}>当前版本：{props.state?.activeReleaseId ?? "尚未初始化"} · 可用版本：{props.state?.availableReleaseId ?? "无"}</Text>
      <If when={props.state?.activeWithdrawn}><Text style={{ color: theme.errorText }}>当前词库已撤回，请更新或回退。</Text></If>
      <If when={props.state?.message}><Text style={{ color: theme.errorText }}>{props.state?.message ?? ""}</Text></If>
      <If when={props.state?.phase === "downloading"}>
        <Text style={secondary}>{((props.state?.downloadedBytes ?? 0) / 1048576).toFixed(1)} / {((props.state?.totalBytes ?? 0) / 1048576).toFixed(1)} MB</Text>
      </If>
      <SettingsSwitch accessibilityLabel="自动检查并提醒" checked={props.state?.policy.automaticChecks ?? true}
        onChange={(event) => props.onCommand("policy", event.checked, props.state?.policy.automaticInstall ?? false)}>
        <Text style={text}>自动检查并提醒</Text>
      </SettingsSwitch>
      <SettingsSwitch accessibilityLabel="自动下载，在输入结束后生效" checked={props.state?.policy.automaticInstall ?? false}
        onChange={(event) => props.onCommand("policy", props.state?.policy.automaticChecks ?? true, event.checked)}>
        <Text style={text}>自动下载，在输入结束后生效</Text>
      </SettingsSwitch>
      <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 8 }}>
        <Button accessibilityLabel="立即检查" style={preferenceButtonStyle()} disabled={props.state?.phase === "downloading" || props.state?.phase === "checking"} onPress={() => props.onCommand("check")}><Text style={text}>立即检查</Text></Button>
        <Button style={preferenceButtonStyle()} disabled={props.state?.phase !== "available"} onPress={install}><Text style={text}>下载更新</Text></Button>
        <Button style={preferenceButtonStyle()} disabled={props.state?.phase !== "available" || props.state?.activeWithdrawn} onPress={() => props.onCommand("ignore")}><Text style={text}>忽略此版本</Text></Button>
        <Button style={preferenceButtonStyle()} disabled={!props.state?.canRollback} onPress={() => props.onCommand("rollback")}><Text style={text}>回退上一版</Text></Button>
        <If when={props.state?.phase === "downloading"}><Button style={preferenceButtonStyle()} onPress={() => props.onCommand("cancel")}><Text style={text}>取消下载</Text></Button></If>
      </View>
      <If when={dropped().length > 0}>
        <Text style={{ color: theme.errorText }}>新版本不再提供：{droppedNames()}。自动更新已暂停。</Text>
      </If>
      <If when={dropped().length > 0 && asked() === offer()}>
        <Text style={text}>下载这次更新会去掉已下载的 {droppedNames()}，确认继续吗？</Text>
        <View style={{ flexDirection: "row", gap: 8 }}>
          <Button style={preferenceButtonStyle()} onPress={() => {
            if (asked() !== offer()) return;
            asked.set(null);
            props.onInstall([...dropped()]);
          }}><Text style={text}>确认去掉并下载</Text></Button>
          <Button style={preferenceButtonStyle()} onPress={() => asked.set(null)}><Text style={text}>暂不更新</Text></Button>
        </View>
      </If>
      <Text style={secondary}>首次使用自动初始化。词库按基础、扩展和辅助码分类保存在配置目录的 dict 文件夹，可随配置一起备份。</Text>
    </View>
  );
}
