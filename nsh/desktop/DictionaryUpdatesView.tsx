import { Text, View } from "nsh";
import { Button, Switch } from "nsh/base";
import { activeTheme } from "./theme";
import type { DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

const labels: Record<string, string> = {
  idle: "等待检查", checking: "正在检查词库更新", available: "发现可用词库更新", downloading: "正在下载词库",
  readyToActivate: "下载完成，输入结束后生效", current: "词库已就绪", incompatible: "新词库需要更新 App", failed: "词库更新未完成",
};
export function DictionaryUpdatesView(props: {
  state: DictionaryUpdateState | null;
  onCommand: (action: DictionaryUpdateAction, checks?: boolean, install?: boolean) => void;
}) {
  const theme = activeTheme();
  const text = { color: theme.candidateText };
  const secondary = { color: theme.candidateSecondaryText };
  return (
    <View style={{ flexDirection: "column", gap: 8 }}>
      <Text style={{ fontSize: 18, color: theme.candidateText }}>词库初始化与更新</Text>
      <Text style={text}>{labels[props.state?.phase ?? "idle"] ?? "正在读取词库状态"}</Text>
      <Text style={secondary}>当前版本：{props.state?.activeReleaseId ?? "尚未初始化"} · 可用版本：{props.state?.availableReleaseId ?? "无"}</Text>
      <If when={props.state?.activeWithdrawn}><Text style={{ color: theme.errorText }}>当前词库已撤回，请更新或回退。</Text></If>
      <If when={props.state?.message}><Text style={{ color: theme.errorText }}>{props.state?.message ?? ""}</Text></If>
      <If when={props.state?.phase === "downloading"}>
        <Text style={secondary}>{((props.state?.downloadedBytes ?? 0) / 1048576).toFixed(1)} / {((props.state?.totalBytes ?? 0) / 1048576).toFixed(1)} MB</Text>
      </If>
      <Switch checked={props.state?.policy.automaticChecks ?? true}
        onChange={(event) => props.onCommand("policy", event.checked, props.state?.policy.automaticInstall ?? false)}
        trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }} checkedStyle={{ backgroundColor: theme.selectionBackground }}
        thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}>
        <Text style={text}>自动检查并提醒</Text>
      </Switch>
      <Switch checked={props.state?.policy.automaticInstall ?? false}
        onChange={(event) => props.onCommand("policy", props.state?.policy.automaticChecks ?? true, event.checked)}
        trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }} checkedStyle={{ backgroundColor: theme.selectionBackground }}
        thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}>
        <Text style={text}>自动下载，在输入结束后生效</Text>
      </Switch>
      <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 8 }}>
        <Button disabled={props.state?.phase === "downloading" || props.state?.phase === "checking"} onPress={() => props.onCommand("check")}><Text style={text}>立即检查</Text></Button>
        <Button disabled={props.state?.phase !== "available"} onPress={() => props.onCommand("install")}><Text style={text}>下载更新</Text></Button>
        <Button disabled={props.state?.phase !== "available" || props.state?.activeWithdrawn} onPress={() => props.onCommand("ignore")}><Text style={text}>忽略此版本</Text></Button>
        <Button disabled={!props.state?.canRollback} onPress={() => props.onCommand("rollback")}><Text style={text}>回退上一版</Text></Button>
        <If when={props.state?.phase === "downloading"}><Button onPress={() => props.onCommand("cancel")}><Text style={text}>取消下载</Text></Button></If>
      </View>
      <Text style={secondary}>首次使用自动初始化。词库按基础、扩展和辅助码分类保存在配置目录的 dict 文件夹，可随配置一起备份。</Text>
    </View>
  );
}
