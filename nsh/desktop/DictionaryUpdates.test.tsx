import { expect, open, test } from "nsh/test";

test("dictionary updates show versions and submit download with current policy", async () => {
  const app = await open("./DictionaryUpdates.fixture.tsx", { platform: "windows", width: 1000, height: 900, host: { handlers: { dictionaryUpdateCommand: null, dictionaryInstall: null } } });
  expect(app.texts().join("\n")).toContain("2026.11.13.1");
  await app.press("下载更新");
  expect(app.host.posts().filter((post) => post.name === "dictionaryInstall")[0].data).toEqual({ confirmedDropped: [] });
  expect(app.texts()).toContain("正在下载词库");
  expect(app.texts()).toContain("0.5 / 1.0 MB");
});

test("dictionary policy switches preserve the other setting and withdrawal stays visible", async () => {
  const app = await open("./DictionaryUpdates.fixture.tsx", { platform: "windows", width: 1000, height: 900, host: { params: { withdrawn: true }, handlers: { dictionaryUpdateCommand: null } } });
  expect(app.texts()).toContain("当前词库已撤回，请更新或回退。");
  await app.press("自动下载，在输入结束后生效");
  await app.press("自动检查并提醒");
  const commands = app.host.posts().filter((post) => post.name === "dictionaryUpdateCommand");
  expect(commands[0].data).toMatchObject({ action: "policy", checks: true, install: true });
  expect(commands[1].data).toMatchObject({ action: "policy", checks: false, install: true });
  expect(app.texts()).toContain("当前词库已撤回，请更新或回退。");
});

test("automatic checks color the switch track only and actions retain hit areas", async () => {
  const app = await open("./DictionaryUpdates.fixture.tsx", { platform: "windows", width: 520 });
  expect(app.viewStyle("自动检查并提醒")?.backgroundColor).not.toBe("#0a64d8ff");
  expect((app.layout("label:立即检查")?.height ?? 0) >= 24).toBe(true);
  app.dispose();
});

test("dictionary update policy rows have eight points between controls", async () => {
  const app = await open("./DictionaryUpdates.fixture.tsx", { platform: "windows", width: 520 });
  const checks = app.layout("label:自动检查并提醒")!;
  const install = app.layout("label:自动下载，在输入结束后生效")!;
  expect(install.y - checks.y - checks.height).toBe(8);
  app.dispose();
});
