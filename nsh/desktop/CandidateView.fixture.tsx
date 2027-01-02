import { host, mount, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement } from "./native";
import type { AiWord, DesktopSettings, DesktopSnapshot } from "./native";

const texts = (host.params.texts ?? ["你好", "你号", "尼好", "尼号", "拟好", "泥蒿", "倪好", "妮好"]) as string[];
const snapshot = signal<DesktopSnapshot>({
  status: "ready", generation: 1, preedit: [{ text: "nihao", kind: 1 }], displayPinyin: "ni hao", rawInput: "nihao",
  candidates: texts.map(text => ({ text, keySpan: 5, kind: 0, source: 0, flags: 0 })),
  livePageSize: host.params.livePageSize as number | undefined,
  windowStart: Number(host.params.windowStart ?? 0), highlight: Number(host.params.highlight ?? host.params.windowStart ?? 0),
  hasMore: host.params.hasMore !== false, commit: "", error: "",
  ...(typeof host.params.auxiliaryCode === "string" ? { auxiliaryActive: true, auxiliaryCode: host.params.auxiliaryCode } : {}),
});
const settings = signal<DesktopSettings>({
  inputScheme: "quanpin", inputModeSwitchKey: "shift", chinesePunctuationMode: "fullwidth", englishPunctuationMode: "halfwidth",
  smartPunctuationEnabled: true, jianpinEnabled: true, fuzzyMask: 0, pageSize: Number(host.params.pageSize ?? 8), selectionThreshold: 1,
  learningPaused: true, englishCandidatesEnabled: true, emojiCandidatesEnabled: true,
  candidateOrientation: host.params.vertical === true ? "vertical" : "horizontal",
  candidateHorizontalWidth: Number(host.params.width ?? 398), showPinyinInCandidates: host.params.showPinyin !== false,
});
const aiWords = signal<AiWord[]>(host.params.deferAi === true ? [] : fixtureWords());
const availableWidth = signal<number | undefined>(undefined);
function fixtureWords(): AiWord[] {
  return (host.params.aiTexts as string[] ?? []).map((text, index) => ({ text, token: `ai-${index}`, generation: 1 }));
}

const ready = signal(false);
const nativeSelection = signal("");
const nativeFixture = host.params.nativeFixture === true;
// Match Workbench's asynchronous startup: native measurement prepares first.
setTimeout(() => ready.set(true), 0);
mount(() => <View style={{ padding: 16, flexDirection: "column", gap: 12 }}>
  <CandidateTextMeasurement />
  <View style={{ width: "100%", minWidth: 0, alignItems: "flex-start" }} onLayout={({ bounds }) => {
    availableWidth.set(bounds.size.width);
    if (!nativeFixture) host.post("reloadConfig", { fixtureWidth: bounds.size.width });
  }}>
    <If when={ready()}><CandidateView snapshot={snapshot()} settings={settings()} preeditText="ni hao" aiWords={aiWords()}
      replacementSlots={Number(host.params.replacementSlots ?? 2)}
      markedIndices={host.params.markedIndices as number[] | undefined}
      manualLookup={host.params.manual === true}
      availablePanelWidth={availableWidth()}
      onSelect={index => {
        if (nativeFixture) nativeSelection.set(`已选 L1：${index}`);
        else host.post("applySettings", { index });
      }} onPage={delta => { if (!nativeFixture) host.post("reloadConfig", { delta }); }}
      onSelectAi={(token, generation) => {
        if (nativeFixture) nativeSelection.set(`已选 AI：${token}/${generation}`);
        else host.post("configureAi", { token, generation });
      }}
      onFirstRow={(generation, count) => { if (!nativeFixture) host.post("persist", { generation, count }); }} /></If>
  </View>
  <If when={nativeFixture}><Text>{nativeSelection()}</Text></If>
  <Button onPress={() => aiWords.set(fixtureWords())}><Text>送达补充候选</Text></Button>
  <Button onPress={() => snapshot.update(value => ({ ...value, windowStart: 8, highlight: 8 }))}><Text>切换测试候选页</Text></Button>
  <Button onPress={() => snapshot.update(value => ({ ...value }))}><Text>重新绑定当前候选</Text></Button>
  <Button onPress={() => snapshot.update(value => ({ ...value, generation: value.generation + 1 }))}><Text>更新候选代次</Text></Button>
  <Button onPress={() => aiWords.update(value => value.map(word => ({ ...word, generation: 0 })))}><Text>设置过期 AI</Text></Button>
  <Button onPress={() => settings.update(value => ({ ...value, candidateHorizontalWidth: 280 }))}><Text>缩窄候选宽度</Text></Button>
</View>);
