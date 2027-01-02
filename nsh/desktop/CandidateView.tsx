import { computed, effect, linkedSignal, Text, View } from "nsh";
import { Button } from "nsh/base";
import {
  appendCandidateSupplements, CANDIDATE_CELL_RESERVED_WIDTH, collapsedItemLimit, HORIZONTAL_CELL_SPACING,
  layoutCandidates, measureCandidateItems,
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
  expanded?: boolean;
  localNavigation?: boolean;
  onExpand?: (expanded: boolean) => void;
  firstVisibleRow?: number;
  onGrid?: (columns: number, firstRow: number, indices: number[]) => void;
  onPage: (delta: number) => void;
  replacementSlots?: number;
  aiWords?: AiWord[];
  aiPromoted?: boolean;
  promotionIndex?: number | null;
  promotionToken?: string | null;
  onSelectPromoted?: (token: string, generation: number) => void;
  addedFirst?: boolean;
  markedIndices?: number[];
  manualLookup?: boolean;
  highlightedAi?: AiWord | null;
  onNavigation?: (lastL1: number, supplements: AiWord[]) => void;
  onSelectAi?: (token: string, generation: number) => void;
  onFirstRow?: (generation: number, count: number) => void;
}) {
  const theme = computed(activeTheme);
  const horizontal = computed(() => props.settings.candidateOrientation !== "vertical");
  const generation = computed(() => props.snapshot.generation);
  const localExpanded = linkedSignal(() => { generation(); horizontal(); return false; });
  const expanded = () => horizontal() && (props.expanded ?? localExpanded());
  function toggle() {
    if (props.onExpand) props.onExpand(!expanded());
    else localExpanded.update(value => !value);
  }
  const options = () => ({
    orientation: horizontal() ? "horizontal" as const : "vertical" as const,
    pageSize: props.snapshot.livePageSize ?? props.settings.pageSize,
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
  const extra = () => props.addedFirst && !expanded() && props.snapshot.windowStart === 0 ? 1 : 0;
  const baseItems = computed(() => {
    const skip = extra();
    const { candidates, windowStart } = props.snapshot;
    return measureCandidateItems(skip ? candidates.slice(skip) : candidates, windowStart + skip,
      candidate => measureCandidateText(candidateLabel(candidate)));
  });
  // The native L2 slot baseline never includes AI text or local expansion state.
  const baseline = computed(() => layoutCandidates({ ...options(), expanded: false, items: baseItems() }));
  // AI words never take a local slot. They only appear in a row that still shows
  // every local item, or when the user asked for them through a manual lookup.
  const words = () => {
    if (expanded() || props.snapshot.windowStart !== 0) return [];
    const current = (props.aiWords ?? []).filter(word => word.generation === props.snapshot.generation);
    if (!current.length) return [];
    const slots = props.replacementSlots === 1 ? 1 : 2;
    const items = baseItems();
    // Without any local candidate the AI words stay selectable, but they never
    // take over the numbered space targets of an empty page.
    if (!items.length) return current.slice(0, slots);
    if (props.manualLookup) return current.slice(0, slots);
    const limit = collapsedItemLimit(options().pageSize, options().orientation);
    const visible = baseline().rows.reduce((count, row) => count + row.cells.length, 0);
    if (props.snapshot.hasMore || visible < items.length) return [];
    return current.slice(0, Math.min(slots, Math.max(0, limit - visible)));
  };
  const l1Layout = computed(() => expanded() || props.localNavigation
    ? layoutCandidates({ ...options(), expanded: true, items: baseItems() }) : baseline());
  const columns = () => horizontal() ? baseline().rows[0]?.cells.length ?? 0 : baseline().rows.length;
  const activeRow = () => expanded() || props.localNavigation ? Math.floor((props.snapshot.highlight - props.snapshot.windowStart) / Math.max(columns(), 1)) : 0;
  const firstRow = () => expanded() ? Math.max(0, activeRow() - 4, Math.min(props.firstVisibleRow ?? 0, activeRow())) : activeRow();
  const layout = computed(() => appendCandidateSupplements({
    baseline: l1Layout(),
    supplements: words().map((word, index) => ({ absoluteIndex: -index - 1, measuredWidth: measureCandidateText(word.text) + 16 })),
    orientation: options().orientation,
    expanded: expanded(),
    maxPanelWidth: props.availablePanelWidth ?? l1Layout().panelWidth,
    firstRowTrailingWidth: candidateMetrics.tailControlWidth,
  }));
  const displayedRows = computed(() => {
    const ai = words();
    const { rows: initial, supplementRow, expandedRows } = layout();
    const rows = expandedRows?.slice(firstRow(), firstRow() + (expanded() ? 5 : 1)) ?? initial;
    const localCount = baseItems().length;
    const promoted = extra() ? [{ cells: [{ absoluteIndex: 0, itemIndex: 0,
      availableTextWidth: Math.min(measureCandidateText(candidateLabel(props.snapshot.candidates[0])) + 16,
        layout().panelWidth - candidateMetrics.contentInsets.left - candidateMetrics.contentInsets.right - CANDIDATE_CELL_RESERVED_WIDTH - candidateMetrics.tailControlWidth) }] }] : [];
    const visible = [...promoted, ...rows];
    let position = 0;
    return (supplementRow ? [...visible, supplementRow] : visible).map(row => ({
      standaloneAi: row === supplementRow,
      cells: row.cells.map((cell, column) => ({ ...cell,
        number: expanded() ? (firstRow() + rows.indexOf(row) === activeRow() ? column + 1 : 0)
          : (localCount ? ++position : 0),
        promotion: !expanded() && props.aiPromoted && cell.absoluteIndex === props.promotionIndex
          ? { token: props.promotionToken, generation: generation() } : undefined,
        word: cell.absoluteIndex < 0 ? ai[-cell.absoluteIndex - 1] : undefined })),
    }));
  });
  const canExpand = () => horizontal() && (expanded() || (props.onExpand && props.snapshot.hasMore) || (baseline().rows[0]?.cells.length ?? 0) < baseItems().length);
  effect(() => {
    if (props.snapshot.windowStart === 0) props.onFirstRow?.(props.snapshot.generation,
      horizontal() ? baseline().rows[0]?.cells.length ?? 0 : baseline().rows.length);
  });
  const visibleSupplements = computed(() => displayedRows().flatMap(row => row.cells.flatMap(cell => cell.word ? [cell.word] : [])));
  effect(() => {
    const indices = displayedRows().flatMap(row => row.cells.filter(cell => !cell.word).map(cell => cell.absoluteIndex));
    props.onGrid?.(columns(), firstRow(), indices);
    const last = indices.at(-1) ?? -1;
    props.onNavigation?.(last, visibleSupplements());
  });
  const isMarked = (absoluteIndex: number) => !expanded() && !props.localNavigation && props.markedIndices?.includes(absoluteIndex) === true;
  function accessibilityLabel(cell: { absoluteIndex: number; number: number; word?: AiWord }) {
    const offset = cell.absoluteIndex - props.snapshot.windowStart;
    const label = cell.word?.text ?? candidateLabel(props.snapshot.candidates[offset]);
    const prefix = !cell.word && isMarked(cell.absoluteIndex) ? "AI 推荐 · " : "";
    if (!props.onGrid) return cell.word ? `AI 候选 ${label}` : `${prefix}候选 ${offset + 1} ${label}`;
    const shortcut = cell.number > 0 && cell.number <= 10 ? `快捷键 ${cell.number % 10} · ` : "";
    const ordinal = expanded() ? cell.absoluteIndex + 1 : cell.number;
    return `${cell.word ? "AI 候选 · " : prefix}第 ${ordinal} 项 · ${shortcut}${label}`;
  }
  const isFocusedAi = (word: AiWord) => props.highlightedAi?.token === word.token
    && props.highlightedAi.generation === word.generation;
  const selected = (index: number, word?: AiWord) => word
    ? isFocusedAi(word) : index === props.snapshot.highlight && !visibleSupplements().some(isFocusedAi);
  const controlStyle = () => ({ width: 24, height: 24, padding: 0, borderRadius: candidateMetrics.cellCornerRadius,
    backgroundColor: theme().panelBackground });
  const matchesNothing = () => props.snapshot.candidates.length === 0
    && props.snapshot.auxiliaryActive === true && Boolean(props.snapshot.auxiliaryCode);
  return <><If when={expanded() && !baseItems().length}>
    <Text>当前无法展开候选</Text>
    <Button accessibilityLabel="收起候选" onPress={toggle}><Text>收起候选</Text></Button>
  </If><If when={matchesNothing()}>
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
        <Button accessibilityLabel="上一页" disabled={activeRow() === 0 && props.snapshot.windowStart <= 0} onPress={() => props.onPage(-1)}
          style={controlStyle()} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
          <Text style={{ color: theme().pageControlText }}>‹</Text>
        </Button>
        <Button accessibilityLabel="下一页" disabled={!props.snapshot.hasMore && (!(expanded() || props.onExpand) || (activeRow() + 1) * columns() >= baseItems().length)} onPress={() => props.onPage(1)}
          style={controlStyle()} focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}>
          <Text style={{ color: theme().pageControlText }}>›</Text>
        </Button>
      </View>
      <Each of={displayedRows()} key="index">{(row, rowIndex) =>
        <View testID={row().standaloneAi ? "candidate-supplements" : undefined}
          style={{ flexDirection: "row", alignItems: "center", gap: HORIZONTAL_CELL_SPACING, minHeight: candidateMetrics.rowHeight }}>
          <Each of={row().cells} key={cell => cell.promotion ? `promotion:${cell.promotion.generation}:${cell.promotion.token}` : cell.word ? `ai:${cell.word.generation}:${cell.word.token}` : `l1:${generation()}:${expanded()}:${cell.absoluteIndex}`}>{cell =>
            <Button accessibilityLabel={accessibilityLabel(cell())}
              testID={cell().word ? `candidate-ai-${-cell().absoluteIndex}` : undefined}
              selected={selected(cell().absoluteIndex, cell().word)}
              onPress={() => {
                const { absoluteIndex, word, promotion } = cell();
                if (promotion && props.onSelectPromoted) {
                  if (promotion.token) props.onSelectPromoted(promotion.token, promotion.generation);
                } else if (absoluteIndex < 0) {
                  if (word && visibleSupplements().some(current => current.token === word.token && current.generation === word.generation)) {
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
                  {cell().number > 0 && cell().number <= 10 ? String(cell().number % 10) : ""}
                </Text>
                <If when={cell().word}><Text style={{ fontSize: 11, color: theme().candidateSecondaryText }}>✦</Text></If>
                <Text style={{ numberOfLines: 1, maxWidth: Math.max(1, cell().availableTextWidth - (cell().word ? 16 : 0)), fontSize: candidateMetrics.candidateFontSize,
                  color: selected(cell().absoluteIndex, cell().word) ? theme().selectionText : theme().candidateText }}>
                  {!cell().word && isMarked(cell().absoluteIndex) ? "✦ " : ""}{cell().word?.text ?? candidateLabel(props.snapshot.candidates[cell().absoluteIndex - props.snapshot.windowStart])}
                </Text>
              </View>
            </Button>
          }</Each>
          <If when={rowIndex() === 0 && canExpand()}>
            <View role="button" accessibilityLabel={expanded() ? "收起候选" : "展开更多候选"} accessibilityState={{ expanded: expanded() }}
              captureKeys={["Enter", "Space"]} onKeyDown={event => {
                if (!event.repeat && (event.key === "Enter" || event.key === " ")) toggle();
              }} onAccessibilityAction={event => { if (event.actionName === "activate") toggle(); }}
              style={{ ...controlStyle(), marginLeft: "auto", alignItems: "center", justifyContent: "center" }}
              focusStyle={{ borderColor: theme().focusRing, borderWidth: 2 }}
              onPress={() => toggle()}><Text style={{ color: theme().pageControlText }}>{expanded() ? "⌃" : "⌄"}</Text></View>
          </If>
        </View>
      }</Each>
    </View>
  </If></>;
}
