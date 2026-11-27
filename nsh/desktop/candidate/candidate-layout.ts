import { candidateMetrics } from "../theme";

export const DEFAULT_HORIZONTAL_PANEL_WIDTH = 398;
export const MIN_HORIZONTAL_PANEL_WIDTH = 280;
export const MAX_HORIZONTAL_PANEL_WIDTH = 800;
export const MAX_HORIZONTAL_COLLAPSED_ROWS = 1;
export const MAX_HORIZONTAL_EXPANDED_ROWS = 5;
export const MAX_HORIZONTAL_ITEMS_PER_ROW = 9;
export const MAX_VERTICAL_VISIBLE_ROWS = 9;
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

export interface CandidateLayoutInput {
  readonly items: readonly CandidateLayoutItem[];
  readonly orientation: CandidateOrientation;
  readonly expanded: boolean;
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

export function appendCandidateSupplements(input: CandidateSupplementInput): CandidateSupplementLayout {
  const { baseline } = input;
  const firstRow = baseline.rows[0];
  if (!firstRow?.cells.length || !input.supplements.length) return baseline;

  const insets = candidateMetrics.contentInsets.left + candidateMetrics.contentInsets.right;
  const maxWidth = Number.isFinite(input.maxPanelWidth)
    ? Math.max(baseline.panelWidth, Math.min(MAX_HORIZONTAL_PANEL_WIDTH, input.maxPanelWidth))
    : baseline.panelWidth;
  const measured = (item: CandidateLayoutItem) => Number.isFinite(item.measuredWidth)
    ? Math.max(0, item.measuredWidth) : 0;
  const supplements = input.supplements.slice(0, 2);
  const appended: CandidateLayoutCell[] = [];
  let panelWidth = baseline.panelWidth;
  if (input.orientation === "horizontal" && !input.expanded) {
    const tail = input.firstRowTrailingWidth ?? 0;
    let occupied = insets + (Number.isFinite(tail) ? Math.max(0, tail) : 0)
      + firstRow.cells.reduce((width, cell) => width + cell.availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH, 0)
      + (firstRow.cells.length - 1) * HORIZONTAL_CELL_SPACING;
    for (const item of supplements) {
      const width = measured(item);
      const next = occupied + HORIZONTAL_CELL_SPACING + CANDIDATE_CELL_RESERVED_WIDTH + width;
      if (width === 0 || next > maxWidth) break;
      appended.push({ itemIndex: firstRow.cells.length + appended.length, absoluteIndex: item.absoluteIndex, availableTextWidth: width });
      occupied = next;
    }
    if (appended.length) panelWidth = Math.max(panelWidth, occupied);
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
  const maximumRows =
    input.orientation === "vertical"
      ? MAX_VERTICAL_VISIBLE_ROWS
      : input.expanded
        ? MAX_HORIZONTAL_EXPANDED_ROWS
        : MAX_HORIZONTAL_COLLAPSED_ROWS;
  const rows: { cells: CandidateLayoutCell[] }[] = [];
  let cells: CandidateLayoutCell[] = [];
  let occupiedWidth = 0;
  const rowWidth = () => contentWidth - (input.orientation === "horizontal" && rows.length === 0 ? trailingWidth : 0);

  for (let itemIndex = 0; itemIndex < input.items.length; itemIndex += 1) {
    if (rows.length === maximumRows) {
      break;
    }
    const item = input.items[itemIndex];
    const measuredWidth =
      Number.isFinite(item.measuredWidth) && item.measuredWidth > 0
        ? item.measuredWidth
        : 0;
    const textWidth = () => Math.min(measuredWidth, Math.max(0, rowWidth() - CANDIDATE_CELL_RESERVED_WIDTH));
    const cellWidthBeforeWrap = textWidth() + CANDIDATE_CELL_RESERVED_WIDTH;
    const itemLimit =
      input.orientation === "vertical" ? 1 : MAX_HORIZONTAL_ITEMS_PER_ROW;
    const widthWithCell =
      cells.length === 0
        ? cellWidthBeforeWrap
        : occupiedWidth + HORIZONTAL_CELL_SPACING + cellWidthBeforeWrap;

    if (cells.length === itemLimit || widthWithCell > rowWidth()) {
      rows.push({ cells });
      cells = [];
      occupiedWidth = 0;
      if (rows.length === maximumRows) {
        break;
      }
    }

    const availableTextWidth = textWidth();
    const cellWidth = availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH;
    cells.push({
      itemIndex,
      absoluteIndex: item.absoluteIndex,
      availableTextWidth,
    });
    occupiedWidth =
      cells.length === 1
        ? cellWidth
        : occupiedWidth + HORIZONTAL_CELL_SPACING + cellWidth;

    if (cells.length === itemLimit) {
      rows.push({ cells });
      cells = [];
      occupiedWidth = 0;
    }
  }

  if (cells.length > 0 && rows.length < maximumRows) {
    rows.push({ cells });
  }
  return { panelWidth, rows };
}
