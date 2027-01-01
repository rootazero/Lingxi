import { expect, open, test } from "nsh/test";

async function openView(params: Record<string, unknown> = {}) {
  return await open("./OptionalDictionaries.fixture.tsx", {
    platform: "windows", width: 1000, height: 2400,
    host: { params, handlers: {
      dictionaryResourceCommand: null, dictionaryLicense: null, dictionaryInstall: null, dictionaryUpdateCommand: null,
    } },
  });
}
type View = Awaited<ReturnType<typeof openView>>;
const actions = (app: View) => app.texts().join("").split("actions: ")[1] ?? "";
const posted = (app: View, name: string) => app.host.posts().filter((post) => post.name === name).map((post) => post.data);

test("each table is one row with its metadata, and a download never selects it", async () => {
  const app = await openView();
  const text = app.texts().join("\n");
  expect(app.texts()).toContain("笔画 · 官方 · 46,102 条 · 2.0 KB · 未下载");
  expect(app.texts()).toContain("墨奇辅助码 · 官方 · 46,102 条 · 2.0 KB · 使用中");
  expect(app.texts()).toContain("万象辅助码 · 官方 · 46,102 条 · 2.0 KB · 可用");
  expect(app.texts()).toContain("我的码表 · 用户导入 · 12 条 · 1.0 KB · 可用");
  expect(app.texts()).toContain("排队表 · 官方 · 46,102 条 · 2.0 KB · 等待下载");
  expect(app.texts()).toContain("下载表 · 官方 · 46,102 条 · 2.0 KB · 下载中 1.0 KB / 2.0 KB");
  expect(app.texts()).toContain("出处：笔画 上游");
  expect(text).toContain("码表说明缺失或无效，请更新词库或 App");
  expect(app.shows("下载 broken")).toBe(false);

  await app.press("下载 笔画");
  await app.press("取消下载 下载表");
  await app.press("取消下载 排队表");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([
    { action: "download", id: "builtin-strokes" }, { action: "cancel", id: "running" }, { action: "cancel", id: "queued" },
  ]);
  expect(actions(app)).toBe("");
});

test("only an available table can be selected, and removal asks first", async () => {
  const app = await openView();
  await expect(app.press("选择辅助词库 笔画")).rejects.toThrow("disabled");
  await app.press("选择辅助词库 万象辅助码");
  await app.press("不使用辅助词库");
  expect(actions(app)).toBe("select:released-auxiliary-wanxiang select:");

  await app.press("删除 万象辅助码");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([]);
  await app.press("确认删除 万象辅助码");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([{ action: "remove", id: "wanxiang" }]);
  await app.press("删除 我的码表");
  await app.press("确认删除 我的码表");
  expect(actions(app)).toContain("remove:auxiliary-mine");
});

test("a damaged selection stays selected, says why and can be downloaded again", async () => {
  const app = await openView({ moqiMissing: true });
  expect(app.texts()).toContain("墨奇辅助码 · 官方 · 46,102 条 · 2.0 KB · 不可用");
  expect(app.texts()).toContain("文件缺失或损坏，请重新下载");
  await app.press("重试 墨奇辅助码");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([{ action: "download", id: "moqi" }]);
});

test("a selection the release no longer lists is still shown", async () => {
  const app = await openView({ selected: "released-auxiliary-gone" });
  expect(app.texts()).toContain("已选辅助码表 · 不可用");
});

test("licenses open in place and imports keep only the word rule", async () => {
  const app = await openView();
  await app.press("查看许可证 墨奇辅助码");
  expect(app.texts()).toContain("moqi 的许可证全文");
  await app.press("查看许可证 墨奇辅助码");
  expect(app.texts().join("\n")).not.toContain("moqi 的许可证全文");
  await app.press("辅助码组词规则：笔画");
  await app.press("导入辅助词库");
  expect(actions(app)).toBe('import:{"rule":"stroke"}');
  expect(app.texts().join("\n")).not.toContain("兼容性");
});

test("a downloaded extension says whether it is enabled, and a broken one can be turned off", async () => {
  const downloaded = await openView({ extension: "downloaded" });
  expect(downloaded.texts()).toContain("extra-words · 官方 · 3.0 MB · 已下载，可在上方列表启用");
  expect(downloaded.shows("停用 extra-words")).toBe(false);
  const enabled = await openView({ extension: "enabled" });
  expect(enabled.texts()).toContain("extra-words · 官方 · 3.0 MB · 使用中");
  const damaged = await openView({ extension: "damaged" });
  expect(damaged.texts()).toContain("扩展词库已损坏，请重新下载");
  await damaged.press("停用 extra-words");
  expect(actions(damaged)).toBe("disable:released-extension-extra-words");
  const dropped = await openView({ extension: "dropped" });
  expect(dropped.texts()).toContain("当前词库版本不提供此扩展词库");
  await dropped.press("停用 old-words");
  expect(actions(dropped)).toBe("disable:released-extension-old-words");
});

test("optional extensions can be downloaded and do not claim to be usable", async () => {
  const app = await openView();
  expect(app.texts()).toContain("extra-words · 官方 · 3.0 MB · 未下载");
  await app.press("下载 extra-words");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([{ action: "download", id: "extra-words" }]);
});

test("an update that drops a table names it and installs only what was confirmed", async () => {
  const app = await openView();
  expect(app.texts()).toContain("新版本不再提供：墨奇辅助码。自动更新已暂停。");
  await app.press("下载更新");
  expect(posted(app, "dictionaryInstall")).toEqual([]);
  await app.press("暂不更新");
  expect(app.shows("确认去掉并下载")).toBe(false);
  await app.press("下载更新");
  await app.press("改变丢表集合");
  expect(app.shows("确认去掉并下载")).toBe(false);
  expect(posted(app, "dictionaryInstall")).toEqual([]);
  await app.press("下载更新");
  await app.press("确认去掉并下载");
  expect(posted(app, "dictionaryInstall")).toEqual([{ confirmedDropped: ["moqi", "wanxiang"] }]);
});

test("removal is offered only when the service says there are files on disk", async () => {
  const app = await openView({ moqiMissing: true });
  expect(app.shows("重试 没下成表")).toBe(true);
  expect(app.shows("删除 没下成表")).toBe(false);
  expect(app.shows("删除 笔画")).toBe(false);
  expect(app.shows("删除 墨奇辅助码")).toBe(true);
  expect(app.shows("删除 残留表")).toBe(true);
});

test("the optional areas say they are still being read instead of staying empty", async () => {
  const app = await openView({ pending: true });
  expect(app.texts()).toContain("可选扩展词库");
  expect(app.texts().filter((text) => text === "正在读取…")).toHaveLength(2);
});

test("nothing is said to be reading once the optional list is known", async () => {
  const app = await openView();
  expect(app.texts()).not.toContain("正在读取…");
});

test("a missing selected table allows fallback and an explicit replacement", async () => {
  const app = await openView({ moqiMissing: true });
  expect(app.texts()).toContain("文件缺失或损坏，请重新下载");
  expect(app.enabled("选择辅助词库 墨奇辅助码")).toBe(false);
  await app.press("不使用辅助词库");
  await app.press("选择辅助词库 万象辅助码");
  expect(actions(app)).toBe("select: select:released-auxiliary-wanxiang");
  expect(posted(app, "dictionaryResourceCommand")).toEqual([]);
  app.dispose();
});
