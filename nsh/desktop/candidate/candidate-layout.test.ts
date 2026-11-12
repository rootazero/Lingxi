import { expect, test } from "nsh/test";
import {
  CANDIDATE_CELL_RESERVED_WIDTH,
  DEFAULT_HORIZONTAL_PANEL_WIDTH,
  HORIZONTAL_CELL_SPACING,
  MAX_HORIZONTAL_PANEL_WIDTH,
  MIN_HORIZONTAL_PANEL_WIDTH,
  layoutCandidates,
} from "./candidate-layout";
import type { CandidateLayoutItem } from "./candidate-layout";
import { candidateMetrics } from "../theme";

function candidates(
  count: number,
  measuredWidth = 8,
): CandidateLayoutItem[] {
  return Array.from({ length: count }, (_, itemIndex) => ({
    absoluteIndex: itemIndex + 20,
    measuredWidth,
    highlighted: itemIndex === 2,
  }));
}

function horizontal(
  items: readonly CandidateLayoutItem[],
  expanded = false,
  panelWidth?: number,
) {
  return layoutCandidates({
    items,
    orientation: "horizontal",
    expanded,
    panelWidth,
  });
}

test("horizontal layout handles empty, one, five, eight, and nine items", () => {
  for (const count of [0, 1, 5, 8, 9]) {
    const result = horizontal(candidates(count));
    expect(result.panelWidth).toBe(DEFAULT_HORIZONTAL_PANEL_WIDTH);
    expect(result.rows.length).toBe(count === 0 ? 0 : 1);
    expect(result.rows.flatMap((row) => row.cells).length).toBe(count);
    for (const [itemIndex, cell] of result.rows
      .flatMap((row) => row.cells)
      .entries()) {
      expect(cell.itemIndex).toBe(itemIndex);
      expect(cell.absoluteIndex).toBe(itemIndex + 20);
      expect(cell.availableTextWidth).toBe(8);
    }
  }
});

test("horizontal layout packs at most nine cells and five expanded rows", () => {
  const collapsed = horizontal(candidates(12));
  expect(collapsed.rows.length).toBe(1);
  expect(collapsed.rows[0].cells.length).toBe(9);

  const expanded = horizontal(candidates(60), true);
  expect(expanded.rows.length).toBe(5);
  expect(expanded.rows.every((row) => row.cells.length === 9)).toBe(true);
  expect(expanded.rows[4].cells[8].itemIndex).toBe(44);
});

test("horizontal panel width defaults and clamps to minimum and maximum", () => {
  const insets = candidateMetrics.contentInsets;
  for (const [requested, expected] of [
    [undefined, DEFAULT_HORIZONTAL_PANEL_WIDTH],
    [100, MIN_HORIZONTAL_PANEL_WIDTH],
    [900, MAX_HORIZONTAL_PANEL_WIDTH],
  ] as const) {
    const result = horizontal(candidates(1, 1_000), false, requested);
    expect(result.panelWidth).toBe(expected);
    expect(result.rows[0].cells[0].availableTextWidth).toBe(
      expected -
        insets.left -
        insets.right -
        CANDIDATE_CELL_RESERVED_WIDTH,
    );
  }
  expect(HORIZONTAL_CELL_SPACING).toBeGreaterThanOrEqual(0);
});

test("horizontal packing distinguishes exact fit from overflow", () => {
  const exactItems = [
    { absoluteIndex: 0, measuredWidth: 100 },
    { absoluteIndex: 1, measuredWidth: 109.5 },
  ];
  const exact = horizontal(exactItems, true, MIN_HORIZONTAL_PANEL_WIDTH);
  expect(exact.rows.length).toBe(1);

  const overflow = horizontal(
    [exactItems[0], { absoluteIndex: 1, measuredWidth: 110 }],
    true,
    MIN_HORIZONTAL_PANEL_WIDTH,
  );
  expect(overflow.rows.length).toBe(2);
  expect(overflow.rows[0].cells[0].itemIndex).toBe(0);
  expect(overflow.rows[1].cells[0].itemIndex).toBe(1);
});

test("an oversize horizontal candidate stays alone and retains text space", () => {
  const result = horizontal(
    [
      { absoluteIndex: 4, measuredWidth: 2_000 },
      { absoluteIndex: 5, measuredWidth: 2_000 },
      { absoluteIndex: 6, measuredWidth: 30 },
    ],
    true,
  );
  expect(result.rows.length).toBe(3);
  expect(result.rows[0].cells.length).toBe(1);
  expect(result.rows[1].cells.length).toBe(1);
  expect(result.rows[0].cells[0].availableTextWidth).toBeGreaterThan(0);
  expect(result.rows[0].cells[0].availableTextWidth).toBeLessThan(2_000);
  expect(
    result.rows[0].cells[0].availableTextWidth +
      CANDIDATE_CELL_RESERVED_WIDTH,
  ).toBeLessThanOrEqual(
    result.panelWidth -
      candidateMetrics.contentInsets.left -
      candidateMetrics.contentInsets.right,
  );
});

test("vertical layout is a single column with at most nine visible rows", () => {
  for (const expanded of [false, true]) {
    const result = layoutCandidates({
      items: candidates(12, 500),
      orientation: "vertical",
      expanded,
      panelWidth: 100,
    });
    expect(result.panelWidth).toBe(MIN_HORIZONTAL_PANEL_WIDTH);
    expect(result.rows.length).toBe(9);
    expect(result.rows.every((row) => row.cells.length === 1)).toBe(true);
    expect(result.rows[8].cells[0].itemIndex).toBe(8);
    expect(result.rows.every((row) => row.cells[0].availableTextWidth > 0)).toBe(
      true,
    );
  }
});

test("invalid measurements and panel widths produce safe finite layouts", () => {
  const result = horizontal(
    [
      { absoluteIndex: 0, measuredWidth: Number.NaN },
      { absoluteIndex: 1, measuredWidth: Number.POSITIVE_INFINITY },
      { absoluteIndex: 2, measuredWidth: -20 },
    ],
    true,
    Number.NaN,
  );
  expect(result.panelWidth).toBe(DEFAULT_HORIZONTAL_PANEL_WIDTH);
  expect(result.rows.flatMap((row) => row.cells).length).toBe(3);
  for (const cell of result.rows.flatMap((row) => row.cells)) {
    expect(Number.isFinite(cell.availableTextWidth)).toBe(true);
    expect(cell.availableTextWidth).toBeGreaterThanOrEqual(0);
  }
  expect(horizontal(candidates(1), false, Number.POSITIVE_INFINITY).panelWidth).toBe(
    MAX_HORIZONTAL_PANEL_WIDTH,
  );
  expect(horizontal(candidates(1), false, -1).panelWidth).toBe(
    MIN_HORIZONTAL_PANEL_WIDTH,
  );
});

test("layout preserves order, absolute indices, measurements, and highlight input", () => {
  const items: CandidateLayoutItem[] = [
    { absoluteIndex: 91, measuredWidth: 120, highlighted: true },
    { absoluteIndex: 7, measuredWidth: 35, highlighted: false },
    { absoluteIndex: 42, measuredWidth: 50 },
  ];
  const snapshot = items.map((item) => ({ ...item }));
  const result = horizontal(items, true);
  expect(result.rows.flatMap((row) => row.cells).map((cell) => cell.itemIndex)).toEqual([
    0, 1, 2,
  ]);
  expect(result.rows.flatMap((row) => row.cells).map((cell) => cell.absoluteIndex)).toEqual([
    91, 7, 42,
  ]);
  expect(items).toEqual(snapshot);
});
