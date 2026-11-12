import { host, mount, signal, View } from "nsh";
import { Workbench } from "./Workbench";
import { CandidateTextMeasurement } from "./native";
import type { WorkbenchHost } from "./workbenchController";
import type { DesktopSettings, DesktopSnapshot } from "./native";

const candidates = ["你好", "你号", "尼好", "尼号", "拟好", "泥蒿", "倪好", "妮好", "您", "逆差"].map((text) => ({
  text, keySpan: 2, kind: 0, source: 0, flags: 0,
}));
let frame: DesktopSnapshot = {
  status: "ready",
  generation: 0,
  preedit: [{ text: "nihao", kind: 0 }],
  displayPinyin: "ni hao",
  rawInput: "nihao",
  candidates,
  windowStart: 0,
  highlight: 0,
  hasMore: false,
  commit: "",
  error: "",
};

const fakeHost: WorkbenchHost = {
  snapshot: () => ({ ...frame }),
  processKey: (key) => {
    if (key.key === "=" || key.key === "PageDown") frame.windowStart = 8;
    if (key.key === "-" || key.key === "PageUp") frame.windowStart = 0;
    frame.generation += 1;
    frame.commit = "";
    return { ...frame };
  },
  select: (index) => {
    frame.generation += 1;
    frame.commit = frame.candidates[index]?.text ?? "";
    return { ...frame };
  },
  info: () => ({
    info: {
      dictionaryPath: "fixture.lx", entryCount: 10, keyCount: 2,
      hasLanguageModel: true, hasLearner: true, scheme: "quanpin", schemeCode: 0,
    },
    error: "",
  }),
  persist: () => "",
};

const settings: DesktopSettings = {
  inputScheme: "quanpin",
  jianpinEnabled: true,
  fuzzyMask: 0,
  pageSize: 8,
  learningPaused: true,
  candidateOrientation: host.params.vertical === true ? "vertical" : "horizontal",
  candidateHorizontalWidth: typeof host.params.width === "number" ? host.params.width : 398,
  showPinyinInCandidates: true,
};

const ready = signal(false);
mount(() => (
  <View>
    <CandidateTextMeasurement />
    <If when={ready()}><Workbench host={fakeHost} settings={settings} /></If>
  </View>
));
setTimeout(() => ready.set(true), 0);
