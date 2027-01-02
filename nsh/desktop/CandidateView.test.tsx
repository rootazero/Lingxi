import { expect, open, test } from "nsh/test";

function candidateApp(params: Record<string, unknown> = {}) {
  return open("./CandidateView.fixture.tsx", { platform: "windows", width: 1000, height: 800,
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
    expect(originals).toEqual(texts.map((text, i) => i === 1 ? `✦ ${text}` : text));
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
  const empty = await candidateApp({ texts: [], hasMore: false, aiTexts: ["补充"], manual: false });
  await empty.press("AI 候选 补充");
  expect(empty.host.posts().some(post => post.name === "configureAi")).toBe(true);
  empty.dispose();
});
