import { expect, test } from "nsh/test";
import {
  CANDIDATE_CELL_RESERVED_WIDTH,
  DEFAULT_HORIZONTAL_PANEL_WIDTH,
  HORIZONTAL_CELL_SPACING,
  MAX_HORIZONTAL_PANEL_WIDTH,
  MIN_HORIZONTAL_PANEL_WIDTH,
  appendCandidateSupplements,
  layoutCandidates, measureCandidateItems,
} from "./candidate-layout";
import type { CandidateLayoutItem } from "./candidate-layout";
import { candidateMetrics } from "../theme";

test("supplements preserve original cells ordinals and measured widths", () => {
  const tail = candidateMetrics.tailControlWidth;
  const baseline = layoutCandidates({ items: candidates(8, 50), orientation: "horizontal",
    expanded: false, panelWidth: 280, firstRowTrailingWidth: tail });
  const supplements = [{ absoluteIndex: -1, measuredWidth: 60 }, { absoluteIndex: -2, measuredWidth: 70 }];
  const input = { baseline, supplements, orientation: "horizontal" as const, expanded: false, firstRowTrailingWidth: tail };
  const originals = baseline.rows[0].cells;
  const leftAndRight = candidateMetrics.contentInsets.left + candidateMetrics.contentInsets.right;
  const oneFits = baseline.panelWidth + HORIZONTAL_CELL_SPACING + 60 + CANDIDATE_CELL_RESERVED_WIDTH;
  const twoFit = oneFits + HORIZONTAL_CELL_SPACING + 70 + CANDIDATE_CELL_RESERVED_WIDTH;
  for (const [budget, appended] of [[280, 0], [oneFits, 1], [twoFit, 2]]) {
    const result = appendCandidateSupplements({ ...input, maxPanelWidth: budget });
    expect(result.rows[0].cells.slice(0, originals.length)).toEqual(originals);
    expect(result.rows[0].cells.slice(originals.length).map(cell => cell.absoluteIndex)).toEqual(supplements.slice(0, appended).map(item => item.absoluteIndex));
    expect((result.supplementRow?.cells ?? []).map(cell => cell.absoluteIndex)).toEqual(supplements.slice(appended).map(item => item.absoluteIndex));
    expect(result.panelWidth).toBe(budget);
  }
  expect(appendCandidateSupplements({ ...input, supplements: [], maxPanelWidth: 800 })).toBe(baseline);
  expect(appendCandidateSupplements({ ...input, supplements: [{ absoluteIndex: -1, measuredWidth: 5000 }], maxPanelWidth: 280 })
    .supplementRow?.cells[0].availableTextWidth).toBe(280 - leftAndRight - CANDIDATE_CELL_RESERVED_WIDTH);
});

test("expanded L1 hides AI and vertical L1 precedes supplements", () => {
  for (const orientation of ["horizontal", "vertical"] as const) {
    const baseline = layoutCandidates({ items: candidates(8, 50), orientation, expanded: true, panelWidth: 280 });
    const result = appendCandidateSupplements({ baseline, orientation, expanded: orientation === "horizontal", maxPanelWidth: 800,
      supplements: [{ absoluteIndex: -1, measuredWidth: 50 }, { absoluteIndex: -2, measuredWidth: 50 }] });
    expect(result.rows).toBe(baseline.rows);
    expect(result.panelWidth).toBe(280);
    expect(result.supplementRow?.cells.map(cell => cell.absoluteIndex)).toEqual(orientation === "horizontal" ? undefined : [-1, -2]);
  }
});

test("first-row tail reservation determines every horizontal row", () => {
  const items = candidates(8, 50);
  const base = { items, orientation: "horizontal" as const, panelWidth: 280, expanded: false };
  expect(layoutCandidates(base).rows[0].cells.map(cell => cell.absoluteIndex)).toEqual([20, 21, 22]);
  expect(layoutCandidates({ ...base, firstRowTrailingWidth: 32 }).rows[0].cells.map(cell => cell.absoluteIndex)).toEqual([20, 21]);
  const expanded = layoutCandidates({ ...base, expanded: true, firstRowTrailingWidth: 32 });
  expect(expanded.rows[1].cells.length).toBe(2);
  expect(expanded.rows.flatMap(row => row.cells.map(cell => cell.absoluteIndex))).toEqual(items.map(item => item.absoluteIndex));
  expect(layoutCandidates({ ...base, orientation: "vertical", firstRowTrailingWidth: 32 })).toEqual(layoutCandidates({ ...base, orientation: "vertical" }));
});

test("tail reservation preserves finite widths order and reachable originals", () => {
  for (const panelWidth of [280, 800]) for (const count of [0, 1, 8]) {
    const items = candidates(count, 50).map((item, index) => ({ ...item, measuredWidth: index === 0 ? 5000 : 50 }));
    const before = JSON.stringify(items);
    for (const orientation of ["horizontal", "vertical"] as const) for (const reserve of [0, 32, NaN, -10, Infinity]) {
      const input = { items, orientation, expanded: true, panelWidth, firstRowTrailingWidth: reserve };
      const result = layoutCandidates(input);
      expect((result.expandedRows ?? result.rows).flatMap(row => row.cells.map(cell => cell.absoluteIndex))).toEqual(items.map(item => item.absoluteIndex));
      for (const [index, row] of result.rows.entries()) {
        const occupied = row.cells.reduce((width, cell) => {
          expect(Number.isFinite(cell.availableTextWidth) && cell.availableTextWidth >= 0).toBe(true);
          return width + cell.availableTextWidth + CANDIDATE_CELL_RESERVED_WIDTH;
        }, Math.max(0, row.cells.length - 1) * HORIZONTAL_CELL_SPACING);
        const tail = orientation === "horizontal" && index === 0 && reserve === 32 ? 32 : 0;
        expect(occupied <= panelWidth - 14.5 - tail).toBe(true);
      }
      expect(JSON.stringify(items)).toBe(before);
    }
  }
});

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
    expect(result.rows.flatMap((row) => row.cells).length).toBe(Math.min(count, 8));
    for (const [itemIndex, cell] of result.rows
      .flatMap((row) => row.cells)
      .entries()) {
      expect(cell.itemIndex).toBe(itemIndex);
      expect(cell.absoluteIndex).toBe(itemIndex + 20);
      expect(cell.availableTextWidth).toBeGreaterThanOrEqual(8);
    }
  }
});

test("horizontal layout packs at most eight cells and five expanded rows", () => {
  const collapsed = horizontal(candidates(12));
  expect(collapsed.rows.length).toBe(1);
  expect(collapsed.rows[0].cells.length).toBe(8);

  const expanded = horizontal(candidates(60), true);
  expect(expanded.rows.length).toBe(5);
  expect(expanded.rows.every((row) => row.cells.length === 8)).toBe(true);
  expect(expanded.rows[4].cells[7].itemIndex).toBe(39);
  expect(expanded.expandedRows?.at(-1)?.cells.at(-1)?.itemIndex).toBe(59);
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

test("vertical layout is a single column with at most eight visible rows", () => {
  for (const expanded of [false, true]) {
    const result = layoutCandidates({
      items: candidates(12, 500),
      orientation: "vertical",
      expanded,
      panelWidth: 100,
    });
    expect(result.panelWidth).toBe(MIN_HORIZONTAL_PANEL_WIDTH);
    expect(result.rows.length).toBe(8);
    expect(result.rows.every((row) => row.cells.length === 1)).toBe(true);
    expect(result.rows[7].cells[0].itemIndex).toBe(7);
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

function grid(widths: number[], expanded = true, panelWidth = 398) {
  return layoutCandidates({ orientation: "horizontal", expanded, panelWidth, firstRowTrailingWidth: candidateMetrics.tailControlWidth,
    items: widths.map((measuredWidth, absoluteIndex) => ({ measuredWidth, absoluteIndex })) });
}

const width398Six = [29, 29, 29, 29, 29, 30.5, 40, 200];
const mixedColumns = [100, 12, 48, 65, 300, 40, 10, 500, 20];

test("width398Six freezes the local row and removes supplements on expansion", () => {
  const baseline = grid(width398Six);
  const expanded = appendCandidateSupplements({ baseline, orientation: "horizontal", expanded: true, maxPanelWidth: 1600,
    supplements: candidates(2, 80) });
  expect(expanded.panelWidth).toBe(398);
  expect(expanded.rows[0].cells.length).toBe(6);
  expect(expanded.rows[0]).toEqual(grid(width398Six, false).rows[0]);
  expect(expanded.supplementRow).toBe(undefined);
});

test("onePixelOverflow changes N at each scale", () => {
  for (const scale of [1, 1.25, 1.5, 2]) {
    const onePixelOverflow = [...width398Six];
    onePixelOverflow[5] += 1 / scale;
    expect(grid(onePixelOverflow).rows[0].cells.length).toBe(5);
  }
});

test("mixedColumns and lastShortRow reuse first-row hit widths without stretching", () => {
  const { rows } = grid(mixedColumns);
  expect(rows.map(row => row.cells.length)).toEqual([4, 4, 1]);
  const lastShortRow = rows[2];
  expect(lastShortRow.cells[0].absoluteIndex).toBe(8);
  for (const row of rows.slice(1)) {
    expect(row.cells.map(cell => cell.availableTextWidth)).toEqual(
      rows[0].cells.slice(0, row.cells.length).map(cell => cell.availableTextWidth));
  }
});

test("workspace can exceed 800 and supplements add their full widths even with short L1", () => {
  const baseline = grid([15], false, 800);
  const wide = appendCandidateSupplements({ baseline, orientation: "horizontal", expanded: false, maxPanelWidth: 900,
    supplements: candidates(2, 60) });
  expect(wide.panelWidth).toBeGreaterThan(800);
  expect(wide.panelWidth).toBe(890);
  expect(wide.supplementRow?.cells.length).toBe(1);
});

test("measureCandidateItems bounds native measurements and retains every local index", () => {
  const words = Array.from({ length: 40 }, (_, i) => i);
  const calls: number[] = [];
  const items = measureCandidateItems(words, 20, word => { calls.push(word); return 20; });
  const layout = layoutCandidates({ items, expanded: true, orientation: "horizontal", panelWidth: 800 });
  expect(calls).toEqual(words.slice(0, 8));
  expect(layout.expandedRows?.flatMap(row => row.cells.map(cell => cell.absoluteIndex))).toEqual(words.map(i => i + 20));
  expect(layout.expandedRows?.[4]?.cells[7]?.availableTextWidth).toBe(layout.rows[0].cells[7].availableTextWidth);
});
