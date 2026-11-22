// No host.handlers: the same production UI can run on headless and real Windows.
// AiWorkbench.fixture owns an isolated native config under the ignored test tree.
import { expect, open, test } from "nsh/test";

test("native preferences smoke keeps eight pages and scheme choices usable", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 1000, height: 800 });
  await app.press("加载真实原生宿主");
  await app.waitFor("设置分类：中文输入", { timeout: 20000 });
  for (const width of [1000, 640]) {
    await app.setViewport(width, 800);
    for (const category of ["通用", "候选窗口", "中文输入", "模糊音", "云服务", "语音输入", "词库", "统计"]) {
      await app.press(`设置分类：${category}`);
      expect(app.shows(`设置分类：${category}`)).toBe(true);
    }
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
