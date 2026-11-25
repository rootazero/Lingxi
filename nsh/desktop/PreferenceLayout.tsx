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
