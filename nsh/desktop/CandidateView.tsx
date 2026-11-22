import { computed, effect, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { CANDIDATE_CELL_RESERVED_WIDTH, HORIZONTAL_CELL_SPACING, layoutCandidates } from "./candidate/candidate-layout";
import { activeTheme, candidateMetrics } from "./theme";
import { measureCandidateText } from "./native";
import type { AiWord, DesktopSettings, DesktopSnapshot } from "./native";

export function CandidateView(props: {
  snapshot: DesktopSnapshot;
  settings: DesktopSettings;
  onSelect: (index: number) => void;
  onPage: (delta: number) => void;
  aiWords?: AiWord[];
  aiPromoted?: boolean;
  onSelectAi?: (token: string, generation: number) => void;
  onFirstRow?: (generation: number, count: number) => void;
}) {
  const theme = computed(activeTheme);
  const expanded = signal(false);
  const baseItems = computed(() => props.snapshot.candidates.map((candidate, offset) => ({
    absoluteIndex: props.snapshot.windowStart + offset,
    measuredWidth: measureCandidateText(candidate.text),
    highlighted: props.snapshot.windowStart + offset === props.snapshot.highlight,
  })));
  const options = () => ({
    orientation: props.settings.candidateOrientation === "vertical" ? "vertical" as const : "horizontal" as const,
    expanded: expanded(), panelWidth: props.settings.candidateHorizontalWidth,
  });
  const baseline = computed(() => layoutCandidates({ ...options(), items: baseItems() }));
  const words = () => props.snapshot.windowStart === 0
    ? (props.aiWords ?? []).filter((word) => word.generation === props.snapshot.generation).slice(0, 2) : [];
  const aiWord = (index: number) => index < 0 ? words()[-index - 1] : undefined;
  const layout = computed(() => {
    const ai = words().map((word, index) => ({ absoluteIndex: -index - 1,
      measuredWidth: Math.min(96, measureCandidateText(word.text)), highlighted: false }));
    if (!ai.length || !baseItems().length) return baseline();
    if (options().orientation === "vertical") {
      // AI gets its own native-token cells; every displaced L1 remains in order.
      const prefix = Math.max(1, props.snapshot.candidates.length - ai.length);
      const items = [...baseItems().slice(0, prefix), ...ai, ...baseItems().slice(prefix)];
      const maxTextWidth = baseline().panelWidth - candidateMetrics.contentInsets.left - candidateMetrics.contentInsets.right - CANDIDATE_CELL_RESERVED_WIDTH;
      // Native pages contain at most eight L1 entries. Include the two AI cells
      // without the baseline layout's nine-row cap hiding a displaced L1 entry.
      return { panelWidth: baseline().panelWidth, rows: items.map((item, itemIndex) => ({
        cells: [{ itemIndex, absoluteIndex: item.absoluteIndex, availableTextWidth: Math.min(item.measuredWidth, maxTextWidth) }],
      })) };
    }
    const budget = baseline().panelWidth - candidateMetrics.contentInsets.left - candidateMetrics.contentInsets.right
      - ai.reduce((width, item) => width + item.measuredWidth + CANDIDATE_CELL_RESERVED_WIDTH + HORIZONTAL_CELL_SPACING, 0);
    // Reserve measured AI tail cells, truncating only display text, never the
    // underlying native value or ordinal/index. Original L1 order stays intact.
    const first = { ...baseItems()[0], measuredWidth: Math.max(0, Math.min(baseItems()[0].measuredWidth, budget - CANDIDATE_CELL_RESERVED_WIDTH)) };
    const prefix = [first];
    let occupied = first.measuredWidth + CANDIDATE_CELL_RESERVED_WIDTH;
    for (const item of baseItems().slice(1, Math.max(1, (baseline().rows[0]?.cells.length ?? 1) - ai.length))) {
      const width = item.measuredWidth + CANDIDATE_CELL_RESERVED_WIDTH + HORIZONTAL_CELL_SPACING;
      if (occupied + width > budget) break;
      prefix.push(item); occupied += width;
    }
    return layoutCandidates({ ...options(), items: [...prefix, ...ai, ...baseItems().slice(prefix.length)] });
  });
  effect(() => {
    if (props.snapshot.windowStart === 0) props.onFirstRow?.(props.snapshot.generation, options().orientation === "vertical" ? baseItems().length : baseline().rows[0]?.cells.length ?? 0);
  });
  return (
    <If when={props.snapshot.candidates.length > 0}>
      <View style={{ width: layout().panelWidth, height: 40 + layout().rows.length * candidateMetrics.rowHeight,
        flexDirection: "column", paddingTop: candidateMetrics.contentInsets.top, paddingBottom: candidateMetrics.contentInsets.bottom,
        paddingLeft: candidateMetrics.contentInsets.left, paddingRight: candidateMetrics.contentInsets.right,
        borderRadius: candidateMetrics.cornerRadius, backgroundColor: theme().panelBackground, gap: 2 }}>
        <View style={{ flexDirection: "row", gap: 4 }}>
          <Button onPress={() => props.onPage(-1)}><Text>上一页</Text></Button>
          <Button onPress={() => props.onPage(1)}><Text>下一页</Text></Button>
          <Button onPress={() => expanded.update((value) => !value)}><Text>{expanded() ? "收起" : "展开"}</Text></Button>
        </View>
        <Each of={layout().rows} key="index">{(row) => (
          <View style={{ flexDirection: "row", gap: 4, minHeight: candidateMetrics.rowHeight }}>
            <Each of={row().cells} key={(cell) => cell.absoluteIndex}>{(cell) => (
              <Button accessibilityLabel={aiWord(cell().absoluteIndex) ? `AI 候选 ${aiWord(cell().absoluteIndex)?.text}` : undefined}
                onPress={() => {
                  const word = aiWord(cell().absoluteIndex);
                  if (word) { props.onSelectAi?.(word.token, word.generation); return; }
                  props.onSelect(cell().absoluteIndex);
                }} style={{ minHeight: candidateMetrics.rowHeight, borderRadius: candidateMetrics.pillHeight / 2,
                  backgroundColor: cell().absoluteIndex === props.snapshot.highlight ? theme().selectionBackground : theme().panelBackground,
                  paddingLeft: 6, paddingRight: 6 }}>
                <View style={{ flexDirection: "row", alignItems: "center", gap: 4 }}>
                  <Text style={{ fontSize: candidateMetrics.numberFontSize, color: theme().candidateSecondaryText }}>
                    {cell().absoluteIndex < 0 ? "✦" : cell().absoluteIndex - props.snapshot.windowStart + 1}
                  </Text>
                  <Text style={{ numberOfLines: 1, maxWidth: cell().availableTextWidth, fontSize: candidateMetrics.candidateFontSize,
                    color: cell().absoluteIndex === props.snapshot.highlight ? theme().selectionText : theme().candidateText }}>
                    {props.aiPromoted && cell().absoluteIndex === 0 ? "✦ " : ""}{aiWord(cell().absoluteIndex)?.text ?? props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart]?.text ?? ""}
                  </Text>
                </View>
              </Button>
            )}</Each>
          </View>
        )}</Each>
      </View>
    </If>
  );
}
