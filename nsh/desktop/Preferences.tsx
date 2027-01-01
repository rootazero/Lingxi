import { appInfo, computed, linkedSignal, Scroll, signal, Text, View } from "nsh";
import type { JSX } from "nsh";
import { Button, Input, Select, Slider } from "nsh/base";
import { preferenceButtonStyle, SettingsSwitch, PreferenceFormRow, PreferenceSection, preferenceLayout } from "./PreferenceLayout";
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
  CloudCheckResult,
  DictionaryEntry,
  AuxiliarySettings,
  AuxiliaryImportOptions,
  DictionaryLibrarySnapshot,
  DictionaryOperationStatus,
  DictionaryRole,
  LearningOperationStatus,
  LearningStatistics,
  WorkbenchHistorySettings,
  WorkbenchHistoryResult,
  WorkbenchStatistics,
  SupplementalSources,
  PreferencesInfo,
  PreferencesLocation,
  PreferencesLocationResult,
  SettingsResult,
  OfflinePublicationStatus,
} from "./native";
import { DictionaryUpdatesView } from "./DictionaryUpdatesView";
import { AuxiliaryDictionariesView, OptionalExtensionsView, StrokeDownloadPrompt } from "./OptionalDictionariesView";
import type { DictionaryResourceAction, DictionaryUpdateAction, DictionaryUpdateState } from "./dictionaryUpdates";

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

export type PreferenceCategory = "general" | "candidateWindow" | "chineseInput" | "fuzzy" | "cloud" | "voice" | "dictionary" | "statistics" | "advanced" | "about";

type ConfirmationKind = "statistics" | "expressions" | "history";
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
  { id: "advanced", label: "高级" },
  { id: "about", label: "关于" },
];

export function Preferences(props: {
  settings: DesktopSettings;
  voice: VoiceState;
  lookupStatus: string;
  onRetryVoiceShortcut: () => void;
  onLeavePage: () => void;
  onOpenMicrophoneSettings?: () => { opened: boolean; error: string };
  aiPreferences: AiPreferences;
  aiState: AiState;
  aiDraft: AiSettingsDraft;
  checkTarget: (models: boolean) => string;
  checkResult: CloudCheckResult;
  checking: boolean;
  onCheckCloud: (models: boolean) => void;
  aiSaveStatus: { saved: boolean; message: string; scope?: "master" | "l2" | "l3" | "all" };
  dictionary: DesktopInfo | null;
  supplementalSources: SupplementalSources;
  dictionaryLibrary: DictionaryLibrarySnapshot;
  learning: LearningStatistics;
  dictionaryOperation: DictionaryOperationStatus | null;
  learningOperation: LearningOperationStatus | null;
  history?: WorkbenchHistoryResult | null;
  statistics?: WorkbenchStatistics | null;
  onRefreshStatistics?: () => void;
  onRefreshHistory?: () => void;
  onClearHistory?: () => void;
  maintenanceError: string;
  pendingExport: { token: number; id: string; destination: string } | null;
  onImport: (role: DictionaryRole) => void;
  onSelectBase: (id: string) => void;
  onImportAuxiliary?: (options: AuxiliaryImportOptions) => void;
  onSelectAuxiliary?: (id: string) => void;
  onRemoveAuxiliary?: (id: string) => void;
  onToggleExtension: (id: string, enabled: boolean) => void;
  onExport: (id: string) => void;
  onConfirmExport: () => void;
  onCancelExport: () => void;
  onClearStatistics: () => void;
  onClearPersonalExpressions: () => void;
  dictionaryUpdates?: DictionaryUpdateState | null;
  onDictionaryCommand?: (action: DictionaryUpdateAction, checks?: boolean, install?: boolean) => void;
  onDictionaryInstall?: (confirmedDropped: string[]) => void;
  onDictionaryResource?: (action: DictionaryResourceAction, id: string) => void;
  onDictionaryLicense?: (id: string) => string;
  onApply: (settings: DesktopSettings) => SettingsResult;
  offlinePublication?: OfflinePublicationStatus;
  onRetryOfflinePublication?: () => void;
  onOpenLocation?: (target: PreferencesLocation) => PreferencesLocationResult | undefined;
  onCandidateSlotsChange(slots: number): void;
  slotStatus: { message: string; retry: boolean };
  onAiDraftChange: (patch: Partial<AiSettingsDraft>) => void;
  onSaveAi: (scope: "l2" | "all") => void;
  onCloudConsent: (scope: string, granted: boolean, target: string) => void;
}) {
  const theme = computed(activeTheme);
  const showDictionaryDiagnostics = signal(false);
  const category = signal<PreferenceCategory>("general");
  const pendingConsent = signal<{ scope: string; endpoint: string } | null>(null);
  const confirmationEpoch = signal(0);
  const inputDraft = signal<Partial<Pick<DesktopSettings, "inputScheme" | "jianpinEnabled">>>({});
  const retryPageSize = signal(false);
  const inputApplyStatus = signal("");
  const locationStatus = signal("");
  const build = appInfo();
  const about: PreferencesInfo = {
    version: `${build.version}（构建 ${build.build}）`,
    license: "灵犀：MIT。第三方词库各自适用其许可。CEFR-J 词表版本 1.5，Octanove 词表版本 1.0。",
    updateStatus: "当前版本不提供自动更新通道。",
  };
  const confirmStatistics = linkedSignal<ConfirmationRequest | null>(() => { maintenanceStateKey(); return null; });
  const confirmExpressions = linkedSignal<ConfirmationRequest | null>(() => { maintenanceStateKey(); return null; });
  const confirmHistory = linkedSignal<ConfirmationRequest | null>(() => { maintenanceStateKey(); return null; });
  const textStyle = () => ({ fontSize: 13, color: theme().settingsText });
  const secondaryStyle = () => ({ fontSize: 13, color: theme().settingsSecondaryText });

  function choiceButton(label: string, accessibilityLabel: string, selected: boolean, onPress: () => void) {
    return (
      <Button
        accessibilityLabel={accessibilityLabel}
        selected={selected}
        style={preferenceButtonStyle()}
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
      history: props.history,
      maintenanceError: props.maintenanceError,
    });
  }

  function invalidateConfirmations() {
    confirmationEpoch.update((epoch) => epoch + 1);
    confirmStatistics.set(null);
    confirmExpressions.set(null);
    confirmHistory.set(null);
  }


  function requestConfirmation(kind: ConfirmationKind) {
    const request = { kind, category: category(), epoch: confirmationEpoch(), stateKey: maintenanceStateKey() };
    if (kind === "statistics") confirmStatistics.set(request);
    else if (kind === "expressions") confirmExpressions.set(request);
    else confirmHistory.set(request);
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
    return providedApply(next);
  }

  function editInputDraft(patch: Partial<Pick<DesktopSettings, "inputScheme" | "jianpinEnabled">>) {
    inputDraft.set({ ...inputDraft(), ...patch });
    inputApplyStatus.set("");
  }

  function applyInputDraft() {
    const result = applySettings({ ...props.settings, ...inputDraft() });
    inputApplyStatus.set(result.persistenceError || "输入设置已应用并保存。");
    if (!result.persistenceError) inputDraft.set({});
  }

  function openLocation(target: PreferencesLocation) {
    const result = props.onOpenLocation?.(target);
    if (!result) { locationStatus.set(""); return; }
    locationStatus.set(result.opened
      ? target === "file" ? "已在资源管理器中定位配置文件。" : "已打开数据目录。"
      : `无法打开位置：${result.error}`);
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

  function compactTrigger(title: string) {
    return (
      <View style={{ width: 94, minHeight: 30, flexDirection: "row", alignItems: "center", justifyContent: "space-between",
        paddingHorizontal: 10, borderRadius: 5, borderWidth: 1, borderColor: theme().controlBorder }}
        focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
        <Text style={textStyle()}>{title}</Text>
        <Text style={secondaryStyle()}>▾</Text>
      </View>
    );
  }

  function GeneralNumberChoice(field: {
    label: string;
    testID: string;
    value: number;
    values: readonly number[];
    unit: "个" | "次" | "天" | "条" | "MiB" | "秒";
    /** Title shown for 0 instead of `0 <unit>`, e.g. "关闭". */
    zeroTitle?: string;
    onPick: (value: number) => void;
  }): JSX.Element {
    const title = (value: number) => (value === 0 && field.zeroTitle !== undefined ? field.zeroTitle : `${value} ${field.unit}`);
    return (
      <PreferenceFormRow label={field.label}>
        <Select
          testID={field.testID}
          accessibilityLabel={`${field.label}：${title(field.value)}`}
          value={String(field.value)}
          items={field.values.map((value) => ({ value: String(value), title: title(value) }))}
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
          trigger={compactTrigger(title(field.value))}
        />
      </PreferenceFormRow>
    );
  }

  const pagingChoices = [
    { value: "both", title: "- / = 和 [ / ]" },
    { value: "minusEquals", title: "- / =" },
    { value: "brackets", title: "[ / ]" },
    { value: "arrowsOnly", title: "仅方向键和 Page Up / Down" },
  ] as const;

  function generalPage() {
    const historySettings = (): WorkbenchHistorySettings => props.settings.workbenchHistory ?? {
      enabled: false, ttlDays: 30, maxRecords: 1000, maxMib: 10,
    };
    function applyHistory(patch: Partial<WorkbenchHistorySettings>) {
      applySettings({ ...props.settings, workbenchHistory: { ...historySettings(), ...patch } });
    }
    return (
      <>
        <PreferenceSection title="候选">
          <PreferenceFormRow label="翻页键">
            <Select testID="settings-paging-keys" accessibilityLabel="翻页键"
              items={[...pagingChoices]} value={props.settings.pagingKeys ?? "both"}
              onChange={({ value }) => {
                const choice = pagingChoices.find((item) => item.value === value);
                if (choice) applySettings({ ...props.settings, pagingKeys: choice.value });
              }}
              trigger={
                <View style={{ minHeight: 24, flexDirection: "row", alignItems: "center", gap: 8,
                  paddingHorizontal: 10, borderRadius: 5, borderWidth: 1, borderColor: theme().controlBorder }}
                  focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
                  <Text style={textStyle()}>{pagingChoices.find((item) => item.value === (props.settings.pagingKeys ?? "both"))?.title}</Text>
                  <Text style={secondaryStyle()}>▾</Text>
                </View>
              } />
          </PreferenceFormRow>
        </PreferenceSection>
        <PreferenceSection title="隐私与按应用控制">
          <PreferenceFormRow label=""><Text style={secondaryStyle()}>以下设置只适用于灵犀输入预览。Windows 系统输入法不使用 AI、不学习、不记录历史。</Text></PreferenceFormRow>
          <PreferenceFormRow label=""><SettingsSwitch checked={props.settings.privacyMode === true} accessibilityLabel="隐私模式"
            onChange={({ checked }) => applySettings({ ...props.settings, privacyMode: checked })}>
            <Text style={textStyle()}>隐私模式</Text>
          </SettingsSwitch></PreferenceFormRow>
          <PreferenceFormRow label=""><SettingsSwitch checked={props.settings.learningPaused} accessibilityLabel="暂停学习"
            onChange={(event) => applySettings({ ...props.settings, learningPaused: event.checked })}>
            <Text style={textStyle()}>暂停学习</Text>
          </SettingsSwitch></PreferenceFormRow>
          <GeneralNumberChoice label="主动选词调频次数" testID="settings-selection-threshold" value={props.settings.selectionThreshold} values={[0, 1, 2, 3, 4]} unit="次" zeroTitle="关闭"
            onPick={(selectionThreshold) => applySettings({ ...props.settings, selectionThreshold })} />
          <PreferenceFormRow label=""><Text style={secondaryStyle()}>修改后从下一次组合开始生效</Text></PreferenceFormRow>
          <PreferenceFormRow label="灵犀输入预览">
            <View style={{ gap: 8 }}>
              {([
                { key: "workbenchDisableAi", label: "禁用 AI" },
                { key: "workbenchDisableLearning", label: "禁用学习" },
                { key: "workbenchDisableHistory", label: "禁用输入历史" },
              ] as const).map(({ key, label }) => (
                <SettingsSwitch checked={props.settings[key] === true} accessibilityLabel={label}
                  onChange={({ checked }) => applySettings({ ...props.settings, [key]: checked })}>
                  <Text style={textStyle()}>{label}</Text>
                </SettingsSwitch>
              ))}
            </View>
          </PreferenceFormRow>
        </PreferenceSection>
        <PreferenceSection title="历史记录">
          <PreferenceFormRow label=""><SettingsSwitch checked={historySettings().enabled} accessibilityLabel="记录输入历史"
            onChange={({ checked }) => applyHistory({ enabled: checked })}>
            <Text style={textStyle()}>记录输入历史</Text>
          </SettingsSwitch></PreferenceFormRow>
          <PreferenceFormRow label=""><Text style={secondaryStyle()}>只记录开启后在灵犀输入预览中接受的原始候选。记录仅保存在本机，不发送给 AI。</Text></PreferenceFormRow>
          <If when={historySettings().enabled && props.settings.privacyMode === true}>
            <PreferenceFormRow label=""><Text style={secondaryStyle()}>隐私模式开启，已停止记录。</Text></PreferenceFormRow>
          </If>
          <GeneralNumberChoice label="保留期限" testID="settings-history-days" value={historySettings().ttlDays}
            values={[7, 14, 30, 60, 90]} unit="天" onPick={(ttlDays) => applyHistory({ ttlDays })} />
          <GeneralNumberChoice label="条数上限" testID="settings-history-records" value={historySettings().maxRecords}
            values={[100, 500, 1000, 2000, 5000]} unit="条" onPick={(maxRecords) => applyHistory({ maxRecords })} />
          <GeneralNumberChoice label="容量上限" testID="settings-history-mib" value={historySettings().maxMib}
            values={[1, 5, 10, 25, 50]} unit="MiB" onPick={(maxMib) => applyHistory({ maxMib })} />
          <Text style={secondaryStyle()}>
            {props.history ? (props.history.error || `${props.history.recordCount} 条 · ${props.history.byteCount} 字节`) : "尚未读取本机历史"}
          </Text>
          <View style={{ flexDirection: "row", gap: 8 }}>
            <Button style={preferenceButtonStyle()} onPress={() => props.onRefreshHistory?.()}><Text style={textStyle()}>刷新历史计数</Text></Button>
            <Button style={preferenceButtonStyle()} onPress={() => requestConfirmation("history")}><Text style={textStyle()}>清空输入历史</Text></Button>
          </View>
          <If when={confirmHistory() !== null}>
            <Text style={secondaryStyle()}>此操作不可撤销，不会删除个人表达或使用统计。</Text>
            <View style={{ flexDirection: "row", gap: 8 }}>
              <Button style={preferenceButtonStyle()} onPress={() => {
                const confirmed = isCurrentConfirmation(confirmHistory(), "history");
                confirmHistory.set(null);
                if (confirmed) props.onClearHistory?.();
              }}><Text style={textStyle()}>确认清空输入历史</Text></Button>
              <Button style={preferenceButtonStyle()} onPress={() => confirmHistory.set(null)}><Text style={textStyle()}>取消清空输入历史</Text></Button>
            </View>
          </If>
        </PreferenceSection>
        {learningMaintenance()}
      </>
    );
  }

  function statisticsPage() {
    const stats = props.statistics;
    const count = (value: number | null | undefined) => value == null ? "不可用" : value.toLocaleString("zh-CN");
    const row = (label: string, values: readonly string[], heading = false) => (
      <View style={{ flexDirection: "row", alignItems: "center", gap: 8, minHeight: 24 }}>
        <Text style={{ ...textStyle(), width: 86, fontWeight: "bold" }}>{label}</Text>
        {values.map((value) => <Text style={{ ...textStyle(), flex: 1, fontWeight: heading ? "bold" : "normal" }}>{value}</Text>)}
      </View>
    );
    const usageRows = [["今天", stats?.today], ["最近7天", stats?.recent7Days], ["累计", stats?.total]] as const;
    const date = stats?.firstDay ? String(stats.firstDay) : null;
    return <>
      <PreferenceSection title="使用统计">
        {row("", ["汉字", "中文词", "英文词", "上屏次数"], true)}
        {usageRows.map(([label, usage]) => row(label, [count(usage?.hanzi), count(usage?.chineseWords), count(usage?.englishWords), count(usage?.commits)]))}
      </PreferenceSection>
      <PreferenceSection title="累计概览">
        {stats ? <>
          <Text style={secondaryStyle()}>累计约等于 {count(Math.floor(stats.total.hanzi / 500))} 本中文书（按每本 500 字估算）。</Text>
          <Text style={secondaryStyle()}>首次记录：{date ? `${date.slice(0, 4)}年${date.slice(4, 6)}月${date.slice(6)}日` : "尚未记录"}；活跃输入：{count(stats.activeDays)} 天。</Text>
          <Text style={secondaryStyle()}>仅记录已验证的工作台输入，不统计系统输入法或隐私模式下的输入。</Text>
        </> : <Text style={secondaryStyle()}>统计暂不可用：本机统计存储当前无法读取。</Text>}
      </PreferenceSection>
      <PreferenceSection title="英语词汇">
        {row("见过", [count(stats?.seen)])}
        {row("看熟", [count(stats?.familiar)])}
        {row("上屏过", [count(stats?.committed)])}
        {row("直接打出", [count(stats?.used)])}
        {row("本周新见", [count(stats?.newThisWeek)])}
        <Text style={secondaryStyle()}>熟悉阈值为 3</Text>
      </PreferenceSection>
      <PreferenceSection title="CEFR 等级">
        {row("等级", ["词表", "见过", "看熟", "上屏过"], true)}
        {!(stats?.levels.length) && <Text style={secondaryStyle()}>等级词表不可用</Text>}
        {["A1", "A2", "B1", "B2", "C1", "C2"].map((level) => {
          const item = stats?.levels.find((entry) => entry.level === level);
          return row(level, [count(item?.total), count(item?.seen), count(item?.familiar), count(item?.committed)]);
        })}
      </PreferenceSection>
      <PreferenceSection title="本机数据">
        <Text style={secondaryStyle()}>学习目录：{stats?.dataDirectory ?? "不可用"}</Text>
        <Text style={secondaryStyle()}>占用：{stats?.dataFiles == null || stats.dataBytes == null ? "不可用" : stats.dataFiles === 0 ? "目录为空" : `${count(stats.dataFiles)} 个文件，共 ${count(stats.dataBytes)} B（文件大小）`}</Text>
        <If when={props.onRefreshStatistics}><Button style={preferenceButtonStyle()} onPress={() => props.onRefreshStatistics?.()}><Text style={textStyle()}>刷新统计</Text></Button></If>
      </PreferenceSection>
    </>;
  }

  function learningMaintenance() {
    return (
      <PreferenceSection title="学习维护">
        <Text style={secondaryStyle()}>学习状态：{props.learning.learningEnabled ? "已启用" : "已停用"}</Text>
        <Text style={secondaryStyle()}>用户词：{props.learning.userWords} · 计数：{props.learning.counts} · n-gram：{props.learning.ngrams} · tick：{props.learning.tick}</Text>
        <Text style={secondaryStyle()}>丢弃：{props.learning.droppedEntries} · 跳过：{props.learning.skippedLines} · 阻止文件：{props.learning.blockedFiles} · 损坏文件：{props.learning.corruptFiles}</Text>
        <If when={props.learning.statisticsClearPending}>
          <Text style={secondaryStyle()}>统计清理：等待学习器确认</Text>
        </If>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button style={preferenceButtonStyle()} accessibilityLabel="清除学习统计" onPress={() => { invalidateConfirmations(); requestConfirmation("statistics"); }}><Text style={textStyle()}>清除学习统计</Text></Button>
          <Button style={preferenceButtonStyle()} accessibilityLabel="清除个人表达" onPress={() => { invalidateConfirmations(); requestConfirmation("expressions"); }}><Text style={textStyle()}>清除个人表达</Text></Button>
        </View>
        <If when={confirmStatistics() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
            <Text style={secondaryStyle()}>确认清除学习统计？用户词内容保留，计数、n-gram 与表达统计会清除。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button style={preferenceButtonStyle()} accessibilityLabel="确认清除学习统计" onPress={() => {
                const request = confirmStatistics();
                if (!isCurrentConfirmation(request, "statistics")) { confirmStatistics.set(null); return; }
                confirmStatistics.set(null);
                invalidateConfirmations();
                props.onClearStatistics();
              }}><Text style={textStyle()}>确认清除统计</Text></Button>
              <Button style={preferenceButtonStyle()} accessibilityLabel="取消清除学习统计" onPress={() => confirmStatistics.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={confirmExpressions() !== null}>
          <View style={{ flexDirection: "column", gap: 4, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
            <Text style={secondaryStyle()}>确认清除个人表达？表达词条与读音会删除，用户词与其他统计保留。</Text>
            <View style={{ flexDirection: "row", gap: 6 }}>
              <Button style={preferenceButtonStyle()} accessibilityLabel="确认清除个人表达" onPress={() => {
                const request = confirmExpressions();
                if (!isCurrentConfirmation(request, "expressions")) { confirmExpressions.set(null); return; }
                confirmExpressions.set(null);
                invalidateConfirmations();
                props.onClearPersonalExpressions();
              }}><Text style={textStyle()}>确认清除个人表达</Text></Button>
              <Button style={preferenceButtonStyle()} accessibilityLabel="取消清除个人表达" onPress={() => confirmExpressions.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </View>
          </View>
        </If>
        <If when={props.learningOperation !== null}>
          <Text style={secondaryStyle()}>{learningOperationText()}</Text>
        </If>
        <If when={props.maintenanceError.length > 0}>
          <Text style={secondaryStyle()}>{props.maintenanceError}</Text>
        </If>
      </PreferenceSection>
    );
  }

  const voiceSettings = (): NonNullable<DesktopSettings["voice"]> => props.settings.voice ?? { enabled: true, overlayDismissMs: 15_000 };
  const microphoneSettingsError = signal("");

  function voicePage() {
    function chooseKey(windowsPreviewKey: string) {
      applySettings({ ...props.settings, voice: { ...voiceSettings(), windowsPreviewKey } });
    }
    const key = () => voiceSettings().windowsPreviewKey ?? "F8";
    return <>
      <PreferenceSection title="语音输入">
        <SettingsSwitch accessibilityLabel="启用语音输入" checked={voiceSettings().enabled}
          onChange={({ checked }) => applySettings({ ...props.settings, voice: { ...voiceSettings(), enabled: checked } })}>
          <Text style={textStyle()}>启用语音输入</Text>
        </SettingsSwitch>
        <PreferenceFormRow label="快捷键">
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 8 }}>
            {choiceButton("F8", "按住说话 F8", key() === "F8", () => chooseKey("F8"))}
            {choiceButton("F9", "按住说话 F9", key() === "F9", () => chooseKey("F9"))}
            {choiceButton("恢复默认", "恢复默认快捷键", false, () => chooseKey("F8"))}
            {choiceButton("重试快捷键", "重试快捷键", false, props.onRetryVoiceShortcut)}
          </View>
        </PreferenceFormRow>
        <PreferenceFormRow label=""><Text style={secondaryStyle()}>按住说话：{key()}</Text></PreferenceFormRow>
        <PreferenceFormRow label=""><Text style={secondaryStyle()}>仅在输入预览的拼音框或按住说话控件聚焦时生效。若按键被其他程序占用，请换键或使用「开始本地语音」和「结束录音」。</Text></PreferenceFormRow>
        <GeneralNumberChoice label="预览关闭延时" testID="settings-voice-dismiss" unit="秒"
          value={voiceSettings().overlayDismissMs / 1000} values={[10, 15, 20, 30]}
          onPick={seconds => applySettings({ ...props.settings, voice: { ...voiceSettings(), overlayDismissMs: seconds * 1000 } })} />
        <PreferenceFormRow label=""><Text style={secondaryStyle()}>识别完成后，未确认的文本会在设定时间后清除。</Text></PreferenceFormRow>
      </PreferenceSection>
      <PreferenceSection title="识别与权限">
        <Text style={textStyle()}>识别语言：{props.voice.language}</Text>
        <Text style={secondaryStyle()}>{props.voice.availability}</Text>
        <Text style={textStyle()}>录音状态：{voiceStatus(props.voice)}</Text>
        <If when={props.onOpenMicrophoneSettings}>
          <Button style={preferenceButtonStyle()} accessibilityLabel="打开 Windows 麦克风设置" onPress={() => {
            microphoneSettingsError.set(props.onOpenMicrophoneSettings?.().error ?? "");
          }}><Text style={textStyle()}>打开 Windows 麦克风设置</Text></Button>
        </If>
        <If when={microphoneSettingsError() || props.voice.error}>
          <Text style={{ color: theme().errorText }}>{microphoneSettingsError() || props.voice.error}</Text>
        </If>
      </PreferenceSection>
      <PreferenceSection title="识别模型与润色">
        <Text style={secondaryStyle()}>当前仅支持简体中文本地识别；语音润色和云端识别不可用，不会发送录音或文本。</Text>
      </PreferenceSection>
    </>;
  }

  function candidateWindowPage() {
    function savePageSize(pageSize: number) {
      const result = applySettings({ ...props.settings, pageSize });
      retryPageSize.set(result.settings.pageSize === pageSize && Boolean(result.persistenceError));
    }
    return (
      <>
        <PreferenceSection title="候选数量">
          <GeneralNumberChoice label="本地候选数" testID="settings-page-size" value={props.settings.pageSize}
            values={[5, 6, 7, 8]} unit="个" onPick={savePageSize} />
          <GeneralNumberChoice label="AI 补充候选数" testID="settings-candidate-slots" value={props.aiPreferences.replacementSlots}
            values={[1, 2]} unit="个" onPick={props.onCandidateSlotsChange} />
          <If when={retryPageSize()}>
            {choiceButton("重试应用本地候选数", "重试应用本地候选数", false, () => savePageSize(props.settings.pageSize))}
          </If>
          <If when={props.slotStatus.message}>
            <Text style={secondaryStyle()}>{props.slotStatus.message}</Text>
          </If>
          <If when={props.slotStatus.retry}>
            {choiceButton("重试应用 AI 补充候选数", "重试应用 AI 补充候选数", false, () => props.onCandidateSlotsChange(props.aiPreferences.replacementSlots))}
          </If>
        </PreferenceSection>
        <PreferenceSection title="布局">
          <PreferenceFormRow label="排列方向">
            <Select testID="settings-orientation" accessibilityLabel="排列方向" value={props.settings.candidateOrientation}
              trigger={compactTrigger(props.settings.candidateOrientation === "horizontal" ? "横排" : "竖排")}
              items={[{ value: "horizontal", title: "横排" }, { value: "vertical", title: "竖排" }]}
              onChange={({ value }) => {
                if (value === "horizontal" || value === "vertical") applySettings({ ...props.settings, candidateOrientation: value });
              }} />
          </PreferenceFormRow>
          <PreferenceFormRow label="本地候选宽度">
            <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
              <Text style={secondaryStyle()}>{String(props.settings.candidateHorizontalWidth)}</Text>
              <Slider
                accessibilityLabel="横向候选宽度"
                disabled={props.settings.candidateOrientation === "vertical"}
                min={280}
                max={800}
                step={1}
                value={props.settings.candidateHorizontalWidth}
                onChangeEnd={(event) => {
                  if (props.settings.candidateOrientation === "vertical" || typeof event.value !== "number") return;
                  applySettings({ ...props.settings, candidateHorizontalWidth: event.value });
                }}
                style={{ flex: 1, minWidth: 0, minHeight: preferenceLayout.rowHeight }}
                trackStyle={{ height: preferenceLayout.rowHeight, justifyContent: "center" }}
                indicatorStyle={{ height: 4, backgroundColor: theme().divider }}
                rangeStyle={{ backgroundColor: theme().selectionBackground }}
                thumbStyle={{ width: 16, height: 16, backgroundColor: theme().selectionBackground }}
              />
            </View>
          </PreferenceFormRow>
          <PreferenceFormRow label="">
            <SettingsSwitch checked={props.settings.showPinyinInCandidates} accessibilityLabel="显示拼音"
              onChange={(event) => applySettings({ ...props.settings, showPinyinInCandidates: event.checked })}>
              <Text style={textStyle()}>显示拼音</Text>
            </SettingsSwitch>
          </PreferenceFormRow>
        </PreferenceSection>
        <PreferenceSection title="外观"><Text style={secondaryStyle()}>输入预览跟随系统主题，暂不支持单独设置外观。</Text></PreferenceSection>
      </>
    );
  }

  function supplementalSwitch(
    label: string,
    source: SupplementalSources["english"] | SupplementalSources["emoji"],
    onChange: (checked: boolean) => void,
  ) {
    const missing = !source.available && source.error.endsWith("resource is missing");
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
        <If when={missing} else={
          <If when={source.error.length > 0}><Text style={secondaryStyle()}>{source.error}</Text></If>
        }>
          <Text style={secondaryStyle()}>{label === "英文候选" ? "缺少英文词库，请在词库页检查更新。" : "缺少 Emoji 词库，请在词库页检查更新。"}</Text>
          {choiceButton("管理词库", label === "英文候选" ? "管理英文候选词库" : "管理 Emoji 候选词库", false, () => selectCategory("dictionary"))}
        </If>
        <If when={props.supplementalSources.pending && props.supplementalSources.pendingMessage.length > 0}>
          <Text style={secondaryStyle()}>{props.supplementalSources.pendingMessage}</Text>
        </If>
      </View>
    );
  }
  function AiInputRow(field: { label: string; value: string; onChange: (value: string) => void; masked?: boolean; placeholder?: string }) {
    return (
      <PreferenceFormRow label={field.label}>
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
      </PreferenceFormRow>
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
      <View style={{ gap: preferenceLayout.sectionGap }}>
        <PreferenceSection title="AI 与云服务">
        <Text style={secondaryStyle()}>{props.aiState.availability}</Text>
        {aiToggle("启用 AI", draft().masterEnabled, (masterEnabled) => props.onAiDraftChange({ masterEnabled }))}
        <PreferenceFormRow label="AI 响应速度">
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            {([["fast", "极速"], ["balanced", "平衡"], ["deep", "深度"]] as const).map(([responseSpeed, label]) =>
              choiceButton(label, `AI 响应速度：${label}`, draft().responseSpeed === responseSpeed,
                () => props.onAiDraftChange({ responseSpeed })))}
          </View>
        </PreferenceFormRow>
        <Text style={secondaryStyle()}>仅影响已知预设的云端候选增强。自定义服务使用通用参数，响应速度选项不生效。</Text>
          <AiSaveFeedback scope="master" />
        </PreferenceSection>
        <PreferenceSection title="候选增强（L2）">
          {aiToggle("启用 AI 候选增强", draft().l2Enabled, (l2Enabled) => props.onAiDraftChange({ l2Enabled }))}
          <PreferenceFormRow label="主动补查"><Text style={secondaryStyle()}>输入预览中按 Ctrl + / 或点「AI 补查」。{props.lookupStatus}</Text></PreferenceFormRow>
          <PreferenceFormRow label="AI 模式">
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            {choiceButton("本地（不上云）", "AI 模式：本地", draft().provider === "local", () => props.onAiDraftChange({ provider: "local" }))}
            {choiceButton("云端 API", "AI 模式：云端", draft().provider === "cloud", () => props.onAiDraftChange({ provider: "cloud" }))}
          </View>
          </PreferenceFormRow>
          <If when={draft().provider === "local"}>
            <AiInputRow label="本地服务地址" value={draft().localEndpoint} onChange={localEndpoint => props.onAiDraftChange({ localEndpoint })} />
            <AiInputRow label="本地模型" value={draft().localModel} onChange={localModel => props.onAiDraftChange({ localModel })} />
          </If>
          <AiSaveActions label="保存候选增强设置" scope="l2" />
        </PreferenceSection>
        <PreferenceSection title="自动句界纠错（L3）">
          {aiToggle("启用自动句界纠错", draft().l3AutoConsent, (l3AutoConsent) => props.onAiDraftChange({ l3AutoConsent }))}
          <Text style={secondaryStyle()}>此开关保存单独的自动纠错许可；原生证明与云端授权不满足时不会执行。</Text>
          <AiSaveFeedback scope="l3" />
        </PreferenceSection>
        <PreferenceSection title="云端 AI（第三方服务）">
            <AiInputRow label="云端服务地址" value={draft().cloudEndpoint} onChange={cloudEndpoint => { pendingConsent.set(null); props.onAiDraftChange({ cloudEndpoint }); }} />
            <Text style={secondaryStyle()}>可填写 HTTPS 基础地址或完整的 Chat Completions 地址。更改目的地址会清除原密钥和授权，请在 Key 栏重新输入。</Text>
            <AiInputRow label="云端模型" value={draft().cloudModel} onChange={cloudModel => props.onAiDraftChange({ cloudModel })} />
            <AiInputRow label="API key" value={draft().cloudKey} onChange={cloudKey => props.onAiDraftChange({ cloudKey, cloudKeyAction: cloudKey ? "replace" : "keep" })}
              masked placeholder={draft().hasCloudKey ? "已配置 · 留空保持不变" : "未配置"} />
            <View style={{ flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
              <Button style={preferenceButtonStyle()} disabled={!draft().hasCloudKey} accessibilityLabel="清除已保存的 API key" onPress={() => props.onAiDraftChange({ cloudKey: "", cloudKeyAction: "clear" })}><Text style={textStyle()}>清除 API key</Text></Button>
              <Text style={secondaryStyle()}>{draft().cloudKeyAction === "clear" ? "保存后清除密钥" : `密钥：${draft().hasCloudKey ? "已配置（不回显）" : "未配置"}`}</Text>
            </View>
            <Text style={secondaryStyle()}>点击将向相应地址发送密钥，测试连接可能少量计费。可直接手填模型 ID。</Text>
            {([true, false] as const).map(models => {
              const label = models ? "获取模型" : "测试连接";
              return <PreferenceFormRow label={models ? "模型列表地址" : "聊天接口地址"}>
                <View style={{ gap: 4, flexShrink: 1 }}>
                  <Text style={secondaryStyle()}>{props.checkTarget(models) || "请检查服务地址"}</Text>
                  <Button style={preferenceButtonStyle()} disabled={props.checking || !props.checkTarget(models)} accessibilityLabel={label}
                    onPress={() => props.onCheckCloud(models)}><Text style={textStyle()}>{label}</Text></Button>
                </View>
              </PreferenceFormRow>;
            })}
            <Text style={secondaryStyle()}>{props.checkResult.message}</Text>
            {props.checkResult.models.length > 0 && !props.checkResult.autoFill ? (
              <Select accessibilityLabel="选择模型" testID="settings-cloud-model"
                items={props.checkResult.models.map(value => ({ value, title: value }))}
                value={draft().cloudModel}
                popupStyle={{ padding: 4, backgroundColor: theme().settingsBackground, borderWidth: 1,
                  borderColor: theme().controlBorder, borderRadius: 6 }}
                itemClass="focus:bg-blue-100 dark:focus:bg-blue-950"
                itemStyle={{ minHeight: 28, paddingHorizontal: 8, borderRadius: 4 }}
                renderItem={item => <Text style={textStyle()}>{item.title}</Text>}
                onChange={({ value }) => {
                  if (value !== null && props.checkResult.models.includes(value)) props.onAiDraftChange({ cloudModel: value });
                }}
                trigger={<View style={{ padding: 6, borderWidth: 1, borderColor: theme().controlBorder }}>
                  <Text style={textStyle()}>选择模型 ▾</Text>
                </View>} />
            ) : null}
            <Text style={secondaryStyle()}>
              {cloudConsent()?.granted
                ? `当前授权：${cloudConsent()?.target ?? cloudConsent()?.origin} · ${cloudConsent()?.fieldScope}`
                : "当前没有云端授权记录。保存配置不会自动授权。"}
            </Text>
            <Text style={secondaryStyle()}>目的地址（原生规范化）：{props.aiState.cloudTarget || "请先保存有效端点"}</Text>
            <Text style={secondaryStyle()}>授权只针对已保存的地址和一种精确用途；切换用途会撤销原用途，不会合并权限。保存配置或 key 不等于授权。</Text>
            {([
              ["授权云端候选增强", cloudScopes.l2], ["授权云端自动纠错", cloudScopes.l3],
              ["授权云端显式改写", cloudScopes.rewrite],
            ] as const).map(([label, scope]) => (
              <View style={{ gap: 4 }}>
                <Text style={secondaryStyle()}>{scope}</Text>
                <Button style={preferenceButtonStyle()} accessibilityLabel={label} onPress={() => pendingConsent.set({ scope, endpoint: props.aiState.cloudTarget })}><Text style={textStyle()}>{label}</Text></Button>
              </View>
            ))}
            <If when={pendingConsent()}>
              <Text style={secondaryStyle()}>确认授权：{props.aiState.cloudTarget} · {pendingConsent()?.scope}。数据将发送到配置的第三方服务，按该服务政策处理。</Text>
              <Button style={preferenceButtonStyle()} accessibilityLabel="确认授权当前地址和字段范围" onPress={() => {
                const pending = pendingConsent(); pendingConsent.set(null);
                if (pending?.endpoint && pending.endpoint === props.aiState.cloudTarget) props.onCloudConsent(pending.scope, true, pending.endpoint);
              }}><Text style={textStyle()}>确认授权当前地址和字段范围</Text></Button>
              <Button style={preferenceButtonStyle()} accessibilityLabel="取消云端授权确认" onPress={() => pendingConsent.set(null)}><Text style={textStyle()}>取消</Text></Button>
            </If>
            <Button style={preferenceButtonStyle()} accessibilityLabel="撤销云端授权" onPress={() => {
              pendingConsent.set(null); props.onCloudConsent(cloudConsent()?.fieldScope ?? cloudScopes.l2, false, props.aiState.cloudTarget);
            }}><Text style={textStyle()}>撤销云端授权</Text></Button>
          <AiSaveActions label="保存 AI 设置" scope="all" />
        </PreferenceSection>
      </View>
    );
  }

  function AiSaveFeedback(action: { scope: "master" | "l2" | "l3" | "all" }) {
    return <If when={props.aiSaveStatus.message && (props.aiSaveStatus.scope ?? "all") === action.scope}>
      <Text style={{ color: props.aiSaveStatus.saved ? theme().settingsSecondaryText : theme().errorText }}>{props.aiSaveStatus.message}</Text>
    </If>;
  }

  function AiSaveActions(action: { label: string; scope: "l2" | "all" }) {
    return (
      <View style={{ gap: preferenceLayout.rowGap }}>
          <AiSaveFeedback scope={action.scope} />
          <Button accessibilityLabel={action.label} onPress={() => props.onSaveAi(action.scope)}
            style={{ alignSelf: "flex-start", minHeight: 40, paddingHorizontal: 16, borderRadius: 6, borderWidth: 2,
              borderColor: "transparent", backgroundColor: theme().selectionBackground, justifyContent: "center" }}
            focusStyle={{ borderColor: theme().selectionText }}>
            <Text style={{ fontSize: 14, fontWeight: "bold", color: theme().selectionText }}>{action.label}</Text>
          </Button>
      </View>
    );
  }

  function chineseInputPage() {
    const scheme = () => inputDraft().inputScheme ?? props.settings.inputScheme;
    const jianpin = () => inputDraft().jianpinEnabled ?? props.settings.jianpinEnabled;
    return (
      <View style={{ flexDirection: "column", gap: preferenceLayout.sectionGap }}>
        <PreferenceSection title="输入方案">
          <PreferenceFormRow label="输入方式">
            <View style={{ flexDirection: "row", gap: 6 }}>
              {choiceButton("全拼", "输入方式：全拼", scheme() === "quanpin", () => editInputDraft({ inputScheme: "quanpin" }))}
              {choiceButton("双拼", "输入方式：双拼", scheme() !== "quanpin", () => editInputDraft({
                inputScheme: props.settings.inputScheme === "quanpin" ? "ziranma" : props.settings.inputScheme,
              }))}
            </View>
          </PreferenceFormRow>
          <If when={scheme() !== "quanpin"}>
            <PreferenceFormRow label="双拼方案">
              <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
                <Each of={schemes.filter((item) => item.code !== "quanpin")} key={(item) => item.code}>
                  {(item) => choiceButton(item().label, item().label, scheme() === item().code, () => editInputDraft({ inputScheme: item().code }))}
                </Each>
              </View>
            </PreferenceFormRow>
          </If>
          <PreferenceFormRow label="简拼">
            <SettingsSwitch checked={jianpin()} accessibilityLabel="启用简拼"
              onChange={(event) => editInputDraft({ jianpinEnabled: event.checked })}>
              <Text style={textStyle()}>启用简拼</Text>
            </SettingsSwitch>
          </PreferenceFormRow>
          {choiceButton("应用输入设置", "应用输入设置", false, applyInputDraft)}
          <Text style={secondaryStyle()}>输入方案：{schemes.find(item => item.code === props.settings.inputScheme)?.label ?? "未知方案"}</Text>
          <If when={inputApplyStatus()}><Text style={secondaryStyle()}>{inputApplyStatus()}</Text></If>
        </PreferenceSection>
        <PreferenceSection title="候选类型">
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
        </PreferenceSection>
        <PreferenceSection title="模式与标点">
          <PreferenceFormRow label="中英文切换键">
            <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
              {([
                ["shift", "Shift"], ["control", "Control"], ["capsLock", "Caps Lock"], ["disabled", "已禁用"],
              ] as const).map(([value, label]) => choiceButton(label, `中英文切换键 ${label}`, props.settings.inputModeSwitchKey === value, () => applySettings({ ...props.settings, inputModeSwitchKey: value })))}
            </View>
          </PreferenceFormRow>
          <PreferenceFormRow label=""><Text style={secondaryStyle()}>Caps Lock 选择会同时切换中英文模式；Windows 仍负责 Caps Lock 的字母大小写。禁用后不响应修饰键切换。</Text></PreferenceFormRow>
          <PreferenceFormRow label="中文标点">
            <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
              {choiceButton("全角", "中文标点全角", props.settings.chinesePunctuationMode === "fullwidth", () => applySettings({ ...props.settings, chinesePunctuationMode: "fullwidth" }))}
              {choiceButton("半角", "中文标点半角", props.settings.chinesePunctuationMode === "halfwidth", () => applySettings({ ...props.settings, chinesePunctuationMode: "halfwidth" }))}
            </View>
          </PreferenceFormRow>
          <PreferenceFormRow label="英文标点">
            <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
              {choiceButton("全角", "英文标点全角", props.settings.englishPunctuationMode === "fullwidth", () => applySettings({ ...props.settings, englishPunctuationMode: "fullwidth" }))}
              {choiceButton("半角", "英文标点半角", props.settings.englishPunctuationMode === "halfwidth", () => applySettings({ ...props.settings, englishPunctuationMode: "halfwidth" }))}
            </View>
          </PreferenceFormRow>
        <SettingsSwitch
          checked={props.settings.smartPunctuationEnabled}
          accessibilityLabel="启用智能标点"
          onChange={(event) => applySettings({ ...props.settings, smartPunctuationEnabled: event.checked })}
        ><Text style={textStyle()}>智能标点</Text></SettingsSwitch>
        <Text style={secondaryStyle()}>Caps Lock 大小写由 Windows 保持；中文模式使用输入法标点策略，英文模式保留英文大小写与直接文本。</Text>
        </PreferenceSection>
        <PreferenceSection title="输入工具与空格">
          {([
            { key: "spacingHanLatin", label: "汉字与拉丁字母之间自动加空格", defaultValue: false },
            { key: "spacingHanDigit", label: "汉字与数字之间自动加空格", defaultValue: false },
            { key: "dateTimeCandidatesEnabled", label: "日期与时间候选", defaultValue: true },
            { key: "vShortcutsEnabled", label: "全拼 v 快捷入口", defaultValue: true },
          ] as const).map((item) => (
            <SettingsSwitch checked={props.settings[item.key] ?? item.defaultValue}
              accessibilityLabel={item.label}
              onChange={({ checked }) => applySettings({ ...props.settings, [item.key]: checked })}>
              <Text style={textStyle()}>{item.label}</Text>
            </SettingsSwitch>
          ))}
          <Text style={secondaryStyle()}>v + 空格打开 Emoji／符号工具栏；v + 算式显示计算结果。</Text>
          <Text style={secondaryStyle()}>自动记录剪贴板历史仅在 macOS 提供。</Text>
        </PreferenceSection>
        {auxiliaryInputSection()}
      </View>
    );
  }

  function auxiliaryInputSection() {
    // Read inside the controls: a read here would rebuild them all on every change and drop the focus.
    const auxiliary = () => props.settings.auxiliary ?? {
      enabled: false, trigger: ";", showAnnotations: false, keepEmpty: true,
    };
    function apply(patch: Partial<AuxiliarySettings>) {
      applySettings({ ...props.settings, auxiliary: { ...auxiliary(), ...patch } });
    }
    return <PreferenceSection title="辅助码">
      <SettingsSwitch checked={auxiliary().enabled} accessibilityLabel="启用辅助码"
        onChange={({ checked }) => apply({ enabled: checked })}><Text style={textStyle()}>启用辅助码</Text></SettingsSwitch>
      <SettingsSwitch checked={auxiliary().showAnnotations} accessibilityLabel="显示辅助码注释"
        onChange={({ checked }) => apply({ showAnnotations: checked })}><Text style={textStyle()}>显示辅助码注释</Text></SettingsSwitch>
      <SettingsSwitch checked={auxiliary().keepEmpty} accessibilityLabel="删除最后一码后保留辅助段"
        onChange={({ checked }) => apply({ keepEmpty: checked })}><Text style={textStyle()}>删除最后一码后保留辅助段</Text></SettingsSwitch>
      <PreferenceFormRow label="触发键">
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 4 }}>
          {[";", ",", "/", ":", "?", "\\", "-", "="].map(trigger =>
            choiceButton(trigger, `辅助码触发键 ${trigger}`, auxiliary().trigger === trigger, () => apply({ trigger })))}
        </View>
      </PreferenceFormRow>
      <Button style={preferenceButtonStyle()} onPress={() => selectCategory("dictionary")}><Text style={textStyle()}>管理辅助词库…</Text></Button>
      <Text style={secondaryStyle()}>{props.dictionaryLibrary.effectiveAuxiliaryId
        ? "已选择辅助词库。" : props.dictionaryLibrary.auxiliaryError ?? "没有可用的已选辅助词库。"}</Text>
      <If when={auxiliary().enabled && !props.dictionaryLibrary.effectiveAuxiliaryId && Boolean(props.onDictionaryResource)}>
        <StrokeDownloadPrompt updates={props.dictionaryUpdates ?? null}
          onResource={(action, id) => props.onDictionaryResource?.(action, id)} />
      </If>
    </PreferenceSection>;
  }

  function fuzzyPage() {
    const count = () => [...initialFuzzy, ...finalFuzzy].filter(item => props.settings.fuzzyMask & item.bit).length;
    return (
      <>
        <PreferenceSection title="声母">{fuzzySwitches(initialFuzzy)}</PreferenceSection>
        <PreferenceSection title="韵母">{fuzzySwitches(finalFuzzy)}</PreferenceSection>
        <PreferenceSection title="生效状态">
          <Text style={secondaryStyle()}>{count() ? `已启用 ${count()} 项` : "未启用模糊音"}</Text>
          {choiceButton("清空模糊音", "清空模糊音", false, () => {
            if (count()) applySettings({ ...props.settings, fuzzyMask: 0 });
          })}
        </PreferenceSection>
      </>
    );
  }

  function dictionaryPage() {
    const dictionaryName = (id: string) => id === "bundled-base" ? "默认基础词库" : id === "bundled-domain" ? "领域扩展词库" : id;
    const activeExtensions = props.dictionaryLibrary.enabledExtensionIds;
    const pendingBase = props.dictionaryLibrary.pendingDesiredBaseId;
    const pendingExtensions = props.dictionaryLibrary.pendingEnabledExtensionIds;
    function entryLine(entry: DictionaryEntry) {
      const active = entry.id === props.dictionaryLibrary.effectiveBaseId || activeExtensions.includes(entry.id);
      const pending = entry.id === pendingBase || pendingExtensions.includes(entry.id);
      return (
        <View style={{ flexDirection: "column", gap: 3, padding: 8, borderWidth: 1, borderColor: theme().divider }}>
          <Text style={textStyle()}>{dictionaryName(entry.id) !== entry.id ? dictionaryName(entry.id) : entry.displayName} · {entry.role === "base" ? "基础" : "扩展"}</Text>
          <Text style={secondaryStyle()}>路径：{entry.path}</Text>
          <Text style={secondaryStyle()}>大小：{entry.byteLength} bytes · SHA-256：{entry.sha256}</Text>
          <Text style={secondaryStyle()}>词条：{entry.entryCount} · 键数：{entry.keyCount} · {entry.bundled ? "bundled" : "private"} · {entry.available ? "可用" : "不可用"}</Text>
          <Text style={secondaryStyle()}>状态：{active ? "已生效" : "未启用"}{pending ? " · 待应用" : ""}</Text>
          <If when={Boolean(entry.error)}>
            <Text style={secondaryStyle()}>{entry.error ?? ""}</Text>
          </If>
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
            <If when={entry.role === "base"}>
              <Button style={preferenceButtonStyle()} accessibilityLabel={`选择基础词库 ${entry.id}`} selected={entry.id === props.dictionaryLibrary.effectiveBaseId} onPress={() => selectBase(entry.id)}><Text style={textStyle()}>选择基础词库</Text></Button>
            </If>
            <If when={entry.role === "extension"}>
              <SettingsSwitch checked={activeExtensions.includes(entry.id)} accessibilityLabel={`启用扩展词库 ${entry.id}`} onChange={(event) => toggleExtension(entry.id, event.checked)}><Text style={textStyle()}>启用扩展</Text></SettingsSwitch>
            </If>
          <If when={active}>
            <Button style={preferenceButtonStyle()} accessibilityLabel={`导出词库 ${entry.id}`} onPress={() => exportDictionary(entry.id)}><Text style={textStyle()}>导出</Text></Button>
          </If>
          </View>
          <If when={props.pendingExport?.id === entry.id}>
            <View style={{ flexDirection: "column", gap: 4 }}>
              <Text style={secondaryStyle()}>目标已存在或需要覆盖确认：{props.pendingExport?.destination}</Text>
              <View style={{ flexDirection: "row", gap: 6 }}>
                <Button style={preferenceButtonStyle()} accessibilityLabel={`确认覆盖导出 ${entry.id}`} onPress={props.onConfirmExport}><Text style={textStyle()}>确认覆盖导出</Text></Button>
                <Button style={preferenceButtonStyle()} accessibilityLabel={`取消导出 ${entry.id}`} onPress={props.onCancelExport}><Text style={textStyle()}>取消导出</Text></Button>
              </View>
            </View>
          </If>
        </View>
      );
    }
    return (
      <View style={{ flexDirection: "column", gap: preferenceLayout.sectionGap }}>
        <DictionaryUpdatesView state={props.dictionaryUpdates ?? null} onCommand={props.onDictionaryCommand ?? (() => {})}
          onInstall={(confirmedDropped) => props.onDictionaryInstall?.(confirmedDropped)} />
        <PreferenceSection title="词库与方案">
          <If when={props.dictionary !== null}>
            <Text style={secondaryStyle()}>词库路径：{props.dictionary?.dictionaryPath ?? ""}</Text>
            <Text style={secondaryStyle()}>输入方案：{schemes.find(item => item.code === props.dictionary?.scheme)?.label ?? "未知方案"}</Text>
            <Text style={secondaryStyle()}>词条：{props.dictionary?.entryCount ?? 0} · 键数：{props.dictionary?.keyCount ?? 0}</Text>
            <Text style={secondaryStyle()}>语言模型：{props.dictionary?.hasLanguageModel ? "有" : "无"} · 学习器：{props.dictionary?.hasLearner ? "有" : "无"}</Text>
          </If>

          <Text style={secondaryStyle()}>当前基础词库：{dictionaryName(props.dictionaryLibrary.effectiveBaseId ?? "无")}</Text>
          <Text style={secondaryStyle()}>当前扩展词库：{activeExtensions.length ? activeExtensions.map(dictionaryName).join("、") : "无"}</Text>

          {choiceButton(showDictionaryDiagnostics() ? "收起诊断信息" : "显示诊断信息", "词库诊断信息", showDictionaryDiagnostics(), () => showDictionaryDiagnostics.set(!showDictionaryDiagnostics()))}
          <If when={showDictionaryDiagnostics()}>
            <Text style={secondaryStyle()}>方案信息：{props.dictionary?.scheme ?? "—"} ({props.dictionary?.schemeCode ?? "—"})</Text>
            <Each of={props.dictionaryLibrary.entries} key={entry => entry.id}>
              {entry => <Text style={secondaryStyle()}>{entry().displayName} · {entry().role} · {entry().id}</Text>}
            </Each>
          </If>
          <If when={(pendingBase !== null && pendingBase !== undefined) || pendingExtensions.length > 0 || Boolean(props.dictionaryLibrary.pendingMessage)}>
            <Text style={secondaryStyle()}>待应用：基础 {dictionaryName(pendingBase ?? "—")} · 扩展 {pendingExtensions.map(dictionaryName).join("、") || "无"} · {props.dictionaryLibrary.pendingMessage ?? "等待空闲应用"}</Text>
          </If>
          <If when={props.dictionaryOperation !== null}>
            <Text style={secondaryStyle()}>{dictionaryOperationText()}</Text>
          </If>
          <If when={Boolean(props.dictionaryLibrary.libraryError)}>
            <Text style={secondaryStyle()}>{props.dictionaryLibrary.libraryError ?? ""}</Text>
          </If>
          <View style={{ flexDirection: "row", flexWrap: "wrap", gap: preferenceLayout.rowGap }}>
            <Button style={preferenceButtonStyle()} accessibilityLabel="导入基础词库" onPress={() => importDictionary("base")}><Text style={textStyle()}>导入基础词库</Text></Button>
            <Button style={preferenceButtonStyle()} accessibilityLabel="导入扩展词库" onPress={() => importDictionary("extension")}><Text style={textStyle()}>导入扩展词库</Text></Button>
          </View>
          <Each of={props.dictionaryLibrary.entries.filter(entry => entry.role !== "auxiliary")} key={(entry) => entry.id}>
            {(entry) => entryLine(entry())}
          </Each>
          <If when={props.dictionary === null}>
            <Text style={secondaryStyle()}>词库信息不可用</Text>
          </If>
        </PreferenceSection>
        <OptionalExtensionsView library={props.dictionaryLibrary} updates={props.dictionaryUpdates ?? null}
          onDisable={(id) => toggleExtension(id, false)}
          onResource={(action, id) => props.onDictionaryResource?.(action, id)}
          onLicense={(id) => props.onDictionaryLicense?.(id) ?? ""} />
        <If when={Boolean(props.onImportAuxiliary && props.onSelectAuxiliary)}>
          <AuxiliaryDictionariesView library={props.dictionaryLibrary} updates={props.dictionaryUpdates ?? null}
            onSelect={(id) => props.onSelectAuxiliary?.(id)}
            onRemoveImported={(id) => props.onRemoveAuxiliary?.(id)}
            onImport={(options) => props.onImportAuxiliary?.(options)}
            onResource={(action, id) => props.onDictionaryResource?.(action, id)}
            onLicense={(id) => props.onDictionaryLicense?.(id) ?? ""}
            onBeforeAction={invalidateConfirmations} />
        </If>
      </View>
    );
  }

  function selectCategory(next: PreferenceCategory) {
    if (category() === next) return;
    invalidateConfirmations();
    pendingConsent.set(null);
    if (props.pendingExport) props.onCancelExport();
    if (next === "statistics") props.onRefreshStatistics?.();
    showDictionaryDiagnostics.set(false);
    props.onLeavePage();
    category.set(next);
  }

  function activePage(page: PreferenceCategory) {
    switch (page) {
      case "candidateWindow": return candidateWindowPage();
      case "chineseInput": return chineseInputPage();
      case "fuzzy": return fuzzyPage();
      case "cloud": return <AiSettingsSection />;
      case "voice": return voicePage();
      case "statistics": return statisticsPage();
      case "dictionary": return dictionaryPage();
      case "advanced": return (
        <>
        <If when={props.offlinePublication === "failed" || props.offlinePublication === "published"}>
          <PreferenceSection title="系统输入法">
            <Text style={secondaryStyle()}>{props.offlinePublication === "failed"
              ? "已保存到工作台，系统输入法仍使用上一份配置。"
              : "离线设置已发布，尚未验证当前应用是否已采用。"}</Text>
            <If when={props.offlinePublication === "failed" && props.onRetryOfflinePublication}>
              {choiceButton("重试发布", "重试发布系统输入法设置", false, () => props.onRetryOfflinePublication?.())}
            </If>
          </PreferenceSection>
        </If>
        <PreferenceSection title="请求调优"><Text style={secondaryStyle()}>此版本不支持自定义请求参数。可在「云服务」调整 AI 响应速度。</Text></PreferenceSection>
        <PreferenceSection title="文件位置">
          <If when={props.onOpenLocation} else={<Text style={secondaryStyle()}>无法从此宿主打开设置位置。</Text>}>
            <PreferenceFormRow label="配置文件">{choiceButton("打开配置文件", "打开配置文件", false, () => openLocation("file"))}</PreferenceFormRow>
            <PreferenceFormRow label="数据目录">{choiceButton("打开数据目录", "打开数据目录", false, () => openLocation("directory"))}</PreferenceFormRow>
          </If>
          <If when={locationStatus()}><Text style={secondaryStyle()}>{locationStatus()}</Text></If>
        </PreferenceSection>
        </>
      );
      case "about": return (
        <PreferenceSection title="灵犀输入法">
          <PreferenceFormRow label="版本"><Text style={textStyle()}>{about.version}</Text></PreferenceFormRow>
          <PreferenceFormRow label="许可"><Text style={textStyle()}>{about.license}</Text></PreferenceFormRow>
          <PreferenceFormRow label="更新"><Text style={secondaryStyle()}>{about.updateStatus}</Text></PreferenceFormRow>
        </PreferenceSection>
      );
      case "general": return generalPage();
    }
  }

  return (
    <View testID="preferences-surface" style={{ flex: 1, flexDirection: "row", backgroundColor: theme().settingsBackground }}>
        <View
          style={{ flexDirection: "column", width: preferenceLayout.sidebarWidth, flexShrink: 0, padding: 8,
            backgroundColor: theme().navigationBackground, borderRightWidth: 1, borderRightColor: theme().divider }}
          accessibilityLabel="设置导航布局：左侧栏"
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
                  width: "100%", minHeight: preferenceLayout.navigationRowHeight, flexDirection: "row", alignItems: "center", paddingHorizontal: 10,
                  borderRadius: 4, borderLeftWidth: 3, borderLeftColor: "transparent", justifyContent: "flex-start",
                  backgroundColor: category() === item().id ? theme().navigationSelectedBackground : "transparent",
                }}
                onPress={() => selectCategory(item().id)}
              >
                <Text style={{ fontSize: 13, color: category() === item().id ? theme().navigationSelectedText : theme().settingsText }}>{item().label}</Text>
              </Button>
            )}
          </Each>
        </View>
        <View style={{ flex: 1, minWidth: 0, minHeight: 0 }}>
          <Each of={categories.filter((item) => item.id === category())} key={(item) => item.id}>
            {(item) => (
              <Scroll testID="preferences-page-scroll"
                style={{ flex: 1, minWidth: 0, minHeight: 0 }}
                contentStyle={{ alignItems: "center", padding: preferenceLayout.pagePadding }}
              >
                <View style={{ width: "100%", maxWidth: preferenceLayout.pageWidth, flexDirection: "column", gap: preferenceLayout.sectionGap }}>
                  <Text style={{ fontSize: preferenceLayout.pageTitleSize, fontWeight: "bold", color: theme().settingsText }}>
                    {item().label}
                  </Text>
                  {activePage(item().id)}
                </View>
              </Scroll>
            )}
          </Each>
        </View>
    </View>
  );
}
