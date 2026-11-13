import { expect, open, test } from "nsh/test";

test("real Workbench renders prerecorded input, candidates, commit, paging and settings", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 800 });
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("拼音：ni hao");
  expect(app.texts()).toContain("你好");

  await app.press("下一页");
  expect(app.texts()).toContain("您");
  await app.press("上一页");
  expect(app.texts()).not.toContain("您");

  await app.press("你好");
  expect(app.texts()).toContain("已提交：你好");
  await app.press("清空输出");
  expect(app.texts()).toContain("已提交：—");

  await app.press("设置");
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入方案：quanpin");
  await app.press("设置分类：通用");
  expect(app.texts()).toContain("每页候选：8");
  await app.press("返回工作台");
  expect(app.texts()).toContain("编码：—");
});

test("Pending preedit is rendered and supplies the pinyin fallback instead of rawInput", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { noPinyin: true, distinctPreedit: true } },
  });
  expect(app.texts()).toContain("编码：pending-segments");
  expect(app.texts()).toContain("拼音：pending-segments");
  expect(app.texts()).not.toContain("编码：raw-fallback");
});

test("Raw preedit is rendered instead of rawInput", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { noPinyin: true, distinctPreedit: true, rawPreedit: true } },
  });
  expect(app.texts()).toContain("编码：raw-segments");
  expect(app.texts()).toContain("拼音：raw-segments");
  expect(app.texts()).not.toContain("编码：raw-fallback");
});

test("real keymap honors shift commit and ignores Ctrl and Alt", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.keyboard.press("ctrl+a");
  await app.keyboard.press("alt+a");
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("已提交：—");
  await app.keyboard.press("shift+enter");
  expect(app.texts()).toContain("已提交：nihao");
});

test("real keymap edits, selects, and handles empty candidates", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.keyboard.press("backspace");
  expect(app.texts()).toContain("编码：niha");
  await app.keyboard.press("2");
  expect(app.texts()).toContain("已提交：你号");
  expect(app.texts()).not.toContain("你好");
  await app.keyboard.press("space");
  expect(app.texts()).toContain("已提交：你号");
  await app.keyboard.press("n");
  expect(app.texts()).toContain("编码：n");
  await app.keyboard.press("escape");
  expect(app.texts()).toContain("编码：—");
  expect(app.texts()).not.toContain("你好");
});

test("bracket paging and second-page click preserve absolute selection", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.keyboard.press("[");
  expect(app.texts()).toContain("你好");
  await app.keyboard.press("]");
  await app.keyboard.press("]");
  expect(app.texts()).toContain("您");
  await app.press("您");
  expect(app.texts()).toContain("已提交：您");
});

test("resource errors lock real keyboard and candidate selection", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { resourceError: true } },
  });
  expect(app.texts()).toContain("fixture resources unavailable");
  await app.keyboard.press("n");
  await app.press("你好");
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("已提交：—");
});

test("close button synchronously flushes pending learning persistence", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { observePersistence: true }, handlers: { persist: null } },
  });
  await app.keyboard.press("1");
  await app.window("main").pressClose();
  expect(app.host.posts().filter((post) => post.name === "persist").length).toBe(1);
});

test("vertical candidates render at narrow and wide panel widths", async () => {
  const narrow = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 280, host: { params: { vertical: true, width: 280 } },
  });
  expect(narrow.texts()).toContain("你好");
  expect(narrow.texts()).toContain("妮好");
  await narrow.press("展开");
  expect(narrow.texts()).toContain("收起");

  const wide = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 1000, host: { params: { vertical: true, width: 800 } },
  });
  expect(wide.texts()).toContain("你好");
  expect(wide.texts()).toContain("妮好");
});
