import { host, mount, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { CandidateView } from "./CandidateView";
import { CandidateTextMeasurement } from "./native";
import type { AiWord, DesktopSettings, DesktopSnapshot } from "./native";

const texts = (host.params.texts ?? ["你好", "你号", "尼好", "尼号", "拟好", "泥蒿", "倪好", "妮好"]) as string[];
const snapshot = signal<DesktopSnapshot>({
  status: "ready", generation: 1, preedit: [{ text: "nihao", kind: 1 }], displayPinyin: "ni hao", rawInput: "nihao",
  candidates: texts.map(text => ({ text, keySpan: 5, kind: 0, source: 0, flags: 0 })),
  windowStart: Number(host.params.windowStart ?? 0), highlight: Number(host.params.windowStart ?? 0),
  hasMore: host.params.hasMore !== false, commit: "", error: "",
});
const settings = signal<DesktopSettings>({
  inputScheme: "quanpin", inputModeSwitchKey: "shift", chinesePunctuationMode: "fullwidth", englishPunctuationMode: "halfwidth",
  smartPunctuationEnabled: true, jianpinEnabled: true, fuzzyMask: 0, pageSize: 8, selectionThreshold: 1,
  learningPaused: true, englishCandidatesEnabled: true, emojiCandidatesEnabled: true,
  candidateOrientation: host.params.vertical === true ? "vertical" : "horizontal",
  candidateHorizontalWidth: Number(host.params.width ?? 398), showPinyinInCandidates: host.params.showPinyin !== false,
});
const aiWords = signal<AiWord[]>((host.params.aiTexts as string[] ?? []).map((text, index) => ({ text, token: `ai-${index}`, generation: 1 })));

const ready = signal(false);
// Match Workbench's asynchronous startup: native measurement prepares first.
setTimeout(() => ready.set(true), 0);
mount(() => <View style={{ padding: 16, flexDirection: "column", gap: 12 }}>
  <CandidateTextMeasurement />
  <If when={ready()}><CandidateView snapshot={snapshot()} settings={settings()} preeditText="ni hao" aiWords={aiWords()}
    aiPromoted={host.params.aiPromoted === true}
    onSelect={index => host.post("applySettings", { index })} onPage={delta => host.post("reloadConfig", { delta })}
    onSelectAi={(token, generation) => host.post("configureAi", { token, generation })}
    onFirstRow={(generation, count) => host.post("persist", { generation, count })} /></If>
  <Button onPress={() => snapshot.update(value => ({ ...value, generation: value.generation + 1 }))}><Text>更新候选代次</Text></Button>
  <Button onPress={() => aiWords.update(value => value.map(word => ({ ...word, generation: 0 })))}><Text>设置过期 AI</Text></Button>
  <Button onPress={() => settings.update(value => ({ ...value, candidateHorizontalWidth: 280 }))}><Text>缩窄候选宽度</Text></Button>
</View>);
