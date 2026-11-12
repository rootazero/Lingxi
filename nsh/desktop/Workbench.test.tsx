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
  expect(app.texts()).toContain("输入方案：quanpin");
  expect(app.texts()).toContain("每页候选：8");
  await app.press("返回工作台");
  expect(app.texts()).toContain("编码：nihao");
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
