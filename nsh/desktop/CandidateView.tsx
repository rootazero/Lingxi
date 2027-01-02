import { computed, effect, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import {
  appendCandidateSupplements, CANDIDATE_CELL_RESERVED_WIDTH, HORIZONTAL_CELL_SPACING,
  layoutCandidates, MAX_HORIZONTAL_EXPANDED_ROWS,
} from "./candidate/candidate-layout";
import { activeTheme, candidateMetrics } from "./theme";
import { measureCandidateText } from "./native";
import type { AiWord, DesktopSettings, DesktopSnapshot } from "./native";

export function CandidateView(props: {
  snapshot: DesktopSnapshot;
  settings: DesktopSettings;
  preeditText: string;
  availablePanelWidth?: number;
  onSelect: (index: number) => void;
  onPage: (delta: number) => void;
  aiWords?: AiWord[];
  markedIndices?: number[];
  manualLookup?: boolean;
  highlightedAi?: AiWord | null;
  onNavigation?: (lastL1: number, supplements: AiWord[]) => void;
  onSelectAi?: (token: string, generation: number) => void;
  onFirstRow?: (generation: number, count: number) => void;
}) {
  const theme = computed(activeTheme);
  const expanded = signal(false);
  // Navigation may rebind a new snapshot object for the same composition.
  const generation = computed(() => props.snapshot.generation);
  effect(() => { generation(); expanded.set(false); });
  const horizontal = () => props.settings.candidateOrientation !== "vertical";
  const options = () => ({
    orientation: horizontal() ? "horizontal" as const : "vertical" as const,
    panelWidth: props.settings.candidateHorizontalWidth,
    availablePanelWidth: props.availablePanelWidth,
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
  const words = () => {
    if (props.snapshot.windowStart !== 0) return [];
    const count = baseItems().length;
    const clipped = horizontal() && (baseline().rows[0]?.cells.length ?? 0) < count;
    const available = props.snapshot.hasMore || clipped ? 0 : Math.max(0, props.settings.pageSize - count);
    const limit = props.manualLookup ? 2 : Math.min(2, available);
    return (props.aiWords ?? []).filter(word => word.generation === props.snapshot.generation).slice(0, limit);
  };
  const l1Layout = computed(() => {
    const layout = baseline();
    if (!expanded() || !horizontal() || !layout.rows.length) return layout;
    const count = layout.rows[0].cells.length;
    // Keep the measured first row intact. Later rows can shorten their labels
    // to keep up to eight originals reachable within the five-row expansion.
    const halfRowText = (contentWidth() - HORIZONTAL_CELL_SPACING) / 2 - CANDIDATE_CELL_RESERVED_WIDTH;
    const tail = layoutCandidates({ ...options(), firstRowTrailingWidth: 0, expanded: true,
      items: baseItems().slice(count).map(item => ({ ...item, measuredWidth: Math.min(item.measuredWidth, halfRowText) })),
    });
    return { ...layout, rows: [...layout.rows, ...tail.rows.slice(0, MAX_HORIZONTAL_EXPANDED_ROWS - 1)] };
  });
  const layout = computed(() => appendCandidateSupplements({
    baseline: l1Layout(),
    supplements: words().map((word, index) => ({ absoluteIndex: -index - 1, measuredWidth: measureCandidateText(word.text) })),
    orientation: options().orientation,
    expanded: expanded(),
    maxPanelWidth: props.availablePanelWidth ?? l1Layout().panelWidth,
    firstRowTrailingWidth: candidateMetrics.tailControlWidth,
  }));
  const displayedRows = computed(() => {
    const ai = words();
    const { rows, supplementRow } = layout();
    return (supplementRow ? [...rows, supplementRow] : rows).map(row => ({
      standaloneAi: row === supplementRow,
      cells: row.cells.map(cell => ({ ...cell, word: cell.absoluteIndex < 0 ? ai[-cell.absoluteIndex - 1] : undefined })),
    }));
  });
  const canExpand = () => horizontal() && (expanded() || (baseline().rows[0]?.cells.length ?? 0) < baseItems().length);
  effect(() => {
    if (props.snapshot.windowStart === 0) props.onFirstRow?.(props.snapshot.generation,
      horizontal() ? baseline().rows[0]?.cells.length ?? 0 : baseItems().length);
  });
  const visibleSupplements = computed(() => displayedRows().flatMap(row => row.cells.flatMap(cell => cell.word ? [cell.word] : [])));
  effect(() => {
    const last = l1Layout().rows.at(-1)?.cells.at(-1)?.absoluteIndex ?? -1;
    props.onNavigation?.(last, visibleSupplements());
  });
  const isFocusedAi = (word: AiWord) => props.highlightedAi?.token === word.token
    && props.highlightedAi.generation === word.generation;
  const selected = (index: number, word?: AiWord) => word
    ? isFocusedAi(word) : index === props.snapshot.highlight && !visibleSupplements().some(isFocusedAi);
  const controlStyle = () => ({ width: 24, height: 24, padding: 0, borderRadius: candidateMetrics.cellCornerRadius,
    backgroundColor: theme().panelBackground });
  const matchesNothing = () => props.snapshot.candidates.length === 0
    && props.snapshot.auxiliaryActive === true && Boolean(props.snapshot.auxiliaryCode);
  return <><If when={matchesNothing()}>
    <View testID="candidate-notice" style={{ flexDirection: "column", gap: 2,
      paddingTop: candidateMetrics.contentInsets.top, paddingBottom: candidateMetrics.contentInsets.bottom,
      paddingLeft: candidateMetrics.contentInsets.left, paddingRight: candidateMetrics.contentInsets.right,
      borderRadius: candidateMetrics.cornerRadius, backgroundColor: theme().panelBackground }}>
      <Text style={{ numberOfLines: 1, fontSize: 13, color: theme().candidateText }}>{props.preeditText}</Text>
      <Text style={{ fontSize: 13, color: theme().candidateSecondaryText }}>无匹配候选</Text>
    </View>
  </If><If when={props.snapshot.candidates.length > 0 || words().length > 0}>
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
      <Each of={displayedRows()} key="index">{(row, rowIndex) =>
        <View testID={row().standaloneAi ? "candidate-supplements" : undefined}
          style={{ flexDirection: "row", alignItems: "center", gap: HORIZONTAL_CELL_SPACING, minHeight: candidateMetrics.rowHeight }}>
          <Each of={row().cells} key={cell => cell.word ? `ai:${cell.word.generation}:${cell.word.token}` : `l1:${cell.absoluteIndex}`}>{cell =>
            <Button accessibilityLabel={cell().word ? `AI 候选 ${cell().word?.text}`
                : `${props.markedIndices?.includes(cell().absoluteIndex) ? "AI 推荐 · " : ""}候选 ${cell().absoluteIndex - props.snapshot.windowStart + 1} ${candidateLabel(props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart])}`}
              selected={selected(cell().absoluteIndex, cell().word)}
              onPress={() => {
                const { absoluteIndex, word } = cell();
                if (absoluteIndex < 0) {
                  if (word && words().some(current => current.token === word.token && current.generation === word.generation)) {
                    props.onSelectAi?.(word.token, word.generation);
                  }
                } else {
                  props.onSelect(absoluteIndex);
                }
              }} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
              style={{ width: cell().availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH, minHeight: candidateMetrics.rowHeight,
                borderRadius: candidateMetrics.cellCornerRadius, paddingLeft: 6, paddingRight: 6,
                backgroundColor: selected(cell().absoluteIndex, cell().word) ? theme().selectionBackground : theme().panelBackground }}>
              <View style={{ flexDirection: "row", alignItems: "center", gap: 4 }}>
                <Text style={{ width: 10, fontSize: candidateMetrics.numberFontSize,
                  color: selected(cell().absoluteIndex, cell().word) ? theme().selectionText : theme().candidateSecondaryText }}>
                  {cell().absoluteIndex < 0 ? "✦" : cell().absoluteIndex - props.snapshot.windowStart + 1}
                </Text>
                <Text style={{ numberOfLines: 1, maxWidth: cell().availableTextWidth, fontSize: candidateMetrics.candidateFontSize,
                  color: selected(cell().absoluteIndex, cell().word) ? theme().selectionText : theme().candidateText }}>
                  {props.markedIndices?.includes(cell().absoluteIndex) ? "✦ " : ""}{cell().word?.text ?? candidateLabel(props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart])}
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
  </If></>;
}
