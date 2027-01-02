import { expect, open, test } from "nsh/test";

function candidateApp(params: Record<string, unknown> = {}, uiScale = 1) {
  return open("./CandidateView.fixture.tsx", { platform: "windows", width: 1000, height: 800, uiScale,
    host: { params, handlers: { applySettings: null, reloadConfig: null, configureAi: null, persist: null } } });
}

test("preedit and paging are integrated without empty chrome", async () => {
  const first = await candidateApp();
  expect(first.texts()).toContain("ni hao");
  expect(first.texts().join("\n")).not.toContain("拼音：");
  expect(first.enabled("上一页")).toBe(false);
  expect(first.enabled("下一页")).toBe(true);
  first.dispose();
  const last = await candidateApp({ windowStart: 5, hasMore: false, showPinyin: false });
  expect(last.texts()).not.toContain("ni hao");
  expect(last.enabled("上一页")).toBe(true);
  expect(last.enabled("下一页")).toBe(false);
  last.dispose();
  const empty = await candidateApp({ texts: [] });
  expect(empty.viewStyle("candidate-surface")).toBe(null);
  expect(empty.shows("下一页")).toBe(false);
  empty.dispose();
});

test("a code that matches nothing is said without offering a choice", async () => {
  const none = await candidateApp({ texts: [], auxiliaryCode: "z" });
  expect(none.texts()).toContain("无匹配候选");
  expect(none.viewStyle("candidate-surface")).toBe(null);
  expect(none.shows("下一页")).toBe(false);
  none.dispose();
  for (const params of [{ texts: [], auxiliaryCode: "" }, { texts: [] }, { auxiliaryCode: "z" }]) {
    const other = await candidateApp(params);
    expect(other.texts()).not.toContain("无匹配候选");
    other.dispose();
  }
});

test("tail expansion stays local and resets only for a new generation", async () => {
  const app = await candidateApp({ width: 300 });
  await app.press("展开更多候选");
  expect(app.shows("收起候选")).toBe(true);
  expect(app.texts()).toContain("妮好");
  expect(app.host.posts().filter(post => (post.name === "reloadConfig" && "delta" in (post.data as object)) || post.name === "applySettings")).toEqual([]);
  await app.press("缩窄候选宽度");
  await app.setColorScheme("dark");
  expect(app.shows("收起候选")).toBe(true);
  await app.press("重新绑定当前候选");
  expect(app.shows("收起候选")).toBe(true);
  expect(app.texts()).toContain("妮好");
  await app.press("更新候选代次");
  expect(app.shows("展开更多候选")).toBe(true);
  app.dispose();
  for (const params of [{ texts: ["你好"] }, { vertical: true }]) {
    const plain = await candidateApp(params);
    expect(plain.shows("展开更多候选")).toBe(false);
    plain.dispose();
  }
});

test("candidate actions preserve absolute indices and AI token ownership", async () => {
  const page = await candidateApp({ windowStart: 5 });
  await page.press("候选 1 你好");
  expect(page.host.posts().filter(post => post.name === "applySettings").map(post => post.data)).toEqual([{ index: 5 }]);
  page.dispose();
  const app = await candidateApp({ manual: true, aiTexts: ["问候", "👋"] });
  await app.press("AI 候选 问候");
  expect(app.host.posts().filter(post => post.name === "configureAi").map(post => post.data)).toEqual([{ token: "ai-0", generation: 1 }]);
  expect(app.host.posts().filter(post => post.name === "applySettings")).toEqual([]);
  await app.press("设置过期 AI");
  expect(app.shows("AI 候选 问候")).toBe(false);
  app.dispose();
});

test("late supplements and window resize preserve first-row L1 and only select current tokens", async () => {
  const texts = Array.from({ length: 8 }, (_, index) => `候选${index}词语`);
  const app = await candidateApp({ width: 280, texts, manual: true, aiTexts: ["补充甲", "补充乙"], deferAi: true });
  const firstRow = texts.map((word, index) => `候选 ${index + 1} ${word}`).filter(label => app.shows(label));
  expect(firstRow.length).toBeGreaterThan(1);
  const baseline = app.host.posts().filter(post => post.name === "persist").at(-1)?.data;
  await app.press("送达补充候选");
  expect(firstRow.every(label => app.shows(label))).toBe(true);
  expect(app.shows("id:candidate-supplements")).toBe(false);
  await app.setViewport(312, 800);
  expect(app.host.posts().filter(post => post.name === "reloadConfig").at(-1)?.data).toEqual({ fixtureWidth: 280 });
  expect(firstRow.every(label => app.shows(label))).toBe(true);
  expect(app.shows("id:candidate-supplements")).toBe(true);
  expect(app.host.posts().filter(post => post.name === "persist").at(-1)?.data).toEqual(baseline);
  await app.press(firstRow[1]);
  await app.press("AI 候选 补充甲");
  expect(app.host.posts().filter(post => post.name === "applySettings").map(post => post.data)).toEqual([{ index: 1 }]);
  expect(app.host.posts().filter(post => post.name === "configureAi").map(post => post.data)).toEqual([{ token: "ai-0", generation: 1 }]);
  await app.press("切换测试候选页");
  expect(app.shows("AI 候选 补充甲")).toBe(false);
  await app.press("更新候选代次");
  expect(app.shows("AI 候选 补充乙")).toBe(false);
  app.dispose();
});

test("vertical supplements follow every original", async () => {
  const texts = Array.from({ length: 8 }, (_, index) => `原词${index}`);
  const app = await candidateApp({ width: 280, vertical: true, texts, manual: true, aiTexts: ["补充甲", "补充乙"] });
  expect(app.texts().filter(text => texts.includes(text) || text.startsWith("补充"))).toEqual([...texts, "补充甲", "补充乙"]);
  app.dispose();
});

test("two long supplements stay visible without taking any L1 slots", async () => {
  const texts = Array.from({ length: 8 }, (_, i) => `长候选${i}这是完整原文不能截断👨‍👩‍👧‍👦`);
  const aiTexts = ["很长的补充词语这是完整文本", "👨‍👩‍👧‍👦一个很长的表情候选"];
  const baseline = await candidateApp({ width: 280, texts });
  const before = baseline.host.posts().filter(post => post.name === "persist").map(post => post.data);
  baseline.dispose();
  for (const count of [0, 1, 2]) {
    const app = await candidateApp({ width: 280, texts, manual: true, aiTexts: aiTexts.slice(0, count), markedIndices: [1] });
    expect(app.host.posts().filter(post => post.name === "persist").map(post => post.data)).toEqual(before);
    for (const text of aiTexts.slice(0, count)) expect(app.shows(`AI 候选 ${text}`)).toBe(true);
    await app.press("展开更多候选");
    const originals = app.texts().filter(text => texts.some(original => text === original || text === `✦ ${original}`));
    // Expansion shows the five local rows without AI markers.
    expect(originals).toEqual(texts.slice(0, 5));
    for (const text of aiTexts) expect(app.shows(`AI 候选 ${text}`)).toBe(false);
    await app.press(`候选 5 ${texts[4]}`);
    expect(app.host.posts().filter(post => post.name === "applySettings").at(-1)?.data).toEqual({ index: 4 });
    await app.press("设置过期 AI");
    expect(app.host.posts().filter(post => post.name === "persist").map(post => post.data)).toEqual(before);
    app.dispose();
  }
});

test("mounted candidate theme changes without losing expansion", async () => {
  const app = await candidateApp({ width: 280 });
  await app.setColorScheme("light");
  expect(app.viewStyle("candidate-surface")?.backgroundColor).toBe("#f0f0f0ff");
  await app.press("展开更多候选");
  await app.setColorScheme("dark");
  expect(app.viewStyle("candidate-surface")?.backgroundColor).toBe("#242424ff");
  expect(app.shows("收起候选")).toBe(true);
  app.dispose();
});

test("a full page holds new AI words for lookup and marks only the original index", async () => {
  const full = await candidateApp({ aiTexts: ["补充"], markedIndices: [1], manual: false });
  expect(full.shows("AI 候选 补充")).toBe(false);
  expect(full.shows("AI 推荐 · 候选 2 你号")).toBe(true);
  expect(full.shows("AI 推荐 · 候选 1 你好")).toBe(false);
  full.dispose();
  for (const [count, hasMore] of [[5, false], [4, true], [4, false]] as const) {
    const page = await candidateApp({ texts: ["一", "二", "三", "四", "五"].slice(0, count),
      width: 800, pageSize: 5, hasMore, aiTexts: ["甲", "乙"] });
    expect(page.shows("AI 候选 甲")).toBe(count === 4 && !hasMore);
    expect(page.shows("AI 候选 乙")).toBe(false);
    page.dispose();
  }
  const empty = await candidateApp({ texts: [], hasMore: false, aiTexts: ["补充"], manual: false });
  await empty.press("AI 候选 补充");
  expect(empty.host.posts().some(post => post.name === "configureAi")).toBe(true);
  empty.dispose();
});

test("collapsed local row follows the live page size in both directions", async () => {
  const texts = ["一", "二", "三", "四", "五", "六", "七", "八"];
  for (const [livePageSize, pageSize, highlight] of [[8, 5, 6], [5, 8, 4]]) {
    const app = await candidateApp({ texts, width: 800, livePageSize, pageSize, highlight });
    try {
      expect(app.texts().filter(text => texts.includes(text))).toEqual(texts.slice(0, livePageSize));
      expect(app.accessibility(`候选 ${highlight + 1} ${texts[highlight]}`)?.selected).toBe(true);
    } finally {
      app.dispose();
    }
  }
});

test("preview uses saved page and supplement counts and clears AI while expanded", async () => {
  const app = await candidateApp({ texts: ["一", "二", "三", "四", "五", "六"], width: 800, pageSize: 5,
    replacementSlots: 1, manual: true, aiTexts: ["甲", "乙"] });
  expect(app.shows("候选 6 六")).toBe(false);
  expect(app.shows("AI 候选 甲")).toBe(true);
  expect(app.shows("AI 候选 乙")).toBe(false);
  await app.press("展开更多候选");
  expect(app.shows("AI 候选 甲")).toBe(false);
  await app.press("候选 6 六");
  expect(app.host.posts().filter(post => post.name === "applySettings").at(-1)?.data).toEqual({ index: 5 });
  app.dispose();
});

test("preview keeps local slots independent across the page and AI count matrix", async () => {
  const texts = ["一", "二", "三", "四", "五", "六", "七", "八"];
  for (const pageSize of [5, 6, 7, 8]) for (const replacementSlots of [1, 2]) for (const count of [0, 1, 2]) {
    const aiTexts = ["甲", "乙"].slice(0, count);
    const app = await candidateApp({ texts, width: 800, pageSize, replacementSlots, aiTexts, manual: true });
    try {
      expect(app.texts().filter(text => texts.includes(text))).toEqual(texts.slice(0, pageSize));
      expect(app.texts().filter(text => aiTexts.includes(text))).toEqual(aiTexts.slice(0, replacementSlots));
      const panelWidth = () => app.layout("id:candidate-surface")!.width;
      const width = panelWidth();
      expect(width > 800).toBe(count > 0);
      expect(width).toBeLessThanOrEqual(968);
      if (pageSize < 8) {
        await app.press("展开更多候选");
        expect(panelWidth()).toBe(800);
        expect(app.texts().filter(text => texts.includes(text))).toEqual(texts);
        expect(aiTexts.every(text => !app.shows(`AI 候选 ${text}`))).toBe(true);
      }
    } finally {
      app.dispose();
    }
  }
});

for (const uiScale of [1, 1.25, 1.5, 2]) {
  test(`candidate button bounds and edge hits stay aligned at ${uiScale}x zoom`, async () => {
    const texts = ["混合长候选词组", "二", "三", "第四项完整的长文本", "五", "六", "七", "末行长文本"];
    // The narrow row cannot show every local item, so the supplement word only
    // appears after the user asks for it. This case checks the geometry, not the
    // visibility policy of a full row.
    const app = await candidateApp({ texts, width: 280, aiTexts: ["补充"], deferAi: true, manual: true }, uiScale);
    try {
      const label = (index: number) => `候选 ${index + 1} ${texts[index]}`;
      const button = (index: number) => app.layout(`label:${label(index)}`)!;
      const first = [0, 1, 2].map(button);
      expect(app.shows(label(3))).toBe(false);
      expect(first[0].width).toBeGreaterThan(first[1].width);
      const near = (actual: number, expected: number) => {
        expect(Math.abs(actual - expected)).toBeLessThanOrEqual(1);
      };
      await app.press("送达补充候选");
      expect(app.shows("AI 候选 补充")).toBe(true);
      for (const [index, before] of first.entries()) near(button(index).x, before.x);
      await app.press("展开更多候选");
      const cells = texts.map((_, index) => button(index));
      for (const [index, cell] of cells.entries()) {
        const column = first[index % first.length];
        near(cell.x, column.x);
        near(cell.x + cell.width, column.x + column.width);
        near(cell.y, index < 3 ? column.y : cells[index - index % 3].y);
        if (index >= 3) expect(cell.y).toBeGreaterThan(cells[index - 3].y);
        expect(cell.clipped).toBe(false);
      }
      // NSH press dispatches by selector even outside its bounds. Resolve the
      // point against every rendered button before sending a local press.
      const y = cells[6].y + cells[6].height / 2;
      const hits = (x: number) => cells.flatMap((cell, index) =>
        x >= cell.x && x < cell.x + cell.width && y >= cell.y && y < cell.y + cell.height ? [index] : []);
      const pressEdge = async (x: number, expected: number) => {
        const matches = hits(x);
        expect(matches).toEqual([expected]);
        const index = matches[0];
        await app.press(label(index), { position: { x: x - cells[index].x, y: y - cells[index].y } });
      };
      const right = first[0].x + first[0].width;
      expect(hits((right + first[1].x) / 2)).toEqual([]);
      expect(hits(first[2].x + first[2].width / 2)).toEqual([]);
      await pressEdge(right - 1, 6);
      await pressEdge(first[1].x + 1, 7);
      expect(app.host.posts().filter(post => post.name === "applySettings").map(post => post.data))
        .toEqual([{ index: 6 }, { index: 7 }]);
    } finally {
      app.dispose();
    }
  });
}
