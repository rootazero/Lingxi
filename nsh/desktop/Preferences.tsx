import { computed, effect, Scroll, signal, Text, View } from "nsh";
import type { JSX } from "nsh";
import { Button, Input, Select, Slider, Switch } from "nsh/base";
import { windowState } from "nsh/desktop";
import { cloudScopes } from "./native";
import { activeTheme } from "./theme";
import { voiceStatus } from "./voiceStatus";
import type {
  VoiceState,
  DesktopInfo,
  DesktopSettings,
  AiPreferences,
  AiState,
  AiSettingsDraft,
  DictionaryEntry,
  DictionaryLibrarySnapshot,
  DictionaryOperationStatus,
  DictionaryRole,
  LearningOperationStatus,
  LearningStatistics,
  SupplementalSources,
} from "./native";
import { DictionaryUpdatesView } from "./DictionaryUpdatesView";
import type { DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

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

type PreferenceCategory = "general" | "candidateWindow" | "chineseInput" | "fuzzy" | "cloud" | "voice" | "dictionary" | "statistics";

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
  { id: "cloud", label: "云服务" },
  { id: "voice", label: "语音输入" },
  { id: "dictionary", label: "词库" },
  { id: "statistics", label: "统计" },
];

export function Preferences(props: {
  settings: DesktopSettings;
  voice: VoiceState;
  aiPreferences: AiPreferences;
  aiState: AiState;
  aiDraft: AiSettingsDraft;
  aiSaveStatus: { saved: boolean; message: string };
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
  dictionaryUpdates?: DictionaryUpdateState | null;
  onDictionaryCommand?: (action: DictionaryUpdateAction, checks?: boolean, install?: boolean) => void;
  onApply: (settings: DesktopSettings) => void;
  onAiDraftChange: (patch: Partial<AiSettingsDraft>) => void;
  onSaveAi: () => void;
  onCloudConsent: (scope: string, granted: boolean) => void;
}) {
  const theme = computed(activeTheme);
  const category = signal<PreferenceCategory>("general");
  const pendingConsent = signal<{ scope: string; endpoint: string } | null>(null);
  const compactLayout = () => (windowState()?.contentBounds.size.width ?? 1000) < 760;
  const confirmationEpoch = signal(0);
  const confirmStatistics = signal<ConfirmationRequest | null>(null);
  const confirmExpressions = signal<ConfirmationRequest | null>(null);
  const textStyle = () => ({ fontSize: 13, color: theme().settingsText });
  const secondaryStyle = () => ({ fontSize: 13, color: theme().settingsSecondaryText });

  function SettingsSwitch(field: { checked: boolean; accessibilityLabel: string; onChange: (event: { checked: boolean }) => void; children?: JSX.Element }) {
    return <Switch checked={field.checked} accessibilityLabel={field.accessibilityLabel} onChange={field.onChange}
      style={{ flexDirection: "row", alignItems: "center", gap: 10, minHeight: 28 }}
      focusStyle={{ borderWidth: 2, borderColor: theme().focusRing }}
      trackStyle={{ width: 36, height: 20, padding: 2, borderRadius: 10, flexShrink: 0, backgroundColor: field.checked ? theme().controlOnBackground : theme().controlOffBackground }}
      thumbStyle={{ width: 16, height: 16, borderRadius: 8, backgroundColor: theme().controlThumb, transform: [{ translateX: field.checked ? 16 : 0 }] }}
    >{field.children}</Switch>;
  }

  function choiceButton(label: string, accessibilityLabel: string, selected: boolean, onPress: () => void) {
    return (
      <Button
        accessibilityLabel={accessibilityLabel}
        selected={selected}
        style={{ minHeight: 28, paddingHorizontal: 8, borderWidth: 1, borderColor: theme().controlBorder, borderRadius: 4 }}
        focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
        selectedStyle={{ backgroundColor: theme().selectionBackground, borderColor: theme().selectionBackground }}
        onPress={onPress}
      >
        <Text style={{ fontSize: 13, color: selected ? theme().selectionText : theme().settingsText }}>{label}</Text>
      </Button>
    );
  }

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

  // A returned host state change expires the intent, even without navigation.
  effect(() => { maintenanceStateKey(); invalidateConfirmations(); });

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
            <SettingsSwitch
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
            >
              <Text style={textStyle()}>{item().label}</Text>
            </SettingsSwitch>
          )}
        </Each>
      </View>
    );
  }

  function GeneralNumberChoice(field: {
    label: string;
    testID: string;
    value: number;
    values: readonly number[];
    unit: "个" | "次";
    onPick: (value: number) => void;
  }): JSX.Element {
    return (
      <View style={{ flexDirection: "row", alignItems: "center", flexWrap: "wrap", gap: 12 }}>
        <Text style={{ ...textStyle(), minWidth: 116 }}>{field.label}</Text>
        <Select
          testID={field.testID}
          accessibilityLabel={`${field.label}：${field.value} ${field.unit}`}
          value={String(field.value)}
          items={field.values.map((value) => ({ value: String(value), title: `${value} ${field.unit}` }))}
          onChange={({ value }) => {
            const next = field.values.find((choice) => String(choice) === value);
            if (next !== undefined && next !== field.value) field.onPick(next);
          }}
          popupStyle={{ padding: 4, backgroundColor: theme().settingsBackground, borderWidth: 1,
            borderColor: theme().controlBorder, borderRadius: 6 }}
          itemClass="group focus:bg-blue-100 dark:focus:bg-blue-950"
          itemStyle={{ minHeight: 28, paddingHorizontal: 8, borderRadius: 4 }}
          renderItem={(item) => (
            <View style={{ flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 4 }}>
              <Text style={textStyle()}>{item.title}</Text>
              <Text class="opacity-0 group-selected:opacity-100" style={{ ...textStyle(), color: theme().focusRing }}>✓</Text>
            </View>
          )}
          trigger={
            <View style={{ width: 94, minHeight: 30, flexDirection: "row", alignItems: "center", justifyContent: "space-between",
              paddingHorizontal: 10, borderRadius: 5, borderWidth: 1, borderColor: theme().controlBorder }}
              focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
              <Text style={textStyle()}>{field.value} {field.unit}</Text>
              <Text style={secondaryStyle()}>▾</Text>
            </View>
          }
        />
      </View>
    );
  }

  function generalPage() {
    const groupHeading = () => ({ ...textStyle(), fontSize: 14, fontWeight: "bold" as const });
    return (
      <View style={{ gap: 20 }}>
        <View style={{ gap: 10 }}>
          <Text style={groupHeading()}>候选</Text>
          <GeneralNumberChoice label="每页候选数" testID="settings-page-size" value={props.settings.pageSize} values={[5, 6, 7, 8]} unit="个"
            onPick={(pageSize) => applySettings({ ...props.settings, pageSize })} />
        </View>
        <View style={{ gap: 10, paddingTop: 16, borderTopWidth: 1, borderTopColor: theme().divider }}>
          <Text style={groupHeading()}>学习</Text>
          <SettingsSwitch checked={props.settings.learningPaused} accessibilityLabel="暂停学习"
            onChange={(event) => applySettings({ ...props.settings, learningPaused: event.checked })}>
            <Text style={textStyle()}>暂停学习</Text>
          </SettingsSwitch>
          <GeneralNumberChoice label="主动选词调频次数" testID="settings-selection-threshold" value={props.settings.selectionThreshold} values={[1, 2, 3, 4]} unit="次"
            onPick={(selectionThreshold) => applySettings({ ...props.settings, selectionThreshold })} />
          <Text style={secondaryStyle()}>修改后从下一次组合开始生效</Text>
        </View>
      </View>
    );
  }

  function statisticsPage() {
    return <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>学习维护</Text>
        <Text style={secondaryStyle()}>学习状态：{props.learning.learningEnabled ? "已启用" : "已停用"}</Text>
        <Text style={secondaryStyle()}>用户词：{props.learning.userWords} · 计数：{props.learning.counts} · n-gram：{props.learning.ngrams} · tick：{props.learning.tick}</Text>
        <Text style={secondaryStyle()}>丢弃：{props.learning.droppedEntries} · 跳过：{props.learning.skippedLines} · 阻止文件：{props.learning.blockedFiles} · 损坏文件：{props.learning.corruptFiles}</Text>
        <If when={props.learning.statisticsClearPending}>
          <Text style={secondaryStyle()}>统计清理：等待学习器确认</Text>
        </If>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button accessibilityLabel="清除学习统计" onPress={() => { invalidateConfirmations(); requestConfirmation("statistics"); }}><Text style={textStyle()}>清除学习统计</Text></Button>
          <Button accessibilityLabel="清除个人表达" onPress={() => { invalidateConfirmations(); requestConfirmation("expressions"); }}><Text style={textStyle()}>清除个人表达</Text></Button>
        </View>
        <If when={confirmStatistics() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
            <Text style={secondaryStyle()}>确认清除学习统计？用户词内容保留，计数、n-gram 与表达统计会清除。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button accessibilityLabel="确认清除学习统计" onPress={() => {
                const request = confirmStatistics();
                if (!isCurrentConfirmation(request, "statistics")) { confirmStatistics.set(null); return; }
                confirmStatistics.set(null);
                invalidateConfirmations();
                props.onClearStatistics();
              }}><Text style={textStyle()}>确认清除统计</Text></Button>
              <Button accessibilityLabel="取消清除学习统计" onPress={() => confirmStatistics.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={confirmExpressions() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
            <Text style={secondaryStyle()}>确认清除个人表达？表达词条与读音会删除，用户词与其他统计保留。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button accessibilityLabel="确认清除个人表达" onPress={() => {
                const request = confirmExpressions();
                if (!isCurrentConfirmation(request, "expressions")) { confirmExpressions.set(null); return; }
                confirmExpressions.set(null);
                invalidateConfirmations();
                props.onClearPersonalExpressions();
              }}><Text style={textStyle()}>确认清除个人表达</Text></Button>
              <Button accessibilityLabel="取消清除个人表达" onPress={() => confirmExpressions.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={props.learningOperation !== null}>
          <Text style={secondaryStyle()}>{learningOperationText()}</Text>
        </If>
        <If when={props.maintenanceError.length > 0}>
          <Text style={secondaryStyle()}>{props.maintenanceError}</Text>
        </If>
    </View>;
  }

  function voicePage() {
    return <View style={{ flexDirection: "column", gap: 8 }}>
      <Text style={textStyle()}>识别语言：{props.voice.language}</Text>
      <Text style={secondaryStyle()}>{props.voice.availability}</Text>
      <Text style={textStyle()}>录音状态：{voiceStatus(props.voice)}</Text>
      <If when={props.voice.error.length > 0}><Text style={{ color: theme().errorText }}>{props.voice.error}</Text></If>
      <Text style={secondaryStyle()}>语音输入仅在输入预览中启动、结束和确认插入。</Text>
    </View>;
  }

  function candidateWindowPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>候选窗口</Text>
        <Text style={secondaryStyle()}>候选方向：{props.settings.candidateOrientation}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {choiceButton("横排 · horizontal", "横排 · horizontal", props.settings.candidateOrientation === "horizontal", () => applySettings({ ...props.settings, candidateOrientation: "horizontal" }))}
          {choiceButton("竖排 · vertical", "竖排 · vertical", props.settings.candidateOrientation === "vertical", () => applySettings({ ...props.settings, candidateOrientation: "vertical" }))}
        </View>
        <Text style={secondaryStyle()}>横向宽度：{props.settings.candidateHorizontalWidth}</Text>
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
            indicatorStyle={{ height: 4, backgroundColor: theme().divider }}
            rangeStyle={{ backgroundColor: theme().selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme().selectionBackground }}
          />
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <SettingsSwitch
            checked={props.settings.showPinyinInCandidates}
            accessibilityLabel="候选中显示拼音"
            onChange={(event) => applySettings({ ...props.settings, showPinyinInCandidates: event.checked })}
          >
            <Text style={textStyle()}>候选中显示拼音</Text>
          </SettingsSwitch>
          <Text style={secondaryStyle()}>拼音辅助行：{props.settings.showPinyinInCandidates ? "显示" : "隐藏"}</Text>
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
        <SettingsSwitch
          checked={source.enabled}
          accessibilityLabel={label}
          onChange={(event) => onChange(event.checked)}
        >
          <Text style={textStyle()}>{label}</Text>
        </SettingsSwitch>
        <Text style={secondaryStyle()}>
          {label}：{source.available ? "可用" : "不可用"} · {source.enabled ? "已启用" : "已停用"}
        </Text>
        <If when={source.error.length > 0}>
          <Text style={secondaryStyle()}>{source.error}</Text>
        </If>
        <If when={props.supplementalSources.pending && props.supplementalSources.pendingMessage.length > 0}>
          <Text style={secondaryStyle()}>{props.supplementalSources.pendingMessage}</Text>
        </If>
      </View>
    );
  }
  function AiInputRow(field: { label: string; value: string; onChange: (value: string) => void; masked?: boolean; placeholder?: string }) {
    const compact = compactLayout;
    return (
        <View style={{ flexDirection: compact() ? "column" : "row", alignItems: compact() ? "stretch" : "center", gap: 8 }}>
          <Text style={{ width: compact() ? undefined : 110, fontSize: 13, color: theme().settingsSecondaryText }}>{field.label}</Text>
          <View style={{ flex: 1, minWidth: 0, minHeight: 24, justifyContent: "center", borderWidth: 1, borderColor: theme().controlBorder, paddingHorizontal: 8, paddingVertical: 4 }}>
          <Input
            accessibilityLabel={field.label}
            value={field.value}
            placeholder={field.placeholder ?? ""}
            masked={field.masked ?? false}
            autoCapitalize="none"
            autoCorrect={false}
            style={{ fontSize: 14, color: theme().settingsText, placeholderColor: theme().settingsSecondaryText }}
            focusStyle={{ borderWidth: 2, borderColor: theme().focusRing }}
            onChange={(event) => field.onChange(event.value)}
          />
        </View>
      </View>
    );
  }

  function aiToggle(label: string, checked: boolean, onChange: (checked: boolean) => void) {
    return (
      <SettingsSwitch
        checked={checked}
        accessibilityLabel={label}
        onChange={(event) => onChange(event.checked)}
      ><Text style={textStyle()}>{label}</Text></SettingsSwitch>
    );
  }

  function AiSettingsSection() {
    const draft = () => props.aiDraft;
    const cloudConsent = () => props.aiPreferences.cloudConsent;
    return (
      <View style={{ flexDirection: "column", gap: 10, paddingBottom: 12, borderBottomWidth: 1, borderColor: theme().divider }}>
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>AI 与云服务</Text>
        {aiToggle("启用 AI", draft().masterEnabled, (masterEnabled) => props.onAiDraftChange({ masterEnabled }))}
        <View style={{ flexDirection: "column", gap: 8, paddingLeft: 12 }}>
          <Text style={{ color: theme().settingsText }}>候选增强（L2）</Text>
          {aiToggle("启用 AI 候选增强", draft().l2Enabled, (l2Enabled) => props.onAiDraftChange({ l2Enabled }))}
          <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 6 }}>
            <Text style={secondaryStyle()}>替换槽位</Text>
            {([1, 2] as const).map((slots) => choiceButton(String(slots), `AI 替换槽位 ${slots}`, draft().replacementSlots === slots, () => props.onAiDraftChange({ replacementSlots: slots })))}
          </View>
        </View>
        <View style={{ flexDirection: "column", gap: 8, paddingLeft: 12 }}>
          <Text style={{ color: theme().settingsText }}>AI 模式</Text>
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            {choiceButton("本地（不上云）", "AI 模式：本地", draft().provider === "local", () => props.onAiDraftChange({ provider: "local" }))}
            {choiceButton("云端 API", "AI 模式：云端", draft().provider === "cloud", () => props.onAiDraftChange({ provider: "cloud" }))}
          </View>
          <If when={draft().provider === "local"}>
            <AiInputRow label="本地 Endpoint" value={draft().localEndpoint} onChange={localEndpoint => props.onAiDraftChange({ localEndpoint })} />
            <AiInputRow label="本地 Model" value={draft().localModel} onChange={localModel => props.onAiDraftChange({ localModel })} />
          </If>
          <If when={draft().provider === "cloud"}>
            <AiInputRow label="Cloud Endpoint" value={draft().cloudEndpoint} onChange={cloudEndpoint => props.onAiDraftChange({ cloudEndpoint })} />
            <Text style={secondaryStyle()}>支持 HTTPS Base URL（例如 https://api.example.com/v1）或完整的 Chat Completions 地址。</Text>
            <AiInputRow label="Cloud Model" value={draft().cloudModel} onChange={cloudModel => props.onAiDraftChange({ cloudModel })} />
            <AiInputRow label="API key" value={draft().cloudKey} onChange={cloudKey => props.onAiDraftChange({ cloudKey, cloudKeyAction: cloudKey ? "replace" : "keep" })}
              masked placeholder={draft().hasCloudKey ? "已配置 · 留空保持不变" : "未配置"} />
            <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
              <Button disabled={!draft().hasCloudKey} accessibilityLabel="清除已保存的 API key" onPress={() => props.onAiDraftChange({ cloudKey: "", cloudKeyAction: "clear" })}><Text style={textStyle()}>清除 API key</Text></Button>
              <Text style={secondaryStyle()}>{draft().cloudKeyAction === "clear" ? "保存后清除密钥" : `密钥：${draft().hasCloudKey ? "已配置（不回显）" : "未配置"}`}</Text>
            </View>
            <Text style={secondaryStyle()}>
              {cloudConsent()?.granted
                ? `当前授权：${cloudConsent()?.origin} · ${cloudConsent()?.fieldScope}`
                : "当前没有云端授权记录。保存配置不会自动授权。"}
            </Text>
            <Text style={secondaryStyle()}>目的主机（原生规范化）：{props.aiState.cloudOrigin || "请先保存有效端点"}</Text>
            <Text style={secondaryStyle()}>授权只针对已保存的主机和一种精确用途；切换用途会撤销原用途，不会合并权限。保存配置或 key 不等于授权。</Text>
            {([
              ["授权云端候选增强", cloudScopes.l2], ["授权云端自动纠错", cloudScopes.l3],
              ["授权云端显式改写", cloudScopes.rewrite],
            ] as const).map(([label, scope]) => (
              <View style={{ gap: 4 }}>
                <Text style={secondaryStyle()}>{scope}</Text>
                <Button accessibilityLabel={label} onPress={() => pendingConsent.set({ scope, endpoint: props.aiPreferences.cloudEndpoint })}><Text style={textStyle()}>{label}</Text></Button>
              </View>
            ))}
            <If when={pendingConsent()}>
              <Text style={secondaryStyle()}>确认授权：{props.aiState.cloudOrigin} · {pendingConsent()?.scope}。数据将发送到配置的第三方服务，按该服务政策处理。</Text>
              <Button accessibilityLabel="确认授权当前主机和字段范围" onPress={() => {
                const pending = pendingConsent(); pendingConsent.set(null);
                if (pending?.endpoint === props.aiPreferences.cloudEndpoint) props.onCloudConsent(pending.scope, true);
              }}><Text style={textStyle()}>确认授权当前主机和字段范围</Text></Button>
              <Button accessibilityLabel="取消云端授权确认" onPress={() => pendingConsent.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </If>
            <Button accessibilityLabel="撤销云端授权" onPress={() => {
              pendingConsent.set(null); props.onCloudConsent(cloudConsent()?.fieldScope ?? cloudScopes.l2, false);
            }}><Text style={textStyle()}>撤销云端授权</Text></Button>
          </If>
        </View>
        <View style={{ flexDirection: "column", gap: 6, paddingLeft: 12 }}>
          <Text style={{ color: theme().settingsText }}>自动句界纠错（L3）</Text>
          {aiToggle("启用自动句界纠错", draft().l3AutoConsent, (l3AutoConsent) => props.onAiDraftChange({ l3AutoConsent }))}
          <Text style={secondaryStyle()}>此开关保存单独的自动纠错许可；原生证明与云端授权不满足时不会执行。</Text>
        </View>
      </View>
    );
  }

  function AiSaveFooter() {
    return (
      <View style={{ alignItems: "center", paddingHorizontal: compactLayout() ? 16 : 24, paddingVertical: 12,
        borderTopWidth: 1, borderTopColor: theme().divider }}>
        <View style={{ width: "100%", maxWidth: 640, gap: 8 }}>
          <If when={props.aiSaveStatus.message}>
            <Text style={{ color: props.aiSaveStatus.saved ? theme().settingsSecondaryText : theme().errorText }}>{props.aiSaveStatus.message}</Text>
          </If>
          <Button accessibilityLabel="保存 AI 设置" onPress={props.onSaveAi}
            style={{ alignSelf: "flex-start", minHeight: 40, paddingHorizontal: 16, borderRadius: 6, borderWidth: 2,
              borderColor: "transparent", backgroundColor: theme().selectionBackground, justifyContent: "center" }}
            focusStyle={{ borderColor: theme().selectionText }}>
            <Text style={{ fontSize: 14, fontWeight: "bold", color: theme().selectionText }}>保存 AI 设置</Text>
          </Button>
        </View>
      </View>
    );
  }

  function chineseInputPage() {
    return (
      <View style={{ flexDirection: "column", gap: 8 }}>

        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>输入方案</Text>
        <Text style={secondaryStyle()}>输入方案：{props.settings.inputScheme}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Each of={schemes} key={(scheme) => scheme.code}>
            {(scheme) => choiceButton(`${scheme().label} · ${scheme().code}`, `${scheme().label} · ${scheme().code}`, props.settings.inputScheme === scheme().code, () => applySettings({ ...props.settings, inputScheme: scheme().code }))}
          </Each>
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <SettingsSwitch
            checked={props.settings.jianpinEnabled}
            accessibilityLabel="启用简拼"
            onChange={(event) => applySettings({ ...props.settings, jianpinEnabled: event.checked })}
          >
            <Text style={textStyle()}>启用简拼</Text>
          </SettingsSwitch>
          <Text style={secondaryStyle()}>简拼：{props.settings.jianpinEnabled ? "已启用" : "已停用"}</Text>
        </View>
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>模式与标点</Text>
        <Text style={secondaryStyle()}>中英文切换键：{props.settings.inputModeSwitchKey === "shift" ? "Shift" : props.settings.inputModeSwitchKey === "control" ? "Control" : props.settings.inputModeSwitchKey === "capsLock" ? "Caps Lock" : "已禁用"}</Text>
        <Text style={secondaryStyle()}>Caps Lock 选择会同时切换中英文模式；Windows 仍负责 Caps Lock 的字母大小写。禁用后不响应修饰键切换。</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {([
            ["shift", "Shift"], ["control", "Control"], ["capsLock", "Caps Lock"], ["disabled", "已禁用"],
          ] as const).map(([value, label]) => choiceButton(label, `中英文切换键 ${label}`, props.settings.inputModeSwitchKey === value, () => applySettings({ ...props.settings, inputModeSwitchKey: value })))}
        </View>
        <Text style={secondaryStyle()}>中文标点：{props.settings.chinesePunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {choiceButton("全角", "中文标点全角", props.settings.chinesePunctuationMode === "fullwidth", () => applySettings({ ...props.settings, chinesePunctuationMode: "fullwidth" }))}
          {choiceButton("半角", "中文标点半角", props.settings.chinesePunctuationMode === "halfwidth", () => applySettings({ ...props.settings, chinesePunctuationMode: "halfwidth" }))}
        </View>
        <Text style={secondaryStyle()}>英文标点：{props.settings.englishPunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {choiceButton("全角", "英文标点全角", props.settings.englishPunctuationMode === "fullwidth", () => applySettings({ ...props.settings, englishPunctuationMode: "fullwidth" }))}
          {choiceButton("半角", "英文标点半角", props.settings.englishPunctuationMode === "halfwidth", () => applySettings({ ...props.settings, englishPunctuationMode: "halfwidth" }))}
        </View>
        <SettingsSwitch
          checked={props.settings.smartPunctuationEnabled}
          accessibilityLabel="启用智能标点"
          onChange={(event) => applySettings({ ...props.settings, smartPunctuationEnabled: event.checked })}
        ><Text style={textStyle()}>智能标点</Text></SettingsSwitch>
        <Text style={secondaryStyle()}>Caps Lock 大小写由 Windows 保持；中文模式使用输入法标点策略，英文模式保留英文大小写与直接文本。</Text>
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
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>声母模糊</Text>
        {fuzzySwitches(initialFuzzy)}
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>韵母模糊</Text>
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
        <View style={{ flexDirection: "column", gap: 3, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
          <Text style={textStyle()}>{entry.displayName} · {entry.role} · {entry.id}</Text>
          <Text style={secondaryStyle()}>路径：{entry.path}</Text>
          <Text style={secondaryStyle()}>大小：{entry.byteLength} bytes · SHA-256：{entry.sha256}</Text>
          <Text style={secondaryStyle()}>词条：{entry.entryCount} · 键数：{entry.keyCount} · {entry.bundled ? "bundled" : "private"} · {entry.available ? "可用" : "不可用"}</Text>
          <Text style={secondaryStyle()}>状态：{active ? "已生效" : "未启用"}{pending ? " · 待应用" : ""}</Text>
          <If when={Boolean(entry.error)}>
            <Text style={secondaryStyle()}>{entry.error ?? ""}</Text>
          </If>
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            <If when={entry.role === "base"}>
              <Button accessibilityLabel={`选择基础词库 ${entry.id}`} selected={entry.id === props.dictionaryLibrary.effectiveBaseId} onPress={() => selectBase(entry.id)}><Text style={textStyle()}>选择基础词库</Text></Button>
            </If>
            <If when={entry.role === "extension"}>
              <SettingsSwitch checked={activeExtensions.includes(entry.id)} accessibilityLabel={`启用扩展词库 ${entry.id}`} onChange={(event) => toggleExtension(entry.id, event.checked)}><Text style={textStyle()}>启用扩展</Text></SettingsSwitch>
            </If>
          <If when={active}>
            <Button accessibilityLabel={`导出词库 ${entry.id}`} onPress={() => exportDictionary(entry.id)}><Text style={textStyle()}>导出</Text></Button>
          </If>
          </View>
          <If when={props.pendingExport?.id === entry.id}>
            <View style={{ flexDirection: "column", gap: 4 }}>
              <Text style={secondaryStyle()}>目标已存在或需要覆盖确认：{props.pendingExport?.destination}</Text>
              <View style={{ flexDirection: "row", gap: 6 }}>
                <Button accessibilityLabel={`确认覆盖导出 ${entry.id}`} onPress={props.onConfirmExport}><Text style={textStyle()}>确认覆盖导出</Text></Button>
                <Button accessibilityLabel={`取消导出 ${entry.id}`} onPress={props.onCancelExport}><Text style={textStyle()}>取消导出</Text></Button>
              </View>
            </View>
          </If>
        </View>
      );
    }
    return (
      <View style={{ flexDirection: "column", gap: 6 }}>
        <DictionaryUpdatesView state={props.dictionaryUpdates ?? null} onCommand={props.onDictionaryCommand ?? (() => {})} />
        <Text style={{ fontSize: 13, fontWeight: "bold", color: theme().settingsText }}>词库与方案</Text>
        <If when={props.dictionary !== null}>
          <Text style={secondaryStyle()}>词库路径：{props.dictionary?.dictionaryPath ?? ""}</Text>
          <Text style={secondaryStyle()}>方案信息：{props.dictionary?.scheme ?? ""} ({props.dictionary?.schemeCode ?? 0})</Text>
          <Text style={secondaryStyle()}>词条：{props.dictionary?.entryCount ?? 0} · 键数：{props.dictionary?.keyCount ?? 0}</Text>
          <Text style={secondaryStyle()}>语言模型：{props.dictionary?.hasLanguageModel ? "有" : "无"} · 学习器：{props.dictionary?.hasLearner ? "有" : "无"}</Text>
        </If>

        <Text style={secondaryStyle()}>当前基础词库：{props.dictionaryLibrary.effectiveBaseId}</Text>
        <Text style={secondaryStyle()}>当前扩展词库：{activeExtensions.length ? activeExtensions.join("、") : "无"}</Text>

        <If when={(pendingBase !== null && pendingBase !== undefined) || pendingExtensions.length > 0 || Boolean(props.dictionaryLibrary.pendingMessage)}>
          <Text style={secondaryStyle()}>待应用：基础 {pendingBase ?? "—"} · 扩展 {pendingExtensions.join("、") || "无"} · {props.dictionaryLibrary.pendingMessage ?? "等待空闲应用"}</Text>
        </If>
        <If when={props.dictionaryOperation !== null}>
          <Text style={secondaryStyle()}>{dictionaryOperationText()}</Text>
        </If>
        <If when={Boolean(props.dictionaryLibrary.libraryError)}>
          <Text style={secondaryStyle()}>{props.dictionaryLibrary.libraryError ?? ""}</Text>
        </If>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button accessibilityLabel="导入基础词库" onPress={() => importDictionary("base")}><Text style={textStyle()}>导入基础词库</Text></Button>
          <Button accessibilityLabel="导入扩展词库" onPress={() => importDictionary("extension")}><Text style={textStyle()}>导入扩展词库</Text></Button>
        </View>
        <Each of={props.dictionaryLibrary.entries} key={(entry) => entry.id}>
          {(entry) => entryLine(entry())}
        </Each>
        <If when={props.dictionary === null}>
          <Text style={secondaryStyle()}>词库信息不可用</Text>
        </If>
      </View>
    );
  }

  function activePage() {
    switch (category()) {
      case "candidateWindow": return candidateWindowPage();
      case "chineseInput": return chineseInputPage();
      case "fuzzy": return fuzzyPage();
      case "cloud": return <AiSettingsSection />;
      case "voice": return voicePage();
      case "statistics": return statisticsPage();
      case "dictionary": return dictionaryPage();
      case "general": return generalPage();
    }
  }

  return (
    <View testID="preferences-surface" style={{ flex: 1, flexDirection: compactLayout() ? "column" : "row", backgroundColor: theme().settingsBackground }}>
        <View
          style={compactLayout()
            ? { flexDirection: "row", flexWrap: "wrap", gap: 4, padding: 12, backgroundColor: theme().navigationBackground, borderBottomWidth: 1, borderBottomColor: theme().divider }
            : { flexDirection: "column", gap: 4, width: 192, flexShrink: 0, padding: 12, backgroundColor: theme().navigationBackground, borderRightWidth: 1, borderRightColor: theme().divider }}
          accessibilityLabel={compactLayout() ? "设置导航布局：顶部导航" : "设置导航布局：左侧栏"}
        >
          <Each of={categories} key={(item) => item.id}>
            {(item) => (
              <Button
                testID={`settings-category-${item().label}`}
                accessibilityLabel={`设置分类：${item().label}`}
                selected={category() === item().id}
                selectedStyle={{ backgroundColor: theme().navigationSelectedBackground, borderLeftColor: theme().navigationIndicator }}
                focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
                style={{
                  width: compactLayout() ? undefined : "100%", minHeight: 36, paddingHorizontal: 10,
                  borderRadius: 4, borderLeftWidth: 3, borderLeftColor: "transparent", justifyContent: "flex-start",
                  backgroundColor: category() === item().id ? theme().navigationSelectedBackground : "transparent",
                }}
                onPress={() => { invalidateConfirmations(); category.set(item().id); }}
              >
                <Text style={{ fontSize: 14, color: category() === item().id ? theme().navigationSelectedText : theme().settingsText }}>{item().label}</Text>
              </Button>
            )}
          </Each>
        </View>
        <View style={{ flex: 1, minWidth: 0, minHeight: 0 }}>
          <Scroll
            style={{ flex: 1, minWidth: 0, minHeight: 0 }}
            contentStyle={{ alignItems: "center", padding: compactLayout() ? 16 : 24 }}
          >
            <View style={{ width: "100%", maxWidth: 640, flexDirection: "column", gap: 24 }}>
              <Text style={{ fontSize: 22, fontWeight: "bold", color: theme().settingsText }}>
                {categories.find((item) => item.id === category())?.label ?? "通用"}
              </Text>
              <If when={category() !== "cloud" && props.aiSaveStatus.message}>
                <Text style={{ color: props.aiSaveStatus.saved ? theme().settingsSecondaryText : theme().errorText }}>{props.aiSaveStatus.message}</Text>
              </If>
              <Text style={secondaryStyle()}>{props.aiState.availability}</Text>
              {activePage()}
            </View>
          </Scroll>
          <If when={category() === "cloud"}><AiSaveFooter /></If>
        </View>
    </View>
  );
}
