import { Scroll, signal, Text, View } from "nsh";
import { Button, Slider, Switch } from "nsh/base";
import { windowState } from "nsh/desktop";
import { activeTheme } from "./theme";
import type { DesktopInfo, DesktopSettings, SupplementalSources } from "./native";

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
  onApply: (settings: DesktopSettings) => void;
  onReload: () => void;
  onClose: () => void;
}) {
  const theme = activeTheme();
  const category = signal<PreferenceCategory>("general");
  const compactLayout = () => (windowState()?.contentBounds.size.width ?? 1000) < 760;
  const textStyle = { color: theme.candidateText };
  const secondaryStyle = { color: theme.candidateSecondaryText };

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
                props.onApply({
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
                onPress={() => props.onApply({ ...props.settings, pageSize: size() })}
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
            onChange={(event) => props.onApply({ ...props.settings, learningPaused: event.checked })}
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
                onPress={() => props.onApply({ ...props.settings, selectionThreshold: threshold() })}
              >
                <Text style={textStyle}>{threshold()} 次</Text>
              </Button>
            )}
          </Each>
        </View>
        <Text style={secondaryStyle}>修改后从下一次组合开始生效</Text>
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
            onPress={() => props.onApply({ ...props.settings, candidateOrientation: "horizontal" })}
          ><Text style={textStyle}>横排 · horizontal</Text></Button>
          <Button
            accessibilityLabel="竖排 · vertical"
            selected={props.settings.candidateOrientation === "vertical"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, candidateOrientation: "vertical" })}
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
              props.onApply({ ...props.settings, candidateHorizontalWidth: event.value });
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
            onChange={(event) => props.onApply({ ...props.settings, showPinyinInCandidates: event.checked })}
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
                onPress={() => props.onApply({ ...props.settings, inputScheme: scheme().code })}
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
            onChange={(event) => props.onApply({ ...props.settings, jianpinEnabled: event.checked })}
            trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
            checkedStyle={{ backgroundColor: theme.selectionBackground }}
            thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
          >
            <Text style={textStyle}>启用简拼</Text>
          </Switch>
          <Text style={secondaryStyle}>简拼：{props.settings.jianpinEnabled ? "已启用" : "已停用"}</Text>
        </View>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>模式与标点</Text>
        <Text style={secondaryStyle}>中英文切换键：{props.settings.inputModeSwitchKey === "shift" ? "Shift" : props.settings.inputModeSwitchKey === "control" ? "Control" : props.settings.inputModeSwitchKey}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="中英文切换键 Shift"
            selected={props.settings.inputModeSwitchKey === "shift"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, inputModeSwitchKey: "shift" })}
          ><Text style={textStyle}>Shift</Text></Button>
          <Button
            accessibilityLabel="中英文切换键 Control"
            selected={props.settings.inputModeSwitchKey === "control"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, inputModeSwitchKey: "control" })}
          ><Text style={textStyle}>Control</Text></Button>
        </View>
        <Text style={secondaryStyle}>中文标点：{props.settings.chinesePunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="中文标点全角"
            selected={props.settings.chinesePunctuationMode === "fullwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, chinesePunctuationMode: "fullwidth" })}
          ><Text style={textStyle}>全角</Text></Button>
          <Button
            accessibilityLabel="中文标点半角"
            selected={props.settings.chinesePunctuationMode === "halfwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, chinesePunctuationMode: "halfwidth" })}
          ><Text style={textStyle}>半角</Text></Button>
        </View>
        <Text style={secondaryStyle}>英文标点：{props.settings.englishPunctuationMode}</Text>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          <Button
            accessibilityLabel="英文标点全角"
            selected={props.settings.englishPunctuationMode === "fullwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, englishPunctuationMode: "fullwidth" })}
          ><Text style={textStyle}>全角</Text></Button>
          <Button
            accessibilityLabel="英文标点半角"
            selected={props.settings.englishPunctuationMode === "halfwidth"}
            selectedStyle={{ backgroundColor: theme.selectionBackground }}
            onPress={() => props.onApply({ ...props.settings, englishPunctuationMode: "halfwidth" })}
          ><Text style={textStyle}>半角</Text></Button>
        </View>
        <Switch
          checked={props.settings.smartPunctuationEnabled}
          accessibilityLabel="启用智能标点"
          onChange={(event) => props.onApply({ ...props.settings, smartPunctuationEnabled: event.checked })}
          trackStyle={{ width: 36, height: 20, backgroundColor: theme.divider }}
          checkedStyle={{ backgroundColor: theme.selectionBackground }}
          thumbStyle={{ width: 16, height: 16, backgroundColor: theme.selectionText }}
        ><Text style={textStyle}>智能标点</Text></Switch>
        <Text style={secondaryStyle}>Caps Lock 大小写由 Windows 保持；中文模式使用输入法标点策略，英文模式保留英文大小写与直接文本。</Text>
        {supplementalSwitch(
          "英文候选",
          props.supplementalSources.english,
          (checked) => props.onApply({ ...props.settings, englishCandidatesEnabled: checked }),
        )}
        {supplementalSwitch(
          "Emoji 候选",
          props.supplementalSources.emoji,
          (checked) => props.onApply({ ...props.settings, emojiCandidatesEnabled: checked }),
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
    return (
      <View style={{ flexDirection: "column", gap: 4 }}>
        <Text style={{ fontSize: 18, color: theme.candidateText }}>词库与方案（只读）</Text>
        <If when={props.dictionary !== null}>
          <Text style={secondaryStyle}>词库路径：{props.dictionary?.dictionaryPath ?? ""}</Text>
          <Text style={secondaryStyle}>方案信息：{props.dictionary?.scheme ?? ""} ({props.dictionary?.schemeCode ?? 0})</Text>
          <Text style={secondaryStyle}>词条：{props.dictionary?.entryCount ?? 0} · 键数：{props.dictionary?.keyCount ?? 0}</Text>
          <Text style={secondaryStyle}>
            语言模型：{props.dictionary?.hasLanguageModel ? "有" : "无"} · 学习器：{props.dictionary?.hasLearner ? "有" : "无"}
          </Text>
        </If>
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
        <Button onPress={props.onReload}><Text style={textStyle}>重新读取配置</Text></Button>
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
                onPress={() => category.set(item().id)}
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
