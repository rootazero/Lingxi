import { computed, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { layoutCandidates } from "./candidate/candidate-layout";
import { activeTheme, candidateMetrics } from "./theme";
import { measureCandidateText } from "./native";
import type { DesktopSettings, DesktopSnapshot } from "./native";

export function CandidateView(props: {
  snapshot: DesktopSnapshot;
  settings: DesktopSettings;
  onSelect: (index: number) => void;
  onPage: (delta: number) => void;
}) {
  const theme = activeTheme();
  const expanded = signal(false);
  const layout = computed(() => {
    const pageStart = props.snapshot.windowStart;
    const visible = props.snapshot.candidates.slice(pageStart, pageStart + props.settings.pageSize);
    return layoutCandidates({
      orientation: props.settings.candidateOrientation === "vertical" ? "vertical" : "horizontal",
      expanded: expanded(),
      panelWidth: props.settings.candidateHorizontalWidth,
      items: visible.map((candidate, offset) => ({
        absoluteIndex: pageStart + offset,
        measuredWidth: measureCandidateText(candidate.text),
        highlighted: pageStart + offset === props.snapshot.highlight,
      })),
    });
  });

  return (
    <If when={props.snapshot.candidates.length > 0}>
      <View
        style={{
          width: layout().panelWidth,
          height: 40 + layout().rows.length * candidateMetrics.rowHeight,
          flexDirection: "column",
          paddingTop: candidateMetrics.contentInsets.top,
          paddingBottom: candidateMetrics.contentInsets.bottom,
          paddingLeft: candidateMetrics.contentInsets.left,
          paddingRight: candidateMetrics.contentInsets.right,
          borderRadius: candidateMetrics.cornerRadius,
          backgroundColor: theme.panelBackground,
          gap: 2,
        }}
      >
        <View style={{ flexDirection: "row", gap: 4 }}>
          <Button onPress={() => props.onPage(-1)}><Text>上一页</Text></Button>
          <Button onPress={() => props.onPage(1)}><Text>下一页</Text></Button>
          <Button onPress={() => expanded.update((value) => !value)}>
            <Text>{expanded() ? "收起" : "展开"}</Text>
          </Button>
        </View>
        <Each of={layout().rows} key="index">
          {(row) => (
            <View style={{ flexDirection: "row", gap: 4, minHeight: candidateMetrics.rowHeight }}>
              <Each of={row().cells} key={(cell) => cell.absoluteIndex}>
                {(cell) => (
                  <Button
                    onPress={() => props.onSelect(cell().absoluteIndex)}
                    style={{
                      minHeight: candidateMetrics.rowHeight,
                      borderRadius: candidateMetrics.pillHeight / 2,
                      backgroundColor: cell().absoluteIndex === props.snapshot.highlight
                        ? theme.selectionBackground
                        : theme.panelBackground,
                      paddingLeft: 6,
                      paddingRight: 6,
                    }}
                  >
                    <View style={{ flexDirection: "row", alignItems: "center", gap: 4 }}>
                      <Text style={{ fontSize: candidateMetrics.numberFontSize, color: theme.candidateSecondaryText }}>
                        {cell().absoluteIndex - props.snapshot.windowStart + 1}
                      </Text>
                      <Text style={{
                        fontSize: candidateMetrics.candidateFontSize,
                        color: cell().absoluteIndex === props.snapshot.highlight
                          ? theme.selectionText
                          : theme.candidateText,
                      }}>
                        {props.snapshot.candidates[cell().absoluteIndex]?.text ?? ""}
                      </Text>
                    </View>
                  </Button>
                )}
              </Each>
            </View>
          )}
        </Each>
      </View>
    </If>
  );
}
