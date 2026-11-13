import { expect, open, test } from "nsh/test";

async function openPreferences(params: Record<string, unknown> = {}) {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows",
    width: 1000,
    height: 1200,
    host: {
      params,
      handlers: { applySettings: null, reloadConfig: null },
    },
  });
  await app.press("设置");
  return app;
}

function calls(app: Awaited<ReturnType<typeof openPreferences>>, name: string) {
  return app.host.posts().filter((post) => post.name === name);
}

test("preferences renders eight schemes, grouped fuzzy switches, options and read-only native info", async () => {
  const app = await openPreferences();
  for (const label of [
    "全拼 · quanpin", "小鹤双拼 · xiaohe", "自然码 · ziranma", "微软双拼 · microsoft",
    "搜狗双拼 · sogou", "智能 ABC · abc", "拼音加加 · jiajia", "紫光双拼 · ziguang",
  ]) expect(app.texts()).toContain(label);

  expect(app.texts()).toContain("声母模糊");
  expect(app.texts()).toContain("韵母模糊");
  for (const label of [
    "z ↔ zh", "c ↔ ch", "s ↔ sh", "n ↔ l", "f ↔ h", "r ↔ l",
    "an ↔ ang", "en ↔ eng", "in ↔ ing", "ian ↔ iang", "uan ↔ uang",
  ]) expect(app.texts()).toContain(label);

  for (const size of [5, 6, 7, 8]) expect(app.shows(`每页候选 ${size} 个`)).toBe(true);
  expect(app.texts()).toContain("启用简拼");
  expect(app.texts()).toContain("暂停学习");
  expect(app.texts()).toContain("主动选词调频次数：1 次");
  expect(app.texts()).toContain("修改后从下一次组合开始生效");
  for (const threshold of [1, 2, 3, 4]) expect(app.shows(`主动选词调频次数 ${threshold} 次`)).toBe(true);
  expect(app.texts()).toContain("候选中显示拼音");
  expect(app.texts()).toContain("词库路径：fixture.lx");
  expect(app.texts()).toContain("方案信息：quanpin (0)");
  expect(app.texts()).toContain("词条：10 · 键数：2");
  expect(app.texts()).toContain("语言模型：有 · 学习器：有");

  const text = app.texts().join("\n");
  expect(text).not.toContain("AI");
  expect(text).not.toContain("TSF");
  expect(text).not.toContain("语音");
  expect(text).not.toContain("剪贴板");
});

test("selection threshold submits once and renders the host-returned value", async () => {
  const app = await openPreferences({ returnedSettings: { selectionThreshold: 2 } });
  await app.press("主动选词调频次数 3 次");
  expect(calls(app, "applySettings").length).toBe(1);
  expect(calls(app, "applySettings")[0].data).toMatchObject({
    count: 1, settings: { selectionThreshold: 3 },
  });
  expect(app.texts()).toContain("主动选词调频次数：2 次");
  expect(app.texts()).not.toContain("主动选词调频次数：3 次");
});

test("scheme and page size submit once and render returned settings instead of requested values", async () => {
  const app = await openPreferences({
    returnedSettings: { inputScheme: "ziranma", pageSize: 5 },
  });
  await app.press("小鹤双拼 · xiaohe");
  expect(app.texts()).toContain("输入方案：ziranma");
  expect(app.texts()).not.toContain("输入方案：xiaohe");
  expect(app.texts()).toContain("方案信息：ziranma (2)");
  expect(calls(app, "applySettings").length).toBe(1);
  expect(calls(app, "applySettings")[0].data).toMatchObject({
    count: 1, settings: { inputScheme: "xiaohe" },
  });

  await app.press("每页候选 6 个");
  expect(app.texts()).toContain("每页候选：5");
  expect(app.texts()).not.toContain("每页候选：6");
  expect(calls(app, "applySettings").length).toBe(2);
  expect(calls(app, "applySettings")[1].data).toMatchObject({
    count: 2, settings: { pageSize: 6 },
  });
  await app.press("返回工作台");
  expect(app.texts()).toContain("ziranma · 10 词条");
});

test("boolean and orientation controls each make one typed host call", async () => {
  const app = await openPreferences();
  await app.press("启用简拼");
  expect(app.texts()).toContain("简拼：已停用");
  await app.press("暂停学习");
  expect(app.texts()).toContain("暂停学习：否");
  await app.press("竖排 · vertical");
  expect(app.texts()).toContain("候选方向：vertical");
  await app.press("候选中显示拼音");
  expect(app.texts()).toContain("拼音辅助行：隐藏");

  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(4);
  expect(applied[0].data).toMatchObject({ settings: { jianpinEnabled: false } });
  expect(applied[1].data).toMatchObject({ settings: { learningPaused: false } });
  expect(applied[2].data).toMatchObject({ settings: { candidateOrientation: "vertical" } });
  expect(applied[3].data).toMatchObject({ settings: { showPinyinInCandidates: false } });
});

test("all eleven fuzzy switches preserve the native bit mapping", async () => {
  const app = await openPreferences();
  for (const label of [
    "z ↔ zh", "c ↔ ch", "s ↔ sh", "n ↔ l", "f ↔ h", "r ↔ l",
    "an ↔ ang", "en ↔ eng", "in ↔ ing", "ian ↔ iang", "uan ↔ uang",
  ]) await app.press(label);

  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(11);
  for (let index = 0; index < 11; index += 1) {
    expect(applied[index].data).toMatchObject({
      count: index + 1,
      settings: { fuzzyMask: (1 << (index + 1)) - 1 },
    });
  }
});

test("horizontal width slider commits its actual value once on change end", async () => {
  const app = await openPreferences();
  await app.drag("横向候选宽度", { x: 40 });

  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(1);
  expect(applied[0].data).toMatchObject({ count: 1 });
  const submitted = applied[0].data as { settings: { candidateHorizontalWidth: number } };
  const submittedWidth = submitted.settings.candidateHorizontalWidth;
  expect(submittedWidth).not.toBe(398);
  expect(app.texts()).toContain(`横向宽度：${submittedWidth}`);
});

test("save failure is explicit and the returned snapshot replaces controller state", async () => {
  const app = await openPreferences({
    saveError: "disk full",
    returnedSnapshot: {
      preedit: [{ text: "host-frame", kind: 1 }],
      rawInput: "host-frame",
      displayPinyin: "",
      candidates: [],
    },
  });
  await app.press("每页候选 6 个");
  expect(app.texts()).toContain("已生效但未保存：disk full");
  await app.press("返回工作台");
  expect(app.texts()).toContain("编码：host-frame");
  await app.keyboard.press("n");
  expect(app.texts()).toContain("编码：host-framen");
});

test("engine-unavailable apply keeps prior settings and never claims success", async () => {
  const app = await openPreferences({ engineUnavailable: true });
  await app.press("每页候选 6 个");
  expect(app.texts()).toContain("每页候选：8");
  expect(app.texts()).toContain("fixture resources unavailable");
  expect(app.texts()).not.toContain("已生效但未保存");
});

test("explicit reload adopts returned settings and snapshot with one reload call", async () => {
  const app = await openPreferences({
    reloadSettings: {
      inputScheme: "sogou", pageSize: 7, selectionThreshold: 4, candidateOrientation: "vertical",
      candidateHorizontalWidth: 640, showPinyinInCandidates: false,
    },
    reloadSnapshot: { rawInput: "reloaded", preedit: [{ text: "reloaded", kind: 1 }] },
  });
  await app.press("重新读取配置");
  expect(app.texts()).toContain("输入方案：sogou");
  expect(app.texts()).toContain("方案信息：sogou (4)");
  expect(app.texts()).toContain("每页候选：7");
  expect(app.texts()).toContain("主动选词调频次数：4 次");
  expect(app.texts()).toContain("候选方向：vertical");
  expect(app.texts()).toContain("横向宽度：640");
  expect(calls(app, "reloadConfig").length).toBe(1);
  expect(calls(app, "applySettings").length).toBe(0);
  await app.press("返回工作台");
  expect(app.texts()).toContain("编码：reloaded");
});

test("reload errors keep the last returned settings visible", async () => {
  const app = await openPreferences({ reloadError: "bad JSON" });
  await app.press("重新读取配置");
  expect(app.texts()).toContain("配置加载失败：bad JSON");
  expect(app.texts()).toContain("输入方案：quanpin");
  expect(app.texts()).toContain("每页候选：8");
  expect(app.texts()).toContain("主动选词调频次数：1 次");
  expect(calls(app, "reloadConfig").length).toBe(1);
  expect(calls(app, "applySettings").length).toBe(0);
});

test("resource, config and startup errors remain visible while settings stay accessible", async () => {
  const resource = await openPreferences({ resourceError: true });
  expect(resource.texts()).toContain("fixture resources unavailable");
  expect(resource.texts()).toContain("词库路径：fixture.lx");
  expect(resource.shows("每页候选 6 个")).toBe(true);

  const config = await openPreferences({ configError: true });
  expect(config.texts()).toContain("fixture config invalid");
  expect(config.texts()).toContain("输入方案：quanpin");

  const startup = await openPreferences({ infoError: "dictionary SHA mismatch" });
  expect(startup.texts()).toContain("dictionary SHA mismatch");
  expect(startup.texts()).toContain("词库信息不可用");
  expect(startup.shows("每页候选 6 个")).toBe(true);
});
