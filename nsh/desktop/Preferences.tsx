import { Scroll, signal, Text, View } from "nsh";
import { Button, Slider, Switch } from "nsh/base";
import { windowState } from "nsh/desktop";
import { activeTheme } from "./theme";
import type {
  DesktopInfo,
  DesktopSettings,
  DictionaryEntry,
  DictionaryLibrarySnapshot,
  DictionaryOperationStatus,
  DictionaryRole,
  LearningOperationStatus,
  LearningStatistics,
  SupplementalSources,
} from "./native";

const schemes = [
  { code: "quanpin", label: "全拼" },
  { code: "xiaohe", label: "小鹤双拼" },
  { code: "ziranma", label: "自然码" },
  { code: "microsoft", label: "微软双拼" },
  { code: "sogou", label: "搜狗双拼" },
  { code: "abc", label: "智能 ABC" },
  { code: "jiajia", label: "拼音加加" },
  { code: "ziguang", label: "紫光双拼" },
] as const;

const initialFuzzy = [
  { label: "z ↔ zh", bit: 1 << 0 },
  { label: "c ↔ ch", bit: 1 << 1 },
  { label: "s ↔ sh", bit: 1 << 2 },
  { label: "n ↔ l", bit: 1 << 3 },
  { label: "f ↔ h", bit: 1 << 4 },
  { label: "r ↔ l", bit: 1 << 5 },
] as const;

const finalFuzzy = [
  { label: "an ↔ ang", bit: 1 << 6 },
  { label: "en ↔ eng", bit: 1 << 7 },
  { label: "in ↔ ing", bit: 1 << 8 },
  { label: "ian ↔ iang", bit: 1 << 9 },
  { label: "uan ↔ uang", bit: 1 << 10 },
] as const;

type PreferenceCategory = "general" | "candidateWindow" | "chineseInput" | "fuzzy" | "dictionary";

type ConfirmationKind = "statistics" | "expressions";
type ConfirmationRequest = {
  kind: ConfirmationKind;
  category: PreferenceCategory;
  epoch: number;
  stateKey: string;
};

const categories: readonly { id: PreferenceCategory; label: string }[] = [
  { id: "general", label: "通用" },
  { id: "candidateWindow", label: "候选窗口" },
  { id: "chineseInput", label: "中文输入" },
  { id: "fuzzy", label: "模糊音" },
  { id: "dictionary", label: "词库" },
];

export function Preferences(props: {
  settings: DesktopSettings;
  dictionary: DesktopInfo | null;
  supplementalSources: SupplementalSources;
  dictionaryLibrary: DictionaryLibrarySnapshot;
  learning: LearningStatistics;
  dictionaryOperation: DictionaryOperationStatus | null;
  learningOperation: LearningOperationStatus | null;
  maintenanceError: string;
  pendingExport: { token: number; id: string; destination: string } | null;
  onImport: (role: DictionaryRole) => void;
  onSelectBase: (id: string) => void;
  onToggleExtension: (id: string, enabled: boolean) => void;
  onExport: (id: string) => void;
  onConfirmExport: () => void;
  onCancelExport: () => void;
  onClearStatistics: () => void;
  onClearPersonalExpressions: () => void;
  onApply: (settings: DesktopSettings) => void;

  onReload: () => void;
  onClose: () => void;
}) {
  const theme = activeTheme();
  const category = signal<PreferenceCategory>("general");
  const compactLayout = () => (windowState()?.contentBounds.size.width ?? 1000) < 760;
  const confirmationEpoch = signal(0);
  const confirmStatistics = signal<ConfirmationRequest | null>(null);
  const confirmExpressions = signal<ConfirmationRequest | null>(null);
  const textStyle = { color: theme.candidateText };
  const secondaryStyle = { color: theme.candidateSecondaryText };

  function maintenanceStateKey() {
    return JSON.stringify({
      settings: props.settings,
      library: props.dictionaryLibrary,
      learning: props.learning,
      dictionaryOperation: props.dictionaryOperation,
      learningOperation: props.learningOperation,
      maintenanceError: props.maintenanceError,
    });
  }

  function invalidateConfirmations() {
    confirmationEpoch.update((epoch) => epoch + 1);
    confirmStatistics.set(null);
    confirmExpressions.set(null);
  }

  function requestConfirmation(kind: ConfirmationKind) {
    const request = { kind, category: category(), epoch: confirmationEpoch(), stateKey: maintenanceStateKey() };
    if (kind === "statistics") confirmStatistics.set(request);
    else confirmExpressions.set(request);
  }

  function isCurrentConfirmation(request: ConfirmationRequest | null, kind: ConfirmationKind) {
    return request?.kind === kind
      && request.epoch === confirmationEpoch()
      && request.category === category()
      && request.stateKey === maintenanceStateKey();
  }

  const providedApply = props.onApply;
  function applySettings(next: DesktopSettings) {
    invalidateConfirmations();
    providedApply(next);
  }

  function reloadSettings() {
    invalidateConfirmations();
    props.onReload();
  }

  function importDictionary(role: DictionaryRole) {
    invalidateConfirmations();
    props.onImport(role);
  }

  function selectBase(id: string) {
    invalidateConfirmations();
    props.onSelectBase(id);
  }

  function toggleExtension(id: string, enabled: boolean) {
    invalidateConfirmations();
    props.onToggleExtension(id, enabled);
  }

  function exportDictionary(id: string) {
    invalidateConfirmations();
    props.onExport(id);
  }
  function dictionaryOperationText() {
    const operation = props.dictionaryOperation;
    if (!operation) return "";
    if (operation.cancelled) return "词库操作：已取消";
    if (!operation.applied && operation.saved && !operation.error) return "词库操作：已保存";
    if (!operation.applied) return `词库操作：未应用${operation.error ? ` · ${operation.error}` : ""}`;
    return `词库操作：${operation.saved ? "已应用且已保存" : "已生效但未保存"}${operation.error ? ` · ${operation.error}` : ""}`;
  }

  function learningOperationText() {
    const operation = props.learningOperation;
    if (!operation) return "";
    return `学习操作：${operation.applied ? "已应用" : "未应用"}${operation.error ? ` · ${operation.error}` : ""}`;
  }

  function fuzzySwitches(items: readonly { label: string; bit: number }[]) {
    return (
      <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 8 }}>
        <Each of={items} key={(item) => item.bit}>
          {(item) => (
            <Switch
              checked={(props.settings.fuzzyMask & item().bit) !== 0}
              accessibilityLabel={item().label}
              onChange={(event) => {
                const bit = item().bit;
                applySettings({
                  ...props.settings,
                  fuzzyMask: event.checked
                    ? props.settings.fuzzyMask | bit
                    : props.settings.fuzzyMask & ~bit,
                });
              }}
              trackStyle={{ width: 34, height: 18, backgroundColor: theme.divider }}
              checkedStyle={{ backgroundColor: theme.selectionBackground }}
              thumbStyle={{ width: 14, height: 14, backgroundColor: theme.selectionText }}
            >
              <Text style={textStyle}>{item().label}</Text>
            </Switch>
          )}
        </Each>
      </View>
    );
  }

  function generalPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>候选</Text>
        <Text style={secondaryStyle}>每页候选：{props.settings.pageSize}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Each of={[5, 6, 7, 8]} key={(size) => size}>
            {(size) => (
              <Button
                accessibilityLabel={`每页候选 ${size()} 个`}
                selected={props.settings.pageSize === size()}
                selectedStyle={{ backgroundColor: theme.selectionBackground }}
                onPress={() => applySettings({ ...props.settings, pageSize: size() })}
              >
                <Text style={textStyle}>{size()} 个</Text>
              </Button>
            )}
          </Each>
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <Switch
            checked={props.settings.learningPaused}
            accessibilityLabel="暂停学习"
            onChange={(event) => applySettings({ ...props.settings, learningPaused: event.checked })}
            trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
            checkedStyle={{ backgroundColor: theme.selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
          >
            <Text style={textStyle}>暂停学习</Text>
          </Switch>
          <Text style={secondaryStyle}>暂停学习：{props.settings.learningPaused ? "是" : "否"}</Text>
        </View>
        <Text style={secondaryStyle}>主动选词调频次数：{props.settings.selectionThreshold} 次</Text>

        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Each of={[1, 2, 3, 4]} key={(threshold) => threshold}>
            {(threshold) => (
              <Button
                accessibilityLabel={`主动选词调频次数 ${threshold()} 次`}
                selected={props.settings.selectionThreshold === threshold()}
                selectedStyle={{ backgroundColor: theme.selectionBackground }}
                onPress={() => applySettings({ ...props.settings, selectionThreshold: threshold() })}
              >
                <Text style={textStyle}>{threshold()} 次</Text>
              </Button>
            )}
          </Each>
        </View>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>学习维护</Text>
        <Text style={secondaryStyle}>学习状态：{props.learning.learningEnabled ? "已启用" : "已停用"}</Text>
        <Text style={secondaryStyle}>用户词：{props.learning.userWords} · 计数：{props.learning.counts} · n-gram：{props.learning.ngrams} · tick：{props.learning.tick}</Text>
        <Text style={secondaryStyle}>丢弃：{props.learning.droppedEntries} · 跳过：{props.learning.skippedLines} · 阻止文件：{props.learning.blockedFiles} · 损坏文件：{props.learning.corruptFiles}</Text>
        <If when={props.learning.statisticsClearPending}>
          <Text style={secondaryStyle}>统计清理：等待学习器确认</Text>
        </If>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button accessibilityLabel="清除学习统计" onPress={() => { invalidateConfirmations(); requestConfirmation("statistics"); }}><Text style={textStyle}>清除学习统计</Text></Button>
          <Button accessibilityLabel="清除个人表达" onPress={() => { invalidateConfirmations(); requestConfirmation("expressions"); }}><Text style={textStyle}>清除个人表达</Text></Button>
        </View>
        <Text style={secondaryStyle}>修改后从下一次组合开始生效</Text>
        <If when={confirmStatistics() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme.divider }}>
            <Text style={secondaryStyle}>确认清除学习统计？用户词内容保留，计数、n-gram 与表达统计会清除。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button accessibilityLabel="确认清除学习统计" onPress={() => {
                const request = confirmStatistics();
                if (!isCurrentConfirmation(request, "statistics")) { confirmStatistics.set(null); return; }
                confirmStatistics.set(null);
                invalidateConfirmations();
                props.onClearStatistics();
              }}><Text style={textStyle}>确认清除统计</Text></Button>
              <Button accessibilityLabel="取消清除学习统计" onPress={() => confirmStatistics.set(null)}><Text style={textStyle}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={confirmExpressions() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme.divider }}>
            <Text style={secondaryStyle}>确认清除个人表达？表达词条与读音会删除，用户词与其他统计保留。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button accessibilityLabel="确认清除个人表达" onPress={() => {
                const request = confirmExpressions();
                if (!isCurrentConfirmation(request, "expressions")) { confirmExpressions.set(null); return; }
                confirmExpressions.set(null);
                invalidateConfirmations();
                props.onClearPersonalExpressions();
              }}><Text style={textStyle}>确认清除个人表达</Text></Button>
              <Button accessibilityLabel="取消清除个人表达" onPress={() => confirmExpressions.set(null)}><Text style={textStyle}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={props.learningOperation !== null}>
          <Text style={secondaryStyle}>{learningOperationText()}</Text>
        </If>
        <If when={props.maintenanceError.length > 0}>
          <Text style={secondaryStyle}>{props.maintenanceError}</Text>
        </If>
      </View>
    );
  }

  function candidateWindowPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>候选窗口</Text>
        <Text style={secondaryStyle}>候选方向：{props.settings.candidateOrientation}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="横排 · horizontal"
            selected={props.settings.candidateOrientation === "horizontal"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, candidateOrientation: "horizontal" })}
          ><Text style={textStyle}>横排 · horizontal</Text></Button>
          <Button
            accessibilityLabel="竖排 · vertical"
            selected={props.settings.candidateOrientation === "vertical"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, candidateOrientation: "vertical" })}
          ><Text style={textStyle}>竖排 · vertical</Text></Button>
        </View>
        <Text style={secondaryStyle}>横向宽度：{props.settings.candidateHorizontalWidth}</Text>
        <View style={{ flexDirection: "row", minWidth: 280, gap: 8 }}>
          <Slider
            accessibilityLabel="横向候选宽度"
            min={280}
            max={800}
            step={1}
            value={props.settings.candidateHorizontalWidth}
            onChangeEnd={(event) => {
              if (typeof event.value !== "number") return;
              applySettings({ ...props.settings, candidateHorizontalWidth: event.value });
            }}
            style={{ flex: 1, minWidth: 280, minHeight: 28 }}
            trackStyle={{ height: 20 }}
            indicatorStyle={{ height: 4, backgroundColor: theme.divider }}
            rangeStyle={{ backgroundColor: theme.selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionBackground }}
          />
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <Switch
            checked={props.settings.showPinyinInCandidates}
            accessibilityLabel="候选中显示拼音"
            onChange={(event) => applySettings({ ...props.settings, showPinyinInCandidates: event.checked })}
            trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
            checkedStyle={{ backgroundColor: theme.selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
          >
            <Text style={textStyle}>候选中显示拼音</Text>
          </Switch>
          <Text style={secondaryStyle}>拼音辅助行：{props.settings.showPinyinInCandidates ? "显示" : "隐藏"}</Text>
        </View>
      </View>
    );
  }

  function supplementalSwitch(
    label: string,
    source: SupplementalSources["english"] | SupplementalSources["emoji"],
    onChange: (checked: boolean) => void,
  ) {
    return (
      <View style={{ flexDirection: "column", gap: 4 }}>
        <Switch
          checked={source.enabled}
          accessibilityLabel={label}
          onChange={(event) => onChange(event.checked)}
          trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
          checkedStyle={{ backgroundColor: theme.selectionBackground }}
          thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
        >
          <Text style={textStyle}>{label}</Text>
        </Switch>
        <Text style={secondaryStyle}>
          {label}：{source.available ? "可用" : "不可用"} · {source.enabled ? "已启用" : "已停用"}
        </Text>
        <If when={source.error.length > 0}>
          <Text style={secondaryStyle}>{source.error}</Text>
        </If>
        <If when={props.supplementalSources.pending && props.supplementalSources.pendingMessage.length > 0}>
          <Text style={secondaryStyle}>{props.supplementalSources.pendingMessage}</Text>
        </If>
      </View>
    );
  }
  function chineseInputPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>输入方案</Text>
        <Text style={secondaryStyle}>输入方案：{props.settings.inputScheme}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Each of={schemes} key={(scheme) => scheme.code}>
            {(scheme) => (
              <Button
                accessibilityLabel={`${scheme().label} · ${scheme().code}`}
                selected={props.settings.inputScheme === scheme().code}
                selectedStyle={{ backgroundColor: theme.selectionBackground }}
                onPress={() => applySettings({ ...props.settings, inputScheme: scheme().code })}
              >
                <Text style={textStyle}>{scheme().label} · {scheme().code}</Text>
              </Button>
            )}
          </Each>
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <Switch
            checked={props.settings.jianpinEnabled}
            accessibilityLabel="启用简拼"
            onChange={(event) => applySettings({ ...props.settings, jianpinEnabled: event.checked })}
            trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
            checkedStyle={{ backgroundColor: theme.selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
          >
            <Text style={textStyle}>启用简拼</Text>
          </Switch>
          <Text style={secondaryStyle}>简拼：{props.settings.jianpinEnabled ? "已启用" : "已停用"}</Text>
        </View>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>模式与标点</Text>
        <Text style={secondaryStyle}>中英文切换键：{props.settings.inputModeSwitchKey === "shift" ? "Shift" : props.settings.inputModeSwitchKey === "control" ? "Control" : props.settings.inputModeSwitchKey === "capsLock" ? "Caps Lock" : "已禁用"}</Text>
        <Text style={secondaryStyle}>Caps Lock 选择会同时切换中英文模式；Windows 仍负责 Caps Lock 的字母大小写。禁用后不响应修饰键切换。</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {([
            ["shift", "Shift"], ["control", "Control"], ["capsLock", "Caps Lock"], ["disabled", "已禁用"],
          ] as const).map(([value, label]) => (
            <Button
              accessibilityLabel={`中英文切换键 ${label}`}
              selected={props.settings.inputModeSwitchKey === value}
              selectedStyle={{ backgroundColor: theme.selectionBackground }}
              onPress={() => applySettings({ ...props.settings, inputModeSwitchKey: value })}
            ><Text style={textStyle}>{label}</Text></Button>
          ))}
        </View>
        <Text style={secondaryStyle}>中文标点：{props.settings.chinesePunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="中文标点全角"
            selected={props.settings.chinesePunctuationMode === "fullwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, chinesePunctuationMode: "fullwidth" })}
          ><Text style={textStyle}>全角</Text></Button>
          <Button
            accessibilityLabel="中文标点半角"
            selected={props.settings.chinesePunctuationMode === "halfwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, chinesePunctuationMode: "halfwidth" })}
          ><Text style={textStyle}>半角</Text></Button>
        </View>
        <Text style={secondaryStyle}>英文标点：{props.settings.englishPunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="英文标点全角"
            selected={props.settings.englishPunctuationMode === "fullwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, englishPunctuationMode: "fullwidth" })}
          ><Text style={textStyle}>全角</Text></Button>
          <Button
            accessibilityLabel="英文标点半角"
            selected={props.settings.englishPunctuationMode === "halfwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => applySettings({ ...props.settings, englishPunctuationMode: "halfwidth" })}
          ><Text style={textStyle}>半角</Text></Button>
        </View>
        <Switch
          checked={props.settings.smartPunctuationEnabled}
          accessibilityLabel="启用智能标点"
          onChange={(event) => applySettings({ ...props.settings, smartPunctuationEnabled: event.checked })}
          trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
          checkedStyle={{ backgroundColor: theme.selectionBackground }}
          thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
        ><Text style={textStyle}>智能标点</Text></Switch>
        <Text style={secondaryStyle}>Caps Lock 大小写由 Windows 保持；中文模式使用输入法标点策略，英文模式保留英文大小写与直接文本。</Text>
        {supplementalSwitch(
          "英文候选",
          props.supplementalSources.english,
          (checked) => applySettings({ ...props.settings, englishCandidatesEnabled: checked }),
        )}
        {supplementalSwitch(
          "Emoji 候选",
          props.supplementalSources.emoji,
          (checked) => applySettings({ ...props.settings, emojiCandidatesEnabled: checked }),
        )}
      </View>
    );
  }

  function fuzzyPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>声母模糊</Text>
        {fuzzySwitches(initialFuzzy)}
        <Text style={{ fontSize: 18, color: theme.candidateText }}>韵母模糊</Text>
        {fuzzySwitches(finalFuzzy)}
      </View>
    );
  }

  function dictionaryPage() {
    const activeExtensions = props.dictionaryLibrary.enabledExtensionIds;
    const pendingBase = props.dictionaryLibrary.pendingDesiredBaseId;
    const pendingExtensions = props.dictionaryLibrary.pendingEnabledExtensionIds;
    function entryLine(entry: DictionaryEntry) {
      const active = entry.id === props.dictionaryLibrary.effectiveBaseId || activeExtensions.includes(entry.id);
      const pending = entry.id === pendingBase || pendingExtensions.includes(entry.id);
      return (
        <View style={{ flexDirection: "column", gap: 3, padding: 8, borderWidth: 1, borderColor: theme.divider }}>
          <Text style={textStyle}>{entry.displayName} · {entry.role} · {entry.id}</Text>
          <Text style={secondaryStyle}>路径：{entry.path}</Text>
          <Text style={secondaryStyle}>大小：{entry.byteLength} bytes · SHA-256：{entry.sha256}</Text>
          <Text style={secondaryStyle}>词条：{entry.entryCount} · 键数：{entry.keyCount} · {entry.bundled ? "bundled" : "private"} · {entry.available ? "可用" : "不可用"}</Text>
          <Text style={secondaryStyle}>状态：{active ? "已生效" : "未启用"}{pending ? " · 待应用" : ""}</Text>
          <If when={Boolean(entry.error)}>
            <Text style={secondaryStyle}>{entry.error ?? ""}</Text>
          </If>
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            <If when={entry.role === "base"}>
              <Button accessibilityLabel={`选择基础词库 ${entry.id}`} selected={entry.id === props.dictionaryLibrary.effectiveBaseId} onPress={() => selectBase(entry.id)}><Text style={textStyle}>选择基础词库</Text></Button>
            </If>
            <If when={entry.role === "extension"}>
              <Switch checked={activeExtensions.includes(entry.id)} accessibilityLabel={`启用扩展词库 ${entry.id}`} onChange={(event) => toggleExtension(entry.id, event.checked)} trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }} checkedStyle={{ backgroundColor: theme.selectionBackground }} thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}><Text style={textStyle}>启用扩展</Text></Switch>
            </If>
          <If when={active}>
            <Button accessibilityLabel={`导出词库 ${entry.id}`} onPress={() => exportDictionary(entry.id)}><Text style={textStyle}>导出</Text></Button>
          </If>
          </View>
          <If when={props.pendingExport?.id === entry.id}>
            <View style={{ flexDirection: "column", gap: 4 }}>
              <Text style={secondaryStyle}>目标已存在或需要覆盖确认：{props.pendingExport?.destination}</Text>
              <View style={{ flexDirection: "row", gap: 6 }}>
                <Button accessibilityLabel={`确认覆盖导出 ${entry.id}`} onPress={props.onConfirmExport}><Text style={textStyle}>确认覆盖导出</Text></Button>
                <Button accessibilityLabel={`取消导出 ${entry.id}`} onPress={props.onCancelExport}><Text style={textStyle}>取消导出</Text></Button>
              </View>
            </View>
          </If>
        </View>
      );
    }
    return (
      <View style={{ flexDirection: "column", gap: 6 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>词库与方案</Text>
        <If when={props.dictionary !== null}>
          <Text style={secondaryStyle}>词库路径：{props.dictionary?.dictionaryPath ?? ""}</Text>
          <Text style={secondaryStyle}>方案信息：{props.dictionary?.scheme ?? ""} ({props.dictionary?.schemeCode ?? 0})</Text>
          <Text style={secondaryStyle}>词条：{props.dictionary?.entryCount ?? 0} · 键数：{props.dictionary?.keyCount ?? 0}</Text>
          <Text style={secondaryStyle}>语言模型：{props.dictionary?.hasLanguageModel ? "有" : "无"} · 学习器：{props.dictionary?.hasLearner ? "有" : "无"}</Text>
        </If>

        <Text style={secondaryStyle}>当前基础词库：{props.dictionaryLibrary.effectiveBaseId}</Text>
        <Text style={secondaryStyle}>当前扩展词库：{activeExtensions.length ? activeExtensions.join("、") : "无"}</Text>

        <If when={(pendingBase !== null && pendingBase !== undefined) || pendingExtensions.length > 0 || Boolean(props.dictionaryLibrary.pendingMessage)}>
          <Text style={secondaryStyle}>待应用：基础 {pendingBase ?? "—"} · 扩展 {pendingExtensions.join("、") || "无"} · {props.dictionaryLibrary.pendingMessage ?? "等待空闲应用"}</Text>
        </If>
        <If when={props.dictionaryOperation !== null}>
          <Text style={secondaryStyle}>{dictionaryOperationText()}</Text>
        </If>
        <If when={Boolean(props.dictionaryLibrary.libraryError)}>
          <Text style={secondaryStyle}>{props.dictionaryLibrary.libraryError ?? ""}</Text>
        </If>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button accessibilityLabel="导入基础词库" onPress={() => importDictionary("base")}><Text style={textStyle}>导入基础词库</Text></Button>
          <Button accessibilityLabel="导入扩展词库" onPress={() => importDictionary("extension")}><Text style={textStyle}>导入扩展词库</Text></Button>
        </View>
        <Each of={props.dictionaryLibrary.entries} key={(entry) => entry.id}>
          {(entry) => entryLine(entry())}
        </Each>
        <If when={props.dictionary === null}>
          <Text style={secondaryStyle}>词库信息不可用</Text>
        </If>
      </View>
    );
  }

  function activePage() {
    switch (category()) {
      case "candidateWindow": return candidateWindowPage();
      case "chineseInput": return chineseInputPage();
      case "fuzzy": return fuzzyPage();
      case "dictionary": return dictionaryPage();
      case "general": return generalPage();
    }
  }

  return (
    <View style={{ flex: 1, flexDirection: "column", gap: 12 }}>
      <View style={{ flexDirection: "row", alignItems: "center", flexWrap: "wrap", gap: 12 }}>
        <Text style={{ fontSize: 24, color: theme.candidateText }}>设置</Text>
        <Button onPress={reloadSettings}><Text style={textStyle}>重新读取配置</Text></Button>
        <Button onPress={props.onClose}><Text style={textStyle}>返回工作台</Text></Button>
      </View>
      <View
        style={{
          flex: 1,
          minHeight: 0,
          flexDirection: compactLayout() ? "column" : "row",
          gap: 12,
        }}
      >
        <View
          accessibilityLabel={compactLayout() ? "设置导航布局：顶部导航" : "设置导航布局：左侧栏"}
          style={compactLayout()
            ? { flexDirection: "row", flexWrap: "wrap", gap: 6 }
            : { flexDirection: "column", gap: 6, width: 180, flexShrink: 0 }}
        >
          <Each of={categories} key={(item) => item.id}>
            {(item) => (
              <Button
                accessibilityLabel={`设置分类：${item().label}`}
                selected={category() === item().id}
                selectedStyle={{ backgroundColor: theme.selectionBackground }}
                onPress={() => { invalidateConfirmations(); category.set(item().id); }}
              >
                <Text style={textStyle}>{item().label}</Text>
              </Button>
            )}
          </Each>
        </View>
        <Scroll
          style={{ flex: 1, minWidth: 0, minHeight: 0 }}
          contentStyle={{ flexDirection: "column", gap: 14, paddingBottom: 16 }}
        >
          {activePage()}
        </Scroll>
      </View>
    </View>
  );
}
