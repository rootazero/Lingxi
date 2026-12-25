import { host, mount, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { AuxiliaryDictionariesView, OptionalExtensionsView, StrokeDownloadPrompt } from "./OptionalDictionariesView";
import { DictionaryUpdatesView } from "./DictionaryUpdatesView";
import { decodeDictionaryUpdate } from "./dictionaryUpdates";
import type { DictionaryLibrarySnapshot } from "./native";

const table = (id: string, name: string, phase: string, more: Record<string, unknown> = {}) => ({
  id, kind: "auxiliary", byteLength: 2048, phase, message: null, name, recordCount: 46102, source: `${name} 上游`,
  downloadedBytes: 0, unavailableReason: null, removable: phase === "installed", ...more,
});
const releasedEntry = (id: string, name: string) => ({
  id: `released-auxiliary-${id}`, role: "auxiliary" as const, displayName: name, path: `${id}.tsv`, byteLength: 1024,
  sha256: "sha", entryCount: 46102, keyCount: 1, auxiliaryOptions: { rule: "firstLast" as const }, bundled: true, available: true, error: null,
});
const selected = typeof host.params.selected === "string" ? host.params.selected : "released-auxiliary-moqi";
const moqiMissing = host.params.moqiMissing === true;
const pending = host.params.pending === true;
/** "downloaded", "enabled", "damaged" (still enabled) or "dropped" (enabled, no longer released). */
const extension = host.params.extension;
const extensionUsable = extension === "downloaded" || extension === "enabled";
const library: DictionaryLibrarySnapshot = {
  entries: [
    ...(moqiMissing ? [] : [releasedEntry("moqi", "墨奇辅助码")]),
    releasedEntry("wanxiang", "万象辅助码"),
    { ...releasedEntry("mine", "我的码表"), id: "auxiliary-mine", bundled: false, entryCount: 12 },
    ...(extensionUsable ? [{ ...releasedEntry("extra-words", "extra-words"), id: "released-extension-extra-words", role: "extension" as const }] : []),
  ],
  effectiveBaseId: "bundled-base", enabledExtensionIds: extension === "enabled" ? ["released-extension-extra-words"] : [],
  pendingEnabledExtensionIds: [], libraryError: null,
  extensionErrors: extension === "damaged" ? [{ id: "released-extension-extra-words", message: "扩展词库已损坏，请重新下载" }]
    : extension === "dropped" ? [{ id: "released-extension-old-words", message: "当前词库版本不提供此扩展词库" }] : [],
  selectedAuxiliaryId: selected || null,
  effectiveAuxiliaryId: moqiMissing && selected === "released-auxiliary-moqi" ? null : selected || null,
  auxiliaryError: moqiMissing && selected === "released-auxiliary-moqi" ? "辅助码表已损坏，请重新下载" : null,
};
const updateText = (dropped: string[]) => JSON.stringify({
  phase: "available", activeReleaseId: "2026.12.22.3", availableReleaseId: "2026.12.31.1", policy: { automaticChecks: true, automaticInstall: true },
  droppedResourceIds: pending ? [] : dropped,
  resourcesPending: pending,
  optionalResources: pending ? [] : [
    table("builtin-strokes", "笔画", "notDownloaded"),
    table("moqi", "墨奇辅助码", moqiMissing ? "failed" : "installed", moqiMissing ? { removable: true, message: "文件缺失或损坏，请重新下载" } : {}),
    table("wanxiang", "万象辅助码", "installed"),
    table("queued", "排队表", "queued"),
    table("never", "没下成表", "failed", { message: "网络连接失败，请检查网络后重试" }),
    table("leftover", "残留表", "notDownloaded", { removable: true }),
    table("running", "下载表", "downloading", { downloadedBytes: 1024 }),
    table("broken", "broken", "notDownloaded", { recordCount: null, source: null, unavailableReason: "码表说明缺失或无效，请更新词库或 App" }),
    { id: "extra-words", kind: "extension", byteLength: 3145728, phase: extensionUsable ? "installed" : extension === "damaged" ? "failed" : "notDownloaded", removable: extensionUsable, message: null, name: "extra-words", recordCount: null, source: null, downloadedBytes: 0, unavailableReason: null },
  ],
});
const updates = signal(decodeDictionaryUpdate(updateText(["moqi"])));
const resource = (action: string, id: string) => host.post("dictionaryResourceCommand", { action, id });
// Library actions go to the host object, not to a posted message, so they are listed on screen.
const libraryActions = signal<string[]>([]);
const record = (action: string) => libraryActions.set([...libraryActions(), action]);
const license = (id: string) => { host.post("dictionaryLicense", { id }); return `${id} 的许可证全文`; };

mount(() => (
  <View style={{ flexDirection: "column", gap: 8 }}>
    <DictionaryUpdatesView state={updates()} onCommand={(action) => host.post("dictionaryUpdateCommand", { action })}
      onInstall={(confirmedDropped) => host.post("dictionaryInstall", { confirmedDropped })} />
    <Button onPress={() => updates.set(decodeDictionaryUpdate(updateText(["moqi", "wanxiang"])))}><Text>改变丢表集合</Text></Button>
    <StrokeDownloadPrompt updates={updates()} onResource={resource} />
    <AuxiliaryDictionariesView library={library} updates={updates()}
      onSelect={(id) => record(`select:${id}`)}
      onRemoveImported={(id) => record(`remove:${id}`)}
      onImport={(options) => record(`import:${JSON.stringify(options)}`)}
      onResource={resource} onLicense={license} />
    <OptionalExtensionsView library={library} updates={updates()} onDisable={(id) => record(`disable:${id}`)} onResource={resource} onLicense={license} />
    <Text>actions: {libraryActions().join(" ")}</Text>
  </View>
));
