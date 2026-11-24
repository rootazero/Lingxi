// No host.handlers: the same production UI can run on headless and real Windows.
// AiWorkbench.fixture owns an isolated native config under the ignored test tree.
import { expect, open, test } from "nsh/test";

test("native preferences smoke keeps ten pages and scheme choices usable", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  await app.press("加载真实原生宿主");
  await app.waitFor("设置分类：中文输入", { timeout: 20000 });
  const window = app.window("main");
  await app.waitUntil(() => window.state()?.contentBounds.size.height === 600, { timeout: 3000 });
  expect(window.state()?.contentBounds.size).toEqual({ width: 820, height: 600 });
  for (const [width, height] of [[820, 600], [780, 540]]) {
    if (width === 780) await app.setViewport(width, height);
    expect(window.state()?.contentBounds.size).toEqual({ width, height });
    for (const category of ["通用", "候选窗口", "中文输入", "模糊音", "云服务", "语音输入", "词库", "统计", "高级", "关于"]) {
      await app.press(`设置分类：${category}`);
      expect(app.shows(`设置分类：${category}`)).toBe(true);
    }
    await app.press("设置分类：云服务");
    await app.press("AI 模式：云端");
    await app.scroll("preferences-page-scroll", 800);
    expect(app.shows("保存 AI 设置")).toBe(true);
    await app.press("设置分类：中文输入");
    await app.press("全拼 · quanpin");
    expect(app.texts()).toContain("输入方案：quanpin");
    await app.press("小鹤双拼 · xiaohe");
    expect(app.texts()).toContain("输入方案：xiaohe");
    await app.keyboard.press("Escape");
  }
  app.dispose();
});

test("native candidate disclosure keeps original words reachable", async () => {
  const app = await open("./CandidateView.fixture.tsx", {
    platform: "windows", width: 640, height: 800,
    host: { params: { width: 280, aiTexts: ["很长很长的 AI 甲", "很长很长的 AI 乙"] } },
  });
  await app.waitFor("展开更多候选");
  await app.press("展开更多候选");
  expect(app.shows("收起候选")).toBe(true);
  expect(app.shows("候选 8 妮好")).toBe(true);
  await app.press("收起候选");
  expect(app.shows("展开更多候选")).toBe(true);
  app.dispose();
});
