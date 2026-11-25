import { computed, effect, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { CANDIDATE_CELL_RESERVED_WIDTH, HORIZONTAL_CELL_SPACING, layoutCandidates } from "./candidate/candidate-layout";
import { activeTheme, candidateMetrics } from "./theme";
import { measureCandidateText } from "./native";
import type { AiWord, DesktopSettings, DesktopSnapshot } from "./native";

export function CandidateView(props: {
  snapshot: DesktopSnapshot;
  settings: DesktopSettings;
  preeditText: string;
  onSelect: (index: number) => void;
  onPage: (delta: number) => void;
  aiWords?: AiWord[];
  aiPromoted?: boolean;
  onSelectAi?: (token: string, generation: number) => void;
  onFirstRow?: (generation: number, count: number) => void;
}) {
  const theme = computed(activeTheme);
  const expanded = signal(false);
  effect(() => { props.snapshot.generation; expanded.set(false); });
  const horizontal = () => props.settings.candidateOrientation !== "vertical";
  const options = () => ({
    orientation: horizontal() ? "horizontal" as const : "vertical" as const,
    panelWidth: props.settings.candidateHorizontalWidth,
    firstRowTrailingWidth: candidateMetrics.tailControlWidth,
  });
  const candidateLabel = (candidate?: DesktopSnapshot["candidates"][number]) => {
    if (!candidate) return "";
    return candidate.auxiliaryAnnotation
      ? `${candidate.text} · ${candidate.auxiliaryAnnotation}`
      : candidate.text;
  };
  const baseItems = computed(() => props.snapshot.candidates.map((candidate, offset) => ({
    absoluteIndex: props.snapshot.windowStart + offset,
    measuredWidth: measureCandidateText(candidateLabel(candidate)),
    highlighted: props.snapshot.windowStart + offset === props.snapshot.highlight,
  })));
  // The native L2 slot baseline never includes AI text or local expansion state.
  const baseline = computed(() => layoutCandidates({ ...options(), expanded: false, items: baseItems() }));
  const contentWidth = () => baseline().panelWidth - candidateMetrics.contentInsets.left - candidateMetrics.contentInsets.right;
  const words = () => props.snapshot.windowStart === 0
    ? (props.aiWords ?? []).filter(word => word.generation === props.snapshot.generation).slice(0, 2) : [];
  const aiWord = (index: number) => index < 0 ? words()[-index - 1] : undefined;
  const layout = computed(() => {
    const ai = words().map((word, index) => ({ absoluteIndex: -index - 1,
      measuredWidth: Math.min(96, measureCandidateText(word.text)), highlighted: false }));
    const originals = baseItems().map((item, offset) => ({ ...item,
      // Two cells per subsequent row keep all eight originals reachable within
      // the five-row expansion, even when every native candidate is very long.
      measuredWidth: expanded() && horizontal() && offset > 0
        ? Math.min(item.measuredWidth, (contentWidth() - HORIZONTAL_CELL_SPACING) / 2 - CANDIDATE_CELL_RESERVED_WIDTH)
        : item.measuredWidth,
    }));
    if (!ai.length || !originals.length) return layoutCandidates({ ...options(), expanded: expanded(), items: originals });
    if (!horizontal()) {
      const prefix = Math.max(1, originals.length - ai.length);
      const items = [...originals.slice(0, prefix), ...ai, ...originals.slice(prefix)];
      // Vertical native pages have up to eight L1 entries. Do not let the
      // ordinary nine-row cap hide a displaced original after adding two AI.
      return { panelWidth: baseline().panelWidth, rows: items.map((item, itemIndex) => ({
        cells: [{ itemIndex, absoluteIndex: item.absoluteIndex,
          availableTextWidth: Math.min(item.measuredWidth, contentWidth() - CANDIDATE_CELL_RESERVED_WIDTH) }],
      })) };
    }
    const prefixCount = Math.max(1, (baseline().rows[0]?.cells.length ?? 1) - ai.length);
    const count = prefixCount + ai.length;
    const textBudget = contentWidth() - candidateMetrics.tailControlWidth
      - count * CANDIDATE_CELL_RESERVED_WIDTH - (count - 1) * HORIZONTAL_CELL_SPACING;
    // Budget all first-row cells together; two long AI values cannot squeeze
    // the first original off the row. Only presentation widths are truncated.
    const firstRow = [...originals.slice(0, prefixCount), ...ai].map(item => ({ ...item,
      measuredWidth: Math.min(item.measuredWidth, Math.max(0, textBudget / count)),
    }));
    return layoutCandidates({ ...options(), expanded: expanded(), items: [...firstRow, ...originals.slice(prefixCount)] });
  });
  const canExpand = () => horizontal() && (expanded()
    || layout().rows.reduce((count, row) => count + row.cells.length, 0) < baseItems().length + words().length);
  effect(() => {
    if (props.snapshot.windowStart === 0) props.onFirstRow?.(props.snapshot.generation,
      horizontal() ? baseline().rows[0]?.cells.length ?? 0 : baseItems().length);
  });
  const selected = (index: number) => index === props.snapshot.highlight;
  const controlStyle = () => ({ width: 24, height: 24, padding: 0, borderRadius: candidateMetrics.cellCornerRadius,
    backgroundColor: theme().panelBackground });
  return <If when={props.snapshot.candidates.length > 0}>
    <View testID="candidate-surface" style={{ width: layout().panelWidth, flexDirection: "column",
      paddingTop: candidateMetrics.contentInsets.top, paddingBottom: candidateMetrics.contentInsets.bottom,
      paddingLeft: candidateMetrics.contentInsets.left, paddingRight: candidateMetrics.contentInsets.right,
      borderRadius: candidateMetrics.cornerRadius, backgroundColor: theme().panelBackground, gap: 2 }}>
      <View style={{ flexDirection: "row", alignItems: "center", minHeight: 26, gap: 4 }}>
        <If when={(props.settings.showPinyinInCandidates || props.snapshot.auxiliaryActive) && props.preeditText.length > 0}>
          <View style={{ flex: 1, minWidth: 0, borderBottomWidth: 1, borderBottomColor: theme().candidateSecondaryText }}>
            <Text style={{ numberOfLines: 1, fontSize: 13, color: theme().candidateText }}>{props.preeditText}</Text>
          </View>
        </If>
        <Button accessibilityLabel="上一页" disabled={props.snapshot.windowStart <= 0} onPress={() => props.onPage(-1)}
          style={controlStyle()} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
          <Text style={{ color: theme().pageControlText }}>‹</Text>
        </Button>
        <Button accessibilityLabel="下一页" disabled={!props.snapshot.hasMore} onPress={() => props.onPage(1)}
          style={controlStyle()} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
          <Text style={{ color: theme().pageControlText }}>›</Text>
        </Button>
      </View>
      <Each of={layout().rows} key="index">{(row, rowIndex) =>
        <View style={{ flexDirection: "row", alignItems: "center", gap: HORIZONTAL_CELL_SPACING, minHeight: candidateMetrics.rowHeight }}>
          <Each of={row().cells} key={cell => cell.absoluteIndex}>{cell =>
            <Button accessibilityLabel={aiWord(cell().absoluteIndex) ? `AI 候选 ${aiWord(cell().absoluteIndex)?.text}`
                : `候选 ${cell().absoluteIndex - props.snapshot.windowStart + 1} ${candidateLabel(props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart])}`}
              selected={selected(cell().absoluteIndex)}
              onPress={() => {
                const word = aiWord(cell().absoluteIndex);
                if (word) { props.onSelectAi?.(word.token, word.generation); return; }
                props.onSelect(cell().absoluteIndex);
              }} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
              style={{ width: cell().availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH, minHeight: candidateMetrics.rowHeight,
                borderRadius: candidateMetrics.cellCornerRadius, paddingLeft: 6, paddingRight: 6,
                backgroundColor: selected(cell().absoluteIndex) ? theme().selectionBackground : theme().panelBackground }}>
              <View style={{ flexDirection: "row", alignItems: "center", gap: 4 }}>
                <Text style={{ width: 10, fontSize: candidateMetrics.numberFontSize,
                  color: selected(cell().absoluteIndex) ? theme().selectionText : theme().candidateSecondaryText }}>
                  {cell().absoluteIndex < 0 ? "✦" : cell().absoluteIndex - props.snapshot.windowStart + 1}
                </Text>
                <Text style={{ numberOfLines: 1, maxWidth: cell().availableTextWidth, fontSize: candidateMetrics.candidateFontSize,
                  color: selected(cell().absoluteIndex) ? theme().selectionText : theme().candidateText }}>
                  {props.aiPromoted && cell().absoluteIndex === 0 ? "✦ " : ""}{aiWord(cell().absoluteIndex)?.text ?? candidateLabel(props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart])}
                </Text>
              </View>
            </Button>
          }</Each>
          <If when={rowIndex() === 0 && canExpand()}>
            <View role="button" accessibilityLabel={expanded() ? "收起候选" : "展开更多候选"} accessibilityState={{ expanded: expanded() }}
              captureKeys={["Enter", "Space"]} onKeyDown={event => {
                if (!event.repeat && (event.key === "Enter" || event.key === " ")) expanded.update(value => !value);
              }} onAccessibilityAction={event => { if (event.actionName === "activate") expanded.update(value => !value); }}
              style={{ ...controlStyle(), marginLeft: "auto", alignItems: "center", justifyContent: "center" }}
              focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
              onPress={() => expanded.update(value => !value)}><Text style={{ color: theme().pageControlText }}>{expanded() ? "⌃" : "⌄"}</Text></View>
          </If>
        </View>
      }</Each>
    </View>
  </If>;
}
