import { signal, Text, View } from "nsh";
import type { JSX } from "nsh";
import { Button } from "nsh/base";
import { PreferenceFormRow, PreferenceSection, preferenceLayout } from "./PreferenceLayout";
import { activeTheme } from "./theme";
import type { AuxiliaryImportOptions, DictionaryLibrarySnapshot } from "./native";
import type { DictionaryResourceAction, DictionaryUpdateState, OptionalResource } from "./dictionaryUpdates";

/** The table the app suggests first; downloading it is still the user's choice. */
const STROKES_RESOURCE_ID = "builtin-strokes";
const releasedLibraryId = (resourceId: string) => `released-auxiliary-${resourceId}`;

type ResourceCommands = {
  onResource: (action: DictionaryResourceAction, id: string) => void;
  onLicense: (id: string) => string;
};
type Row = {
  key: string;
  name: string;
  summary: string;
  source: string;
  message: string;
  /** Present for auxiliary tables, of which one at most is selected. */
  choice: { id: string; selected: boolean; selectable: boolean } | null;
  resourceId: string | null;
  download: "下载" | "重试" | "取消下载" | null;
  importedId: string | null;
  removable: boolean;
  /** An enabled extension that cannot be used, which the dictionary list has no switch for. */
  disableId?: string;
};

function size(bytes: number) {
  return bytes < 1048576 ? `${(bytes / 1024).toFixed(1)} KB` : `${(bytes / 1048576).toFixed(1)} MB`;
}
function summary(origin: string, recordCount: number | null, byteLength: number, status: string) {
  const count = recordCount === null ? [] : [`${String(recordCount).replace(/\B(?=(\d{3})+(?!\d))/g, ",")} 条`];
  return [origin, ...count, size(byteLength), status].join(" · ");
}
function resourceStatus(resource: OptionalResource, installed: string) {
  if (resource.phase === "notDownloaded") return "未下载";
  if (resource.phase === "queued") return "等待下载";
  if (resource.phase === "downloading") return `下载中 ${size(resource.downloadedBytes)} / ${size(resource.byteLength)}`;
  return resource.phase === "installed" ? installed : "不可用";
}
function downloadLabel(resource: OptionalResource): Row["download"] {
  if (resource.unavailableReason) return null;
  if (resource.phase === "queued" || resource.phase === "downloading") return "取消下载";
  if (resource.phase === "failed") return "重试";
  return resource.phase === "notDownloaded" ? "下载" : null;
}
/** Nothing is removed while a download of it is waiting or running. */
const removable = (resource: OptionalResource) =>
  resource.removable && resource.phase !== "queued" && resource.phase !== "downloading";

function auxiliaryRows(library: DictionaryLibrarySnapshot, updates: DictionaryUpdateState | null): Row[] {
  const entries = library.entries.filter((entry) => entry.role === "auxiliary");
  const selectedId = library.selectedAuxiliaryId ?? null;
  const released = (updates?.optionalResources ?? []).filter((resource) => resource.kind === "auxiliary");
  const rows: Row[] = released.map((resource) => {
    const id = releasedLibraryId(resource.id);
    const entry = entries.find((item) => item.id === id);
    const selected = selectedId === id;
    const installed = selected && library.effectiveAuxiliaryId === id ? "使用中"
      : entry?.available ? (selected ? "不可用" : "可用") : "已下载，输入结束后可选";
    return {
      key: id, name: resource.name,
      summary: summary("官方", resource.recordCount, resource.byteLength, resourceStatus(resource, installed)),
      source: resource.source ?? "",
      message: resource.unavailableReason ?? resource.message ?? (selected ? library.auxiliaryError : entry?.error) ?? "",
      choice: { id, selected, selectable: Boolean(entry?.available) },
      resourceId: resource.id, download: downloadLabel(resource), importedId: null, removable: removable(resource),
    };
  });
  for (const entry of entries) {
    if (rows.some((row) => row.key === entry.id)) continue;
    const selected = selectedId === entry.id;
    const status = selected && library.effectiveAuxiliaryId === entry.id ? "使用中" : entry.available ? "可用" : "不可用";
    rows.push({
      key: entry.id, name: entry.displayName,
      summary: summary(entry.bundled ? "官方" : "用户导入", entry.entryCount, entry.byteLength, status),
      source: "", message: (selected ? library.auxiliaryError : null) ?? entry.error ?? "",
      choice: { id: entry.id, selected, selectable: entry.available },
      resourceId: null, download: null, importedId: entry.bundled ? null : entry.id, removable: !entry.bundled,
    });
  }
  // A selection nothing lists any more is kept and shown, not silently replaced.
  if (selectedId && !rows.some((row) => row.key === selectedId)) {
    rows.push({
      key: selectedId, name: "已选辅助码表", summary: "不可用", source: "", message: library.auxiliaryError ?? "",
      choice: { id: selectedId, selected: true, selectable: false },
      resourceId: null, download: null, importedId: null, removable: false,
    });
  }
  return rows;
}

function extensionRows(library: DictionaryLibrarySnapshot, updates: DictionaryUpdateState | null): Row[] {
  const errors = library.extensionErrors ?? [];
  const rows: Row[] = (updates?.optionalResources ?? []).filter((resource) => resource.kind === "extension").map((resource) => {
    const id = `released-extension-${resource.id}`;
    const error = errors.find((item) => item.id === id);
    const installed = library.enabledExtensionIds.includes(id) ? "使用中" : error ? "不可用"
      : library.entries.some((entry) => entry.id === id && entry.available) ? "已下载，可在上方列表启用" : "已下载，输入结束后可启用";
    return {
      key: id, name: resource.name,
      summary: summary("官方", null, resource.byteLength, resourceStatus(resource, installed)),
      source: "", message: resource.message ?? error?.message ?? "", choice: null,
      resourceId: resource.id, download: downloadLabel(resource), importedId: null, removable: removable(resource),
      disableId: error?.id,
    };
  });
  for (const { id, message } of errors) {
    if (rows.some((row) => row.key === id)) continue;
    rows.push({
      key: id, name: id.replace("released-extension-", ""), summary: "不可用", source: "", message, choice: null,
      resourceId: null, download: null, importedId: null, removable: false, disableId: id,
    });
  }
  return rows;
}

function textStyle() {
  return { fontSize: 13, color: activeTheme().settingsText };
}
function secondaryStyle() {
  return { fontSize: 13, color: activeTheme().settingsSecondaryText };
}
function Action(props: { label: string; name: string; selected?: boolean; disabled?: boolean; onPress: () => void }) {
  return (
    <Button accessibilityLabel={props.name} selected={props.selected ?? false} disabled={props.disabled ?? false}
      style={{ minHeight: preferenceLayout.rowHeight, paddingHorizontal: 8, borderWidth: 1, borderColor: activeTheme().controlBorder, borderRadius: 4 }}
      focusStyle={{ borderColor: activeTheme().focusRing, borderWidth: 2 }}
      selectedStyle={{ backgroundColor: activeTheme().selectionBackground, borderColor: activeTheme().selectionBackground }}
      onPress={props.onPress}>
      <Text style={{ fontSize: 13, color: props.selected ? activeTheme().selectionText : activeTheme().settingsText }}>{props.label}</Text>
    </Button>
  );
}

function ResourceRows(props: ResourceCommands & {
  rows: Row[];
  onSelect?: (id: string) => void;
  onRemoveImported?: (id: string) => void;
  onDisable?: (id: string) => void;
  onBeforeAction?: () => void;
}): JSX.Element {
  // A confirmation expires as soon as the row it was asked about changes.
  const confirming = signal<string | null>(null);
  const license = signal<{ key: string; text: string } | null>(null);
  const confirmKey = (row: Row) => JSON.stringify([row.key, row.summary, row.choice?.selected]);
  return (
    <Each of={props.rows} key={(row) => row.key}>{(row) => (
      <View style={{ flexDirection: "column", gap: 4 }}>
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6, alignItems: "center" }}>
          <If when={row().choice !== null}>
            <Action label={row().choice?.selected ? "●" : "○"} name={`选择辅助词库 ${row().name}`}
              selected={row().choice?.selected} disabled={!row().choice?.selectable}
              onPress={() => {
                if (!row().choice?.selectable) return;
                props.onBeforeAction?.();
                props.onSelect?.(row().choice!.id);
              }} />
          </If>
          <Text style={textStyle()}>{row().name} · {row().summary}</Text>
          <If when={row().download !== null}>
            <Action label={row().download ?? ""} name={`${row().download} ${row().name}`} onPress={() => {
              const { download, resourceId } = row();
              if (!download || !resourceId) return;
              props.onBeforeAction?.();
              props.onResource(download === "取消下载" ? "cancel" : "download", resourceId);
            }} />
          </If>
          <If when={row().disableId !== undefined}>
            <Action label="停用" name={`停用 ${row().name}`} onPress={() => {
              const id = row().disableId;
              if (id) props.onDisable?.(id);
            }} />
          </If>
          <If when={row().resourceId !== null}>
            <Action label="许可证" name={`查看许可证 ${row().name}`} onPress={() => {
              const id = row().resourceId!;
              license.set(license()?.key === row().key ? null : { key: row().key, text: props.onLicense(id) });
            }} />
          </If>
          <If when={row().removable}>
            <Action label="删除" name={`删除 ${row().name}`} onPress={() => {
              props.onBeforeAction?.();
              confirming.set(confirmKey(row()));
            }} />
          </If>
        </View>
        <If when={row().source !== ""}><Text style={secondaryStyle()}>出处：{row().source}</Text></If>
        <If when={row().message !== ""}><Text style={secondaryStyle()}>{row().message}</Text></If>
        <If when={row().removable && confirming() === confirmKey(row())}>
          <View style={{ flexDirection: "row", gap: 6 }}>
            <Action label="确认删除" name={`确认删除 ${row().name}`} onPress={() => {
              if (confirming() !== confirmKey(row())) return;
              confirming.set(null);
              const { resourceId, importedId } = row();
              if (resourceId) props.onResource("remove", resourceId);
              else if (importedId) props.onRemoveImported?.(importedId);
            }} />
            <Action label="取消" name={`取消删除 ${row().name}`} onPress={() => confirming.set(null)} />
          </View>
        </If>
        <If when={license()?.key === row().key}><Text style={secondaryStyle()}>{license()?.text ?? ""}</Text></If>
      </View>
    )}</Each>
  );
}

export function AuxiliaryDictionariesView(props: ResourceCommands & {
  library: DictionaryLibrarySnapshot;
  updates: DictionaryUpdateState | null;
  onSelect: (id: string) => void;
  onRemoveImported?: (id: string) => void;
  onImport?: (options: AuxiliaryImportOptions) => void;
  onBeforeAction?: () => void;
}) {
  const rule = signal<AuxiliaryImportOptions["rule"]>("none");
  const rules = [["none", "无"], ["firstLast", "首尾码"], ["stroke", "笔画"]] as const;
  return (
    <PreferenceSection title="辅助词库">
      <View style={{ flexDirection: "row" }}>
        <Action label="不使用" name="不使用辅助词库" selected={!props.library.selectedAuxiliaryId} onPress={() => {
          props.onBeforeAction?.();
          props.onSelect("");
        }} />
      </View>
      <If when={props.updates?.resourcesPending === true}><Text style={secondaryStyle()}>正在读取…</Text></If>
      <ResourceRows rows={auxiliaryRows(props.library, props.updates)} onSelect={props.onSelect}
        onRemoveImported={props.onRemoveImported} onResource={props.onResource} onLicense={props.onLicense}
        onBeforeAction={props.onBeforeAction} />
      <PreferenceFormRow label="组词规则">
        <View style={{ flexDirection: "row", flexWrap: "wrap", gap: 6 }}>
          {rules.map(([value, label]) => <Action label={label} name={`辅助码组词规则：${label}`} selected={rule() === value}
            onPress={() => { props.onBeforeAction?.(); rule.set(value); }} />)}
        </View>
      </PreferenceFormRow>
      <View style={{ flexDirection: "row" }}>
        <Action label="导入辅助词库" name="导入辅助词库" onPress={() => {
          props.onBeforeAction?.();
          props.onImport?.({ rule: rule() });
        }} />
      </View>
      <Text style={secondaryStyle()}>辅助词库只允许一个生效，下载不会改变选择。没有明确再分发授权的自然码、小鹤等数据，请自行导入。</Text>
    </PreferenceSection>
  );
}

export function OptionalExtensionsView(props: ResourceCommands & {
  library: DictionaryLibrarySnapshot;
  updates: DictionaryUpdateState | null;
  onDisable: (id: string) => void;
}) {
  const rows = () => extensionRows(props.library, props.updates);
  return (
    <If when={props.updates?.resourcesPending === true || rows().length > 0}>
      <PreferenceSection title="可选扩展词库">
        <If when={props.updates?.resourcesPending === true}><Text style={secondaryStyle()}>正在读取…</Text></If>
        <ResourceRows rows={rows()} onDisable={props.onDisable} onResource={props.onResource} onLicense={props.onLicense} />
      </PreferenceSection>
    </If>
  );
}

/** Offers the suggested table where auxiliary codes are switched on; nothing is fetched unasked. */
export function StrokeDownloadPrompt(props: {
  updates: DictionaryUpdateState | null;
  onResource: ResourceCommands["onResource"];
}) {
  const strokes = () => props.updates?.optionalResources.find((resource) => resource.id === STROKES_RESOURCE_ID);
  const label = () => {
    const resource = strokes();
    const action = resource ? downloadLabel(resource) : null;
    return action === "下载" || action === "重试" ? action : null;
  };
  return (
    <View style={{ flexDirection: "column", gap: 4 }}>
      <If when={strokes()?.phase === "queued" || strokes()?.phase === "downloading"}>
        <Text style={secondaryStyle()}>笔画码表正在下载…</Text>
      </If>
      <If when={strokes()?.message}><Text style={secondaryStyle()}>{strokes()?.message ?? ""}</Text></If>
      <If when={label() !== null}>
        <View style={{ flexDirection: "row" }}>
          <Action label={`${label()}笔画码表`} name={`${label()}笔画码表`}
            onPress={() => props.onResource("download", STROKES_RESOURCE_ID)} />
        </View>
      </If>
    </View>
  );
}
