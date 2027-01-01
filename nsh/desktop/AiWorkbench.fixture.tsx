// Real native host, isolated under the ignored test tree; no transport or ABI doubles.
import { host, mount, signal, View } from "nsh";
import { CandidateTextMeasurement, DesktopHost, developmentDictionaryPaths } from "./native";
import type { PreferencesLocation } from "./native";
import { Button } from "nsh/base";
import { Text } from "nsh";
import { Workbench } from "./Workbench";
const paths = developmentDictionaryPaths();
const id = `ai-component-${Date.now()}-${Math.floor(Math.random() * 1e9)}`;
const directory = `${paths.appPath}/.nsh/test-data/${id}`;
console.log(`DesktopFixture=${id}`);
function createNative() { return new DesktopHost({
  inputModeSwitchKey: "shift", chinesePunctuationMode: "fullwidth", englishPunctuationMode: "halfwidth",
  smartPunctuationEnabled: true, inputScheme: "quanpin", jianpinEnabled: true, fuzzyMask: 0,
  pageSize: 8, selectionThreshold: 1, learningPaused: host.params.verifiedHistory !== true, englishCandidatesEnabled: false,
  workbenchHistory: host.params.verifiedHistory === true ? { enabled: true, ttlDays: 30, maxRecords: 1000, maxMib: 10 } : null,
  emojiCandidatesEnabled: false, candidateOrientation: "horizontal", candidateHorizontalWidth: 398,
  showPinyinInCandidates: false,
}, paths.basePath, paths.domainPath, `${directory}/learning`,
  host.params.saveFailure ? `${directory}/invalid/..` : `${directory}/config.json`); }
const native = signal<DesktopHost | null>(null);
// Exercise the production path policy but never supply the application shell action.
const checkedLocation = signal("");
function checkLocation(target: PreferencesLocation) {
  checkedLocation.set("");
  const result = native()!.resolvePreferencesLocation(target);
  if (result.error) return { opened: false, error: result.error };
  const expected = target === "file" ? `${directory}/config.json` : directory;
  if (result.path.replaceAll("\\", "/") !== expected.replaceAll("\\", "/")) {
    throw new Error("设置位置与隔离宿主目标不一致");
  }
  checkedLocation.set(`已核对隔离目标：${target}`);
  return undefined;
}
mount(() => <View style={{ flex: 1 }}>
  <If when={checkedLocation()}><Text>{checkedLocation()}</Text></If>
  <CandidateTextMeasurement />
  <If when={!native()}><Button accessibilityLabel="加载真实原生宿主" onPress={() => native.set(createNative())}><Text>加载真实原生宿主</Text></Button></If>
  <If when={native()}><Workbench onOpenLocation={checkLocation} host={native()!} settings={native()!.settings().settings} initialPreviewOpen={false} /></If>
</View>);
