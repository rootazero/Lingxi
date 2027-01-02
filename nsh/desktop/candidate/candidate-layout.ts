import { candidateMetrics } from "../theme";

export const DEFAULT_HORIZONTAL_PANEL_WIDTH = 398;
export const MIN_HORIZONTAL_PANEL_WIDTH = 280;
export const MAX_HORIZONTAL_PANEL_WIDTH = 800;
export const MAX_HORIZONTAL_COLLAPSED_ROWS = 1;
export const MAX_HORIZONTAL_EXPANDED_ROWS = 5;
export const MAX_HORIZONTAL_ITEMS_PER_ROW = 8;
export const MAX_VERTICAL_VISIBLE_ROWS = 8;
export const HORIZONTAL_CELL_SPACING = 4;
export const ORDINAL_COLUMN_WIDTH = 14;
export const SELECTION_HORIZONTAL_PADDING = 12;
export const CANDIDATE_CELL_RESERVED_WIDTH =
  ORDINAL_COLUMN_WIDTH + SELECTION_HORIZONTAL_PADDING;

export type CandidateOrientation = "horizontal" | "vertical";

export interface CandidateLayoutItem {
  readonly absoluteIndex: number;
  readonly measuredWidth: number;
  readonly highlighted?: boolean;
}

export function measureCandidateItems<T>(
  candidates: readonly T[], windowStart: number, measure: (candidate: T) => number,
): CandidateLayoutItem[] {
  // Later horizontal rows reuse the first row’s columns. Vertical layout stops at its visible cap.
  const limit = Math.max(MAX_HORIZONTAL_ITEMS_PER_ROW, MAX_VERTICAL_VISIBLE_ROWS);
  return candidates.map((candidate, offset) => ({
    absoluteIndex: windowStart + offset,
    measuredWidth: offset < limit ? measure(candidate) : 0,
  }));
}

export interface CandidateLayoutInput {
  readonly items: readonly CandidateLayoutItem[];
  readonly orientation: CandidateOrientation;
  readonly expanded: boolean;
  readonly pageSize?: number;
  readonly panelWidth?: number;
  readonly availablePanelWidth?: number;
  readonly firstRowTrailingWidth?: number;
}

export interface CandidateLayoutCell {
  readonly itemIndex: number;
  readonly absoluteIndex: number;
  readonly availableTextWidth: number;
}

export interface CandidateLayoutRow {
  readonly cells: readonly CandidateLayoutCell[];
}

export interface CandidateLayoutResult {
  readonly panelWidth: number;
  readonly rows: readonly CandidateLayoutRow[];
  readonly expandedRows?: readonly CandidateLayoutRow[];
}

export interface CandidateSupplementInput {
  readonly baseline: CandidateLayoutResult;
  readonly supplements: readonly CandidateLayoutItem[];
  readonly orientation: CandidateOrientation;
  readonly expanded: boolean;
  readonly maxPanelWidth: number;
  readonly firstRowTrailingWidth?: number;
}

export interface CandidateSupplementLayout extends CandidateLayoutResult {
  readonly supplementRow?: CandidateLayoutRow;
}

// The collapsed row shows at most one page of local candidates. Views share this
// limit so the number of rows a page intends to show is never recomputed.
export function collapsedItemLimit(
  pageSize?: number, orientation: CandidateOrientation = "horizontal",
): number {
  const configured = typeof pageSize === "number" && Number.isFinite(pageSize)
    ? Math.trunc(pageSize) : 8;
  return Math.min(
    orientation === "vertical" ? MAX_VERTICAL_VISIBLE_ROWS : MAX_HORIZONTAL_ITEMS_PER_ROW,
    Math.max(5, configured),
  );
}

export function appendCandidateSupplements(input: CandidateSupplementInput): CandidateSupplementLayout {
  const { baseline } = input;
  const firstRow = baseline.rows[0];
  // An empty local page still shows its supplements, but they never join a local row.
  if (input.expanded || !input.supplements.length) return baseline;

  const insets = candidateMetrics.contentInsets.left + candidateMetrics.contentInsets.right;
  const maxWidth = Number.isFinite(input.maxPanelWidth)
    ? Math.max(baseline.panelWidth, input.maxPanelWidth)
    : baseline.panelWidth;
  const measured = (item: CandidateLayoutItem) => Number.isFinite(item.measuredWidth)
    ? Math.max(0, item.measuredWidth) : 0;
  const supplements = input.supplements.slice(0, 2);
  const appended: CandidateLayoutCell[] = [];
  let panelWidth = baseline.panelWidth;
  if (input.orientation === "horizontal" && firstRow?.cells.length) {
    for (const item of supplements) {
      const width = measured(item);
      const next = panelWidth + HORIZONTAL_CELL_SPACING + CANDIDATE_CELL_RESERVED_WIDTH + width;
      if (width === 0 || next > maxWidth) break;
      appended.push({ itemIndex: firstRow.cells.length + appended.length, absoluteIndex: item.absoluteIndex, availableTextWidth: width });
      panelWidth = next;
    }
  }

  const overflow = supplements.slice(appended.length).filter(item => measured(item) >= 1);
  const contentWidth = panelWidth - insets;
  const minimumCellWidth = CANDIDATE_CELL_RESERVED_WIDTH + 1;
  const count = Math.min(overflow.length, Math.floor((contentWidth + HORIZONTAL_CELL_SPACING) / (minimumCellWidth + HORIZONTAL_CELL_SPACING)));
  const cells: CandidateLayoutCell[] = [];
  let remainingText = contentWidth - count * CANDIDATE_CELL_RESERVED_WIDTH - (count - 1) * HORIZONTAL_CELL_SPACING;
  for (let index = 0; index < count; index += 1) {
    const item = overflow[index];
    const remainingItems = count - index;
    const availableTextWidth = remainingItems === 1 ? Math.min(measured(item), remainingText)
      : Math.min(measured(item), Math.max(remainingText / remainingItems, remainingText - measured(overflow[index + 1])));
    cells.push({ itemIndex: index, absoluteIndex: item.absoluteIndex, availableTextWidth });
    remainingText -= availableTextWidth;
  }
  return {
    panelWidth,
    rows: appended.length ? [{ cells: [...firstRow.cells, ...appended] }, ...baseline.rows.slice(1)] : baseline.rows,
    supplementRow: cells.length ? { cells } : undefined,
  };
}

export function layoutCandidates(
  input: CandidateLayoutInput,
): CandidateLayoutResult {
  const requestedWidth = input.panelWidth;
  const configuredWidth =
    requestedWidth === undefined || Number.isNaN(requestedWidth)
      ? DEFAULT_HORIZONTAL_PANEL_WIDTH
      : Math.min(
          MAX_HORIZONTAL_PANEL_WIDTH,
          Math.max(MIN_HORIZONTAL_PANEL_WIDTH, requestedWidth),
        );
  const availableWidth = input.availablePanelWidth;
  const panelWidth = availableWidth !== undefined && Number.isFinite(availableWidth)
    ? Math.min(configuredWidth, Math.max(0, availableWidth)) : configuredWidth;
  const contentWidth =
    panelWidth -
    candidateMetrics.contentInsets.left -
    candidateMetrics.contentInsets.right;
  if (contentWidth < CANDIDATE_CELL_RESERVED_WIDTH) return { panelWidth, rows: [] };
  const trailingWidth = Number.isFinite(input.firstRowTrailingWidth) && (input.firstRowTrailingWidth ?? 0) > 0
    ? Math.min(input.firstRowTrailingWidth ?? 0, contentWidth - CANDIDATE_CELL_RESERVED_WIDTH) : 0;
  const vertical = input.orientation === "vertical";
  const limit = collapsedItemLimit(input.pageSize, input.orientation);
  const rowWidth = contentWidth - (vertical ? 0 : trailingWidth);
  const first: CandidateLayoutCell[] = [];
  let remaining = rowWidth;
  for (const [itemIndex, item] of input.items.slice(0, limit).entries()) {
    const measured = Number.isFinite(item.measuredWidth) ? Math.max(0, item.measuredWidth) : 0;
    const availableTextWidth = Math.min(measured, rowWidth - CANDIDATE_CELL_RESERVED_WIDTH);
    if (!vertical && itemIndex > 0 && availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH > remaining) break;
    first.push({ itemIndex, absoluteIndex: item.absoluteIndex, availableTextWidth });
    remaining -= availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH + HORIZONTAL_CELL_SPACING;
  }
  if (vertical || !first.length) return { panelWidth, rows: first.map(cell => ({ cells: [cell] })) };

  const columns = first.length;
  const equalWidth = (rowWidth - (columns - 1) * HORIZONTAL_CELL_SPACING) / columns - CANDIDATE_CELL_RESERVED_WIDTH;
  const cells = first.every(cell => cell.availableTextWidth <= equalWidth)
    ? first.map(cell => ({ ...cell, availableTextWidth: equalWidth })) : first;
  const rows: CandidateLayoutRow[] = [{ cells }];
  if (!input.expanded) return { panelWidth, rows };
  for (let start = columns; start < input.items.length; start += columns) {
    rows.push({ cells: input.items.slice(start, start + columns).map((item, column) => ({
      itemIndex: start + column, absoluteIndex: item.absoluteIndex, availableTextWidth: cells[column].availableTextWidth,
    })) });
  }
  return { panelWidth, rows: rows.slice(0, MAX_HORIZONTAL_EXPANDED_ROWS), expandedRows: rows };
}
