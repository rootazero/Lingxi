import { Switch } from "nsh/base";
import { Text, View } from "nsh";
import type { JSX } from "nsh";
import { activeTheme } from "./theme";

export const preferenceLayout = {
  sidebarWidth: 200,
  navigationRowHeight: 30,
  pagePadding: 20,
  pageWidth: 520,
  pageTitleSize: 15,
  sectionTitleSize: 13,
  sectionGap: 16,
  labelWidth: 110,
  columnGap: 10,
  rowHeight: 24,
  rowGap: 8,
} as const;

export function PreferenceFormRow(props: { label: string; children: JSX.Element }) {
  return (
    <View style={{ flexDirection: "row", alignItems: "center", minHeight: preferenceLayout.rowHeight, gap: preferenceLayout.columnGap }}>
      <Text style={{ width: preferenceLayout.labelWidth, flexShrink: 0, textAlign: "right", fontSize: 13, color: activeTheme().settingsSecondaryText }}>
        {props.label}
      </Text>
      <View style={{ flex: 1, minWidth: 0 }}>{props.children}</View>
    </View>
  );
}

export function PreferenceSection(props: { title: string; children: JSX.Element }) {
  return (
    <View style={{ flexDirection: "column", gap: preferenceLayout.rowGap }}>
      <Text style={{ fontSize: preferenceLayout.sectionTitleSize, fontWeight: "bold", color: activeTheme().settingsText }}>
        {props.title}
      </Text>
      {props.children}
    </View>
  );
}

export function SettingsSwitch(field: { checked: boolean; accessibilityLabel: string; onChange: (event: { checked: boolean }) => void; children?: JSX.Element }) {
  return <Switch checked={field.checked} accessibilityLabel={field.accessibilityLabel} onChange={field.onChange}
    style={{ flexDirection: "row", alignItems: "center", gap: preferenceLayout.columnGap, minHeight: preferenceLayout.rowHeight }}
    focusStyle={{ borderWidth: 2, borderColor: activeTheme().focusRing }}
    trackStyle={{ width: 36, height: 20, padding: 2, borderRadius: 10, flexShrink: 0, backgroundColor: field.checked ? activeTheme().controlOnBackground : activeTheme().controlOffBackground }}
    thumbStyle={{ width: 16, height: 16, borderRadius: 8, backgroundColor: activeTheme().controlThumb, transform: [{ translateX: field.checked ? 16 : 0 }] }}
  >{field.children}</Switch>;
}

export function preferenceButtonStyle() {
  return { alignSelf: "flex-start" as const, minHeight: preferenceLayout.rowHeight, justifyContent: "center" as const, paddingHorizontal: 8,
    borderWidth: 1, borderColor: activeTheme().controlBorder, borderRadius: 4 };
}
