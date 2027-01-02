import { expect, open, test } from "nsh/test";

async function openPreferences(params: Record<string, unknown> = {}) {
  const { width = 1000, height = 800, ...hostParams } = params;
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows",
    width: Number(width),
    height: Number(height),
    host: {
      params: hostParams,
      handlers: {
        persist: null,
        applySettings: null,
        reloadConfig: null,
        clearLearningStatistics: null,
        clearPersonalExpressions: null,
        configureAi: null,
        setCandidateSlots: null,
        setCloudConsent: null,
        checkCloud: null,
      },
    },
  });
  await app.keyboard.press("ctrl+,");
  return app;
}

function calls(app: Awaited<ReturnType<typeof openPreferences>>, name: string) {
  return app.host.posts().filter((post) => post.name === name);
}

test("preferences location reports a missing file, then requests the saved file", async () => {
  const app = await openPreferences({ observeLocations: true });
  try {
    await app.press("设置分类：高级");
    await app.press("打开配置文件");
    await app.waitFor("无法打开位置：配置文件不存在");
    await app.press("设置分类：中文输入");
    await app.press("输入方式：双拼");
    await app.press("小鹤双拼");
    await app.press("应用输入设置");
    await app.waitFor("输入设置已应用并保存。");
    await app.press("设置分类：高级");
    await app.press("打开配置文件");
    await app.waitFor("已在资源管理器中定位配置文件。");
    expect(calls(app, "persist").map(p => p.data)).toEqual([{ location: "file" }, { location: "file" }]);
  } finally {
    app.dispose();
  }
});

test("preferences location requests only the data directory and reports the result", async () => {
  const app = await openPreferences({ observeLocations: true });
  try {
    await app.press("设置分类：高级");
    await app.press("打开数据目录");
    await app.waitFor("已打开数据目录。");
    expect(calls(app, "persist").map(p => p.data)).toEqual([{ location: "directory" }]);
  } finally {
    app.dispose();
  }
});

test("settings pages expose only existing capabilities", async () => {
  const app = await openPreferences();
  expect(app.shows("清除学习统计")).toBe(true);
  await app.press("设置分类：云服务");
  expect(app.texts()).toContain("AI 与云服务");
  expect(app.texts().join(" ")).toContain("Ctrl + /");
  expect(app.shows("保存 AI 设置")).toBe(true);
  await app.press("设置分类：中文输入");
  expect(app.shows("保存 AI 设置")).toBe(false);
  await app.press("设置分类：统计");
  expect(app.shows("清除学习统计")).toBe(false);
  const before = app.host.posts();
  const controls = app.texts().filter(text => text === "开始本地语音" || text === "确认插入语音");
  await app.press("设置分类：语音输入");
  expect(app.texts()).toContain("按住说话：F8");
  expect(app.texts().filter(text => text === "开始本地语音" || text === "确认插入语音")).toEqual(controls);
  expect(app.host.posts()).toEqual(before);
  await app.press("设置分类：高级");
  expect(app.shows("打开配置文件")).toBe(false);
  await app.press("设置分类：关于");
  expect(app.shows("检查软件更新")).toBe(false);
  app.dispose();
});

test("visiting voice settings preserves the reported state without starting recording", async () => {
  for (const state of [
    { stage: "capturing", recording: true, partial: "本地识别中", error: "", expected: "正在录音" },
    { stage: "failed", recording: false, partial: "", error: "fixture 无可用设备", expected: "失败" },
    { stage: "completed", recording: false, partial: "", finalText: "等待确认的语音", ticket: "fixture-ticket", error: "", expected: "识别完成，等待确认" },
  ]) {
    const app = await openPreferences({ initialVoiceState: state, observeVoice: true });
    const before = app.host.posts();
    await app.press("设置分类：语音输入");
    expect(app.texts()).toContain(`录音状态：${state.expected}`);
    if (state.error) expect(app.texts()).toContain(state.error);
    expect(app.host.posts()).toEqual(before);
    app.dispose();
  }
});

test("voice preferences save controls without starting capture and open permissions explicitly", async () => {
  const app = await openPreferences({ observeVoice: true });
  await app.press("设置分类：语音输入");
  expect(app.texts()).not.toContain("测试：Windows 麦克风设置不可用");
  await app.press("启用语音输入");
  await app.press("id:settings-voice-dismiss");
  await app.press("20 秒");
  const writes = calls(app, "applySettings");
  expect(writes.length).toBe(2);
  expect(JSON.stringify(writes[1])).toContain('"voice":{"enabled":false,"overlayDismissMs":20000}');
  await app.press("打开 Windows 麦克风设置");
  expect(app.texts()).toContain("测试：Windows 麦克风设置不可用");
  expect(JSON.stringify(app.host.posts())).not.toContain("voiceOperation");
  app.dispose();
});

test("AI drafts survive navigation without save consent or secret echo", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.type("云端服务地址", "/unsaved-draft");
  await app.type("API key", "fixture-unsaved-key");
  const endpoint = app.value("云端服务地址");
  const before = app.host.posts();
  await app.press("设置分类：统计");
  await app.press("设置分类：语音输入");
  await app.press("设置分类：云服务");
  expect(app.value("云端服务地址")).toBe(endpoint);
  expect(app.value("API key")).toBe("fixture-unsaved-key");
  expect(app.host.posts()).toEqual(before);
  expect(calls(app, "configureAi").length).toBe(0);
  expect(calls(app, "reloadConfig").length).toBe(0);
  expect(app.texts().join("\n")).not.toContain("fixture-unsaved-key");
  app.dispose();
});

test("statistics confirmations reject external returned settings changes without navigation", async () => {
  for (const action of ["清除学习统计", "清除个人表达"]) {
    const app = await openPreferences({ reloadSettings: { pageSize: 7 } });
    await app.press("设置分类：通用");
    await app.scroll("preferences-page-scroll", 1000);
    await app.press(action);
    expect(app.shows(`确认${action}`)).toBe(true);
    await app.keyboard.press("ctrl+r");
    expect(app.shows(`确认${action}`)).toBe(false);
    expect(app.texts()).toContain("用户词：3 · 计数：8 · n-gram：2 · tick：4");
    app.dispose();
  }
});

test("ten_categories_keep_the_left_sidebar_at_minimum_width", async () => {
  const app = await openPreferences();
  const before = app.host.posts();
  const categories = ["通用", "候选窗口", "中文输入", "模糊音", "云服务", "语音输入", "词库", "统计", "高级", "关于"];
  for (const [width, height] of [[820, 600], [780, 540]]) {
    await app.setViewport(width, height);
    expect(app.shows("设置导航布局：左侧栏")).toBe(true);
    expect(app.shows("设置导航布局：顶部导航")).toBe(false);
    expect(app.texts().filter(text => categories.includes(text)).slice(0, 10)).toEqual(categories);
    expect(app.shows("preferences-page-scroll")).toBe(true);
    for (const category of categories) {
      await app.press(`设置分类：${category}`);
      expect(app.viewStyle(`settings-category-${category}`)?.backgroundColor).toBe("#e2eaf5ff");
      expect(app.shows("保存 AI 设置")).toBe(category === "云服务");
      expect(app.shows("清除学习统计")).toBe(category === "通用");
      if (category === "云服务") {
        await app.scroll("preferences-page-scroll", 1200);
        expect(app.shows("保存 AI 设置")).toBe(true);
      }
    }
  }
  expect(app.host.posts()).toEqual(before);
  app.dispose();
});

test("category_switch_preserves_ai_draft_and_expires_maintenance_confirmation", async () => {
  const app = await openPreferences({ width: 780, height: 540 });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.type("云端模型", "unsaved-model");
  const model = app.value("云端模型");
  await app.press("设置分类：通用");
  await app.scroll("preferences-page-scroll", 1000);
  await app.press("清除学习统计");
  expect(app.shows("确认清除学习统计")).toBe(true);
  await app.press("设置分类：关于");
  await app.press("设置分类：通用");
  expect(app.shows("确认清除学习统计")).toBe(false);
  await app.press("设置分类：云服务");
  expect(app.value("云端模型")).toBe(model);
  expect(calls(app, "configureAi")).toEqual([]);
  expect(calls(app, "clearLearningStatistics")).toEqual([]);
  app.dispose();
});

test("about_reads_build_version", async () => {
  const app = await openPreferences();
  await app.press("设置分类：关于");
  expect(/\d+(\.\d+){2,3}（构建 \d+）/.test(app.texts().join("\n"))).toBe(true);
  expect(app.texts().join("\n")).toContain("灵犀：MIT");
  expect(app.texts()).toContain("当前版本不提供自动更新通道。");
  expect(app.shows("检查软件更新")).toBe(false);
  app.dispose();
});

test("chinese_input_draft_applies_only_on_apply", async () => {
  const app = await openPreferences();
  await app.press("设置分类：中文输入");
  expect(app.shows("双拼方案")).toBe(false);
  await app.press("输入方式：双拼");
  expect(app.shows("双拼方案")).toBe(true);
  await app.press("自然码");
  await app.press("启用简拼");
  expect(calls(app, "applySettings")).toEqual([]);
  await app.press("设置分类：统计");
  await app.press("设置分类：中文输入");
  expect(calls(app, "applySettings")).toEqual([]);
  await app.press("应用输入设置");
  expect(calls(app, "applySettings").length).toBe(1);
  expect(calls(app, "applySettings")[0].data).toMatchObject({
    settings: { inputScheme: "ziranma", jianpinEnabled: false },
  });
  app.dispose();
});

test("scheme choice commits once and displays the host returned scheme", async () => {
  const choices = [["全拼", "quanpin"], ["小鹤双拼", "xiaohe"], ["自然码", "ziranma"], ["微软双拼", "microsoft"], ["搜狗双拼", "sogou"], ["智能 ABC", "abc"], ["拼音加加", "jiajia"], ["紫光双拼", "ziguang"]];
  const app = await openPreferences({ returnedSettings: { inputScheme: "ziranma" } });
  await app.press("设置分类：中文输入");
  for (const [label, code] of choices) {
    const before = calls(app, "applySettings").length;
    if (code === "quanpin") {
      await app.press("输入方式：全拼");
    } else {
      await app.press("输入方式：双拼");
      await app.press(label);
    }
    expect(calls(app, "applySettings").length).toBe(before);
    await app.press("应用输入设置");
    expect(calls(app, "applySettings").length).toBe(before + 1);
    expect(calls(app, "applySettings")[before].data).toMatchObject({ settings: { inputScheme: code } });
    expect(app.texts()).toContain("输入方案：自然码");
  }
  app.dispose();
});

test("fixture binds rewrite consent to the displayed target", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.press("授权云端显式改写");
  await app.press("确认授权当前地址和字段范围");
  expect(JSON.stringify(calls(app, "setCloudConsent"))).toContain("https://api.example.com/v1/chat/completions");
  expect(app.texts()).toContain("云端授权已保存。");
  app.dispose();
});

test("stale confirmation keeps the previous grant", async () => {
  const target = "https://api.example.com/v1/chat/completions";
  const cloudConsent = { origin: "https://api.example.com", target, policyRevision: 1, fieldScope: "previous", granted: true };
  const app = await openPreferences({ aiPreferences: { cloudConsent }, targetAtConsent: "https://api.example.com/new/chat/completions" });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.press("授权云端显式改写");
  await app.press("确认授权当前地址和字段范围");
  expect(JSON.stringify(calls(app, "setCloudConsent"))).toContain(target);
  expect(app.texts()).toContain("保存失败：目的地址已变化；云端发送门保持关闭");
  expect(app.texts()).toContain(`当前授权：${target} · previous`);
  app.dispose();
});

test("IME composition Enter in an AI draft never saves or grants", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  const before = app.host.posts();
  await app.compose("云端模型", "测试");
  await app.keyboard.press("Enter");
  await app.compose("云端模型", "");
  expect(app.host.posts()).toEqual(before);
  expect(calls(app, "configureAi").length).toBe(0);
  app.dispose();
});

test("theme and category navigation preserve values and pending errors", async () => {
  const app = await openPreferences({ aiSaveError: "第一行保存失败\n第二行不可丢失" });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.type("云端模型", "-draft");
  const value = app.value("云端模型");
  await app.press("保存 AI 设置");
  for (const [width, height] of [[780, 540], [820, 600]]) {
    await app.setViewport(width, height);
    for (const scheme of ["dark", "light"] as const) {
      await app.setColorScheme(scheme);
      await app.press("设置分类：词库");
      expect(app.texts().join("\n")).not.toContain("第一行保存失败");
      await app.press("设置分类：云服务");
      expect(app.texts().join("\n")).toContain("第一行保存失败\n第二行不可丢失");
      expect(app.value("云端模型")).toBe(value);
      expect(app.viewStyle("settings-category-云服务")?.backgroundColor).toBe(scheme === "dark" ? "#303945ff" : "#e2eaf5ff");
    }
  }
  app.dispose();
});

test("settings switches color only their track and keep visible labels", async () => {
  const app = await openPreferences();
  await app.press("设置分类：中文输入");
  expect(app.viewStyle("启用简拼")?.backgroundColor).not.toBe("#0a64d8ff");
  await app.press("启用简拼");
  expect(app.texts()).toContain("启用简拼");
  expect(calls(app, "applySettings")).toEqual([]);
  app.dispose();
});

test("mounted Preferences responds to system color scheme without losing category", async () => {
  const app = await openPreferences();
  await app.setColorScheme("light");
  await app.press("设置分类：词库");
  const light = app.viewStyle("preferences-surface")?.backgroundColor;
  expect(light).toBe("#f7f7f7ff");
  await app.setColorScheme("dark");
  expect(app.viewStyle("preferences-surface")?.backgroundColor).toBe("#202020ff");
  expect(app.texts()).toContain("当前基础词库：默认基础词库");
  await app.setColorScheme("light");
  expect(app.viewStyle("preferences-surface")?.backgroundColor).toBe(light);
  app.dispose();
});

test("dictionary maintenance controls use actual library values and separate learning confirmations", async () => {
  const app = await openPreferences({ width: 640, height: 800, dictionaryOperationUnsaved: true });
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("当前基础词库：默认基础词库");
  expect(app.texts().join(" ")).not.toContain("bundled-base");
  expect(app.texts().join(" ")).not.toContain("quanpin (0)");
  await app.press("词库诊断信息");
  expect(app.texts()).toContain("Bundled base · base · bundled-base");
  expect(app.texts()).toContain("大小：1024 bytes · SHA-256：fixture-base-sha");
  expect(app.texts()).toContain("Bundled domain · extension · bundled-domain");
  await app.press("选择基础词库 bundled-base");
  expect(app.texts()).toContain("当前基础词库：默认基础词库");
  expect(app.texts()).toContain("词库操作：已生效但未保存");
  await app.press("启用扩展词库 bundled-domain");
  expect(app.texts()).toContain("当前扩展词库：无");
  expect(app.texts()).toContain("导出");

  await app.press("设置分类：通用");
  await app.scroll("preferences-page-scroll", 1000);
  expect(app.texts()).toContain("用户词：3 · 计数：8 · n-gram：2 · tick：4");
  await app.press("清除学习统计");
  expect(app.texts().join("\n")).toContain("确认清除学习统计？");
  await app.press("取消清除学习统计");
  await app.press("清除个人表达");
  expect(app.texts().join("\n")).toContain("确认清除个人表达？");
  await app.press("确认清除个人表达");
  expect(app.texts()).toContain("用户词：3 · 计数：8 · n-gram：2 · tick：4");
  await app.press("清除学习统计");
  await app.press("确认清除学习统计");
  expect(app.texts()).toContain("用户词：3 · 计数：0 · n-gram：0 · tick：0");
});
test("dictionary save retry reports success without reapplying the active base", async () => {
  const app = await openPreferences({ dictionarySelectionSaveRetry: true });
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("当前基础词库：默认基础词库");

  await app.press("选择基础词库 bundled-base");

  expect(app.texts()).toContain("当前基础词库：默认基础词库");
  expect(app.texts()).toContain("词库操作：已保存");
});

test("statistics confirmations expire on navigation and state changes", async () => {
  const app = await openPreferences();
  await app.scroll("preferences-page-scroll", 1000);
  await app.press("清除学习统计");
  expect(app.texts().join("\n")).toContain("确认清除学习统计？");
  await app.scroll("preferences-page-scroll", -1000);
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  expect(app.texts().join("\n")).not.toContain("确认清除学习统计？");

  await app.press("设置分类：通用");
  await app.scroll("preferences-page-scroll", 1000);
  await app.press("清除个人表达");
  await app.press("设置分类：词库");
  await app.press("设置分类：通用");
  expect(app.texts().join("\n")).not.toContain("确认清除个人表达？");
  expect(app.texts()).toContain("用户词：3 · 计数：8 · n-gram：2 · tick：4");
});
test("candidate count persists across orientations", async () => {
  const app = await openPreferences();
  await app.press("设置分类：候选窗口");
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
  await app.press("id:settings-page-size");
  await app.press("5 个");
  expect(calls(app, "applySettings")[0].data).toMatchObject({ settings: { pageSize: 5 } });

  await app.press("设置分类：候选窗口");
  await app.press("id:settings-orientation");
  await app.press("竖排");
  expect(calls(app, "applySettings")[1].data).toMatchObject({ settings: { candidateOrientation: "vertical", pageSize: 5 } });
  await app.press("设置分类：通用");
  await app.press("设置分类：候选窗口");
  expect(app.shows("label:本地候选数：5 个")).toBe(true);
  await app.press("id:settings-page-size");
  await app.press("8 个");
  expect(calls(app, "applySettings")[2].data).toMatchObject({ settings: { pageSize: 8 } });
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
});

test("general settings show compact choices and one learning label", async () => {
  const app = await openPreferences();
  expect(app.texts()).not.toContain("本地候选数");
  expect(app.texts()).toContain("主动选词调频次数");
  expect(app.texts()).toContain("2 次");
  expect(app.texts()).not.toContain("5 个");
  expect(app.texts()).not.toContain("4 次");
  expect(app.texts().filter((value) => value === "暂停学习")).toHaveLength(1);
  expect(app.texts().some((value) => value.startsWith("暂停学习："))).toBe(false);
  expect(app.shows("label:主动选词调频次数：2 次")).toBe(true);

  await app.press("设置分类：候选窗口");
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
  await app.press("id:settings-page-size");
  for (const size of [5, 6, 7, 8]) expect(app.shows(`${size} 个`)).toBe(true);
  await app.keyboard.press("ArrowUp");
  await app.keyboard.press("Escape");
  expect(app.shows("5 个")).toBe(false);
  await app.press("设置分类：通用");
  await app.press("id:settings-selection-threshold");
  for (const threshold of [1, 2, 3, 4]) expect(app.shows(`${threshold} 次`)).toBe(true);
  expect(app.shows("关闭")).toBe(true);
  await app.press("2 次");
  expect(app.shows("4 次")).toBe(false);
  expect(calls(app, "applySettings")).toHaveLength(0);
});

test("preferences categories are navigable", async () => {
  const app = await openPreferences();
  for (const category of [
    "设置分类：通用", "设置分类：候选窗口", "设置分类：中文输入", "设置分类：模糊音", "设置分类：云服务", "设置分类：语音输入", "设置分类：词库", "设置分类：统计",
  ]) expect(app.shows(category)).toBe(true);
  await app.press("设置分类：中文输入");
  expect(app.shows("输入方式：全拼")).toBe(true);
  await app.press("输入方式：双拼");
  for (const label of [
    "小鹤双拼", "自然码", "微软双拼",
    "搜狗双拼", "智能 ABC", "拼音加加", "紫光双拼",
  ]) expect(app.texts()).toContain(label);

  await app.press("设置分类：模糊音");
  expect(app.texts()).toContain("声母");
  expect(app.texts()).toContain("韵母");
  for (const label of [
    "z ↔ zh", "c ↔ ch", "s ↔ sh", "n ↔ l", "f ↔ h", "r ↔ l",
    "an ↔ ang", "en ↔ eng", "in ↔ ing", "ian ↔ iang", "uan ↔ uang",
  ]) expect(app.texts()).toContain(label);

  await app.press("设置分类：通用");
  expect(app.shows("主动选词调频次数")).toBe(true);
  expect(app.texts()).toContain("暂停学习");
  expect(app.texts()).toContain("2 次");
  expect(app.texts()).toContain("修改后从下一次组合开始生效");
  expect(app.shows("主动选词调频次数")).toBe(true);
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("显示拼音");
  await app.press("设置分类：词库");
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("词库路径：fixture.lx");
  await app.press("词库诊断信息");
  expect(app.texts()).toContain("方案信息：quanpin (0)");
  expect(app.texts()).toContain("词条：10 · 键数：2");
  expect(app.texts()).toContain("语言模型：有 · 学习器：有");

  const text = app.texts().join("\n");
  expect(text).not.toContain("API key");
  expect(text).not.toContain("TSF");
  expect(text).not.toContain("剪贴板");
});

test("slotChangePreservesDraft", async () => {
  const app = await openPreferences({
    aiPreferences: {
      hasCloudKey: true,
      cloudConsent: { origin: "https://api.example.com", policyRevision: 3, fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context", granted: true },
    },
  });
  await app.press("设置分类：云服务");
  for (const label of ["启用 AI", "启用 AI 候选增强", "AI 模式：本地", "AI 模式：云端", "启用自动句界纠错", "本地服务地址"]) {
    expect(app.shows(label)).toBe(true);
  }
  expect(app.texts().join("\n")).not.toContain("api-key-secret");

  await app.press("AI 模式：云端");
  expect(app.shows("云端服务地址")).toBe(true);
  expect(app.texts().join("\n")).toContain("密钥：已配置（不回显）");
  expect(app.viewStyle("保存 AI 设置")?.backgroundColor).toBeTruthy();
  await app.type("API key", "fixture-secret-value");
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-candidate-slots");
  await app.press("1 个");
  expect(calls(app, "configureAi").length).toBe(0);
  expect(calls(app, "checkCloud").length).toBe(0);
  expect(calls(app, "setCandidateSlots")[0].data).toEqual({ slots: 1 });
  await app.press("设置分类：云服务");
  await app.press("启用自动句界纠错");
  await app.press("保存 AI 设置");

  const saved = calls(app, "configureAi").at(-1);
  expect(saved?.data).toMatchObject({ provider: "cloud", replacementSlots: 1, l3AutoConsent: true, cloudKeyAction: "replace", cloudKeyProvided: true });
  expect(JSON.stringify(saved?.data)).not.toContain("fixture-secret-value");
  expect(app.texts().join("\n")).not.toContain("fixture-secret-value");
  expect(app.texts()).toContain("AI 设置已保存。");
  expect(app.texts()).toContain("密钥：已配置（不回显）");
});

test("L2 save uses response speed without saving the cloud draft", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  const savedEndpoint = app.value("云端服务地址");
  await app.type("云端服务地址", "/unsaved");
  const draftEndpoint = app.value("云端服务地址");
  await app.type("API key", "fixture-cloud-draft");
  await app.press("AI 响应速度：深度");
  await app.press("保存候选增强设置");

  expect(calls(app, "configureAi").at(-1)?.data).toMatchObject({
    responseSpeed: "deep", cloudEndpoint: savedEndpoint, cloudKeyAction: "keep", cloudKeyProvided: false,
  });
  expect(app.value("云端服务地址")).toBe(draftEndpoint);
  expect(app.texts()).toContain("候选增强设置已保存。");
  await app.press("保存 AI 设置");
  expect(calls(app, "configureAi").at(-1)?.data).toMatchObject({
    responseSpeed: "deep", cloudEndpoint: draftEndpoint, cloudKeyAction: "replace", cloudKeyProvided: true,
  });
});

test("editing the cloud endpoint clears a pending replacement before save", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  await app.type("API key", "fixture-cloud-draft");
  await app.type("云端服务地址", "/other");
  expect(app.value("API key")).toBe("");
  await app.press("保存 AI 设置");
  expect(calls(app, "configureAi").at(-1)?.data).toMatchObject({ cloudKeyAction: "keep", cloudKeyProvided: false });
});

test("AI settings report native save failures and explicit key clearing", async () => {
  const app = await openPreferences({ aiPreferences: { hasCloudKey: true }, aiSaveError: "磁盘只读" });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.press("清除已保存的 API key");
  expect(app.texts()).toContain("保存后清除密钥");
  await app.press("保存 AI 设置");
  expect(calls(app, "configureAi").at(-1)?.data).toMatchObject({ cloudKeyAction: "clear", cloudKeyProvided: false });
  expect(app.texts().join("\n")).toContain("保存失败：磁盘只读");
  expect(app.texts().join("\n")).not.toContain("fixture-secret-value");
});

test("Chinese input exposes host-returned English and Emoji availability and source toggles", async () => {
  const app = await openPreferences({
    supplementalSources: {
      english: { available: false, enabled: false, path: "", error: "English resource is missing" },
      emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
      pending: false,
      pendingMessage: "",
    },
  });
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("英文候选");
  expect(app.texts()).toContain("英文候选：不可用 · 已停用");
  expect(app.texts()).toContain("缺少英文词库，请在词库页检查更新。");
  expect(app.texts()).toContain("Emoji 候选：可用 · 已启用");
  await app.press("Emoji 候选");
  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(1);
  expect(applied[0].data).toMatchObject({ settings: { emojiCandidatesEnabled: false } });
});
test("Chinese input exposes all mode switch choices and returned settings", async () => {
  const app = await openPreferences({
    returnedSettings: { inputModeSwitchKey: "capsLock" },
    reloadError: "配置暂不可用",
    saveError: "磁盘只读",
  });
  await app.press("设置分类：中文输入");
  for (const label of ["Shift", "Control", "Caps Lock", "已禁用"]) expect(app.texts()).toContain(label);
  expect(app.texts().join("\n")).toContain("Caps Lock 选择会同时切换中英文模式");
  for (const [label, value] of [["Shift", "shift"], ["Control", "control"], ["Caps Lock", "capsLock"], ["已禁用", "disabled"]] as const) {
    await app.press(`中英文切换键 ${label}`);
    expect(calls(app, "applySettings").at(-1)?.data).toMatchObject({ settings: { inputModeSwitchKey: value } });
    expect(app.accessibility("中英文切换键 Caps Lock")?.selected).toBe(true);
    expect(app.texts().join("\n")).toContain("已生效但未保存：磁盘只读");
  }
  await app.keyboard.press("ctrl+r");
  expect(app.texts().join("\n")).toContain("配置加载失败：配置暂不可用");
  expect(app.accessibility("中英文切换键 Caps Lock")?.selected).toBe(true);
});

test("supplemental pending status refreshes after an idle action without changing snapshot errors", async () => {
  const app = await openPreferences({
    supplementalSources: {
      english: { available: false, enabled: false, path: "", error: "等待空闲加载" },
      emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
      pending: true,
      pendingMessage: "输入完成后加载英文词库",
    },
    sourceAfterKey: {
      english: { available: true, enabled: true, path: "english-words.tsv", error: "" },
      emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
      pending: false,
      pendingMessage: "",
    },
  });
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入完成后加载英文词库");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("下一页");
  await app.keyboard.press("ctrl+,");
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("英文候选：可用 · 已启用");
  expect(app.texts()).not.toContain("输入完成后加载英文词库");
  expect(app.texts()).not.toContain("fixture resources unavailable");
});
test("only the active category is mounted and navigation has no host side effects", async () => {
  const app = await openPreferences();
  expect(app.shows("主动选词调频次数")).toBe(true);
  expect(app.shows("输入方式：全拼")).toBe(false);
  expect(app.shows("z ↔ zh")).toBe(false);
  expect(app.shows("词库路径：fixture.lx")).toBe(false);

  await app.press("设置分类：候选窗口");
  expect(app.shows("横排")).toBe(true);
  expect(app.shows("横向候选宽度")).toBe(true);
  expect(app.shows("主动选词调频次数")).toBe(false);
  await app.press("设置分类：中文输入");
  expect(app.shows("输入方式：全拼")).toBe(true);
  expect(app.shows("横排")).toBe(false);
  await app.press("设置分类：模糊音");
  expect(app.shows("z ↔ zh")).toBe(true);
  expect(app.shows("输入方式：全拼")).toBe(false);
  await app.press("设置分类：词库");
  expect(app.shows("词库路径：fixture.lx")).toBe(true);
  expect(app.shows("z ↔ zh")).toBe(false);
  expect(calls(app, "applySettings").length).toBe(0);
  expect(calls(app, "reloadConfig").length).toBe(0);
});

test("category selection survives settings operations and resets after reentry", async () => {
  const app = await openPreferences({ saveError: "disk full", reloadSettings: { pageSize: 7 } });
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  await app.press("设置分类：模糊音");
  expect(calls(app, "applySettings").length).toBe(1);
  expect(app.shows("z ↔ zh")).toBe(true);
  expect(app.texts()).toContain("保存失败：disk full");
  await app.keyboard.press("ctrl+r");
  expect(calls(app, "reloadConfig").length).toBe(1);
  expect(app.shows("z ↔ zh")).toBe(true);
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("7 个");
  await app.press("设置分类：通用");

  await app.keyboard.press("ctrl+shift+p");
  await app.keyboard.press("ctrl+,");
  expect(app.shows("主动选词调频次数")).toBe(true);
  expect(app.shows("z ↔ zh")).toBe(false);
});

test("category navigation leaves composition and commit unchanged", async () => {
  const app = await openPreferences();
  await app.press("设置分类：候选窗口");
  await app.press("设置分类：模糊音");
  await app.press("设置分类：词库");
  expect(calls(app, "applySettings").length).toBe(0);
  await app.keyboard.press("ctrl+shift+p");
  expect(app.shows("拼音输入框")).toBe(true);
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("已提交：—");
});

test("dictionary list keeps long identities and many entries in the production page", async () => {
  const entries = [
    { id: "base-long-identity", role: "base" as const, displayName: "Base long identity", path: "C:/dictionaries/base-long-identity.lx", byteLength: 12, sha256: "base-sha", entryCount: 1, keyCount: 1, bundled: false, available: true, error: null },
    ...Array.from({ length: 12 }, (_, index) => ({
      id: `extension-${index}-with-a-long-stable-identity`, role: "extension" as const,
      displayName: `Extension ${index} with a long display name`,
      path: `C:/Users/lingxi/Application Data/dictionaries/private/extension-${index}-with-a-long-path.lx`,
      byteLength: 100 + index, sha256: `sha-${index}`, entryCount: index + 1, keyCount: 1,
      bundled: false, available: true, error: null,
    })),
  ];
  const app = await openPreferences({ width: 640, height: 800, dictionaryLibrary: {
    entries, effectiveBaseId: entries[0].id, enabledExtensionIds: entries.slice(1, 4).map((entry) => entry.id),
    pendingDesiredBaseId: null, pendingEnabledExtensionIds: [], pendingMessage: "等待空闲应用", libraryError: "词库校验失败：状态文件不可用\n请稍后重试",
  }});
  await app.press("设置分类：词库");
  await app.press("词库诊断信息");
  expect(app.texts()).toContain("Base long identity · base · base-long-identity");
  expect(app.texts()).toContain("Extension 11 with a long display name · extension · extension-11-with-a-long-stable-identity");
  expect(app.texts().join("\n")).toContain("C:/Users/lingxi/Application Data/dictionaries/private/extension-11-with-a-long-path.lx");
  expect(app.texts().join("\n")).toContain("词库校验失败：状态文件不可用\n请稍后重试");
  await app.press("设置分类：通用");
  await app.press("设置分类：词库");
  expect(app.texts().join("\n")).toContain("词库校验失败：状态文件不可用\n请稍后重试");
});
test("long dictionary paths and multiline info errors remain readable at both layouts", async () => {
  const dictionaryPath = "C:/Users/lingxi/Application Data/dictionaries/production/zh-Hans/domain-super-long-name.lx";
  const infoError = "词库校验失败：签名不匹配\n请重新安装词库后重试";
  const sourceReason = "英文词库加载失败：路径过长且资源校验信息需要完整显示\n请检查安装目录后重试";
  for (const width of [1000, 640]) {
    const pathApp = await openPreferences({ width, height: 800, dictionaryPath });
    await pathApp.press("设置分类：词库");
    expect(pathApp.texts()).toContain(`词库路径：${dictionaryPath}`);

    const sourceApp = await openPreferences({
      width,
      height: 800,
      supplementalSources: {
        english: { available: false, enabled: false, path: "", error: sourceReason },
        emoji: { available: true, enabled: true, path: "emoji-annotations.tsv", error: "" },
        pending: false,
        pendingMessage: "",
      },
    });
    await sourceApp.press("设置分类：中文输入");
    expect(sourceApp.texts()).toContain(sourceReason);

    const errorApp = await openPreferences({ width, height: 800, infoError });
    await errorApp.press("设置分类：词库");
    expect(errorApp.texts()).toContain(infoError);
  }
});

test("narrow category navigation keeps adaptive candidate controls usable", async () => {
  const app = await openPreferences({ width: 640, height: 800 });
  await app.press("设置分类：候选窗口");
  expect(app.shows("横向候选宽度")).toBe(true);
  await app.drag("横向候选宽度", { x: 40 });
  expect(calls(app, "applySettings").length).toBe(1);
});

test("selection threshold defaults to two and preserves each reloaded value", async () => {
  for (const value of [0, 1, 2, 3, 4, -1, 5, 2.5, "1", null]) {
    const app = await openPreferences({ missingThreshold: true, reloadSettings: { selectionThreshold: value } });
    expect(app.shows("label:主动选词调频次数：2 次")).toBe(true);
    await app.keyboard.press("ctrl+r");
    const expected = typeof value === "number" && [0, 1, 2, 3, 4].includes(value) ? value : 2;
    const label = expected === 0 ? "关闭" : `${expected} 次`;
    expect(app.shows(`label:主动选词调频次数：${label}`)).toBe(true);
    expect(calls(app, "applySettings").length).toBe(0);
    app.dispose();
  }
});

test("selection threshold adopts the reloaded value without an extra write", async () => {
  const app = await openPreferences({ reloadSettings: { selectionThreshold: 2 } });
  await app.press("id:settings-selection-threshold");
  await app.press("1 次");
  expect(app.shows("label:主动选词调频次数：1 次")).toBe(true);
  await app.keyboard.press("ctrl+r");
  expect(app.shows("label:主动选词调频次数：2 次")).toBe(true);
  expect(calls(app, "reloadConfig")).toHaveLength(1);
  expect(calls(app, "applySettings")).toHaveLength(1);
  app.dispose();
});

test("selection threshold offers 关闭 for 0 and labels it in the field", async () => {
  const app = await openPreferences({ returnedSettings: { selectionThreshold: 0 } });
  await app.press("id:settings-selection-threshold");
  await app.press("关闭");
  expect(calls(app, "applySettings")[0].data).toMatchObject({ count: 1, settings: { selectionThreshold: 0 } });
  expect(app.shows("label:主动选词调频次数：关闭")).toBe(true);
  expect(app.shows("0 次")).toBe(false);
});

test("selection threshold submits once and renders the host-returned value", async () => {
  const app = await openPreferences({ returnedSettings: { selectionThreshold: 2 } });
  await app.press("id:settings-selection-threshold");
  await app.press("3 次");
  expect(app.shows("label:主动选词调频次数：2 次")).toBe(true);
  expect(calls(app, "applySettings").length).toBe(1);
  expect(calls(app, "applySettings")[0].data).toMatchObject({
    count: 1, settings: { selectionThreshold: 3 },
  });
  expect(app.texts()).toContain("2 次");
  expect(app.texts()).not.toContain("3 次");
});

test("scheme and page size submit once and render returned settings instead of requested values", async () => {
  const app = await openPreferences({
    returnedSettings: { inputScheme: "ziranma", pageSize: 5 },
  });
  await app.press("设置分类：中文输入");
  await app.press("输入方式：双拼");
  await app.press("小鹤双拼");
  await app.press("应用输入设置");
  expect(app.texts()).toContain("输入方案：自然码");
  expect(app.texts()).not.toContain("输入方案：小鹤双拼");
  await app.press("设置分类：词库");
  await app.press("词库诊断信息");
  expect(app.texts()).toContain("方案信息：ziranma (2)");
  expect(calls(app, "applySettings").length).toBe(1);
  expect(calls(app, "applySettings")[0].data).toMatchObject({
    count: 1, settings: { inputScheme: "xiaohe" },
  });

  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  expect(app.shows("label:本地候选数：5 个")).toBe(true);
  expect(app.texts()).toContain("5 个");
  expect(app.texts()).not.toContain("6 个");
  expect(calls(app, "applySettings").length).toBe(2);
  expect(calls(app, "applySettings")[1].data).toMatchObject({
    count: 2, settings: { pageSize: 6 },
  });
  await app.keyboard.press("ctrl+,");
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入方案：自然码");
});

test("boolean and orientation controls each make one typed host call", async () => {
  const app = await openPreferences();
  await app.press("设置分类：中文输入");
  await app.press("启用简拼");
  await app.press("应用输入设置");
  await app.press("设置分类：通用");
  await app.press("暂停学习");
  expect(app.texts().filter((value) => value === "暂停学习")).toHaveLength(1);
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-orientation");
  await app.press("竖排");
  expect(app.texts()).toContain("竖排");
  await app.press("显示拼音");
  expect(app.texts()).toContain("显示拼音");

  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(4);
  expect(applied[0].data).toMatchObject({ settings: { jianpinEnabled: false } });
  expect(applied[1].data).toMatchObject({ settings: { learningPaused: false } });
  expect(applied[2].data).toMatchObject({ settings: { candidateOrientation: "vertical" } });
  expect(applied[3].data).toMatchObject({ settings: { showPinyinInCandidates: false } });
});

test("all eleven fuzzy switches preserve the native bit mapping", async () => {
  const app = await openPreferences();
  await app.press("设置分类：模糊音");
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
  await app.press("设置分类：候选窗口");
  await app.drag("横向候选宽度", { x: 40 });

  const applied = calls(app, "applySettings");
  expect(applied.length).toBe(1);
  expect(applied[0].data).toMatchObject({ count: 1 });
  const submitted = applied[0].data as { settings: { candidateHorizontalWidth: number } };
  const submittedWidth = submitted.settings.candidateHorizontalWidth;
  expect(submittedWidth).not.toBe(398);
  expect(app.texts()).toContain(String(submittedWidth));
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
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  expect(app.texts()).toContain("保存失败：disk full");
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("编码：host-frame");
  await app.keyboard.press("n");
  expect(app.texts()).toContain("编码：host-framen");
});

test("engine-unavailable apply keeps prior settings and never claims success", async () => {
  const app = await openPreferences({ engineUnavailable: true });
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  expect(app.texts()).toContain("8 个");
  expect(app.texts()).toContain("fixture resources unavailable");
  expect(app.texts()).not.toContain("已生效但未保存");
});

test("a change refused during the first download leaves no message once the dictionary is loaded", async () => {
  const app = await openPreferences({ resourceError: true, firstInstall: true });
  const banner = () => app.texts().filter((text) => /unavailable/.test(text));
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("6 个");
  expect(banner()).toEqual(["fixture resources unavailable"]);
  await app.press("设置分类：词库");
  await app.press("立即检查");
  expect(app.texts()).toContain("词库已就绪");
  expect(banner()).toEqual([]);
});

test("explicit reload adopts returned settings and snapshot with one reload call", async () => {
  const app = await openPreferences({
    reloadSettings: {
      inputScheme: "sogou", pageSize: 7, selectionThreshold: 4, candidateOrientation: "vertical",
      candidateHorizontalWidth: 640, showPinyinInCandidates: false,
    },
    reloadSnapshot: { rawInput: "reloaded", preedit: [{ text: "reloaded", kind: 1 }] },
  });
  await app.keyboard.press("ctrl+r");
  expect(calls(app, "reloadConfig").length).toBe(1);
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入方案：搜狗双拼");
  await app.press("设置分类：词库");
  await app.press("词库诊断信息");
  expect(app.texts()).toContain("方案信息：sogou (4)");
  await app.press("设置分类：通用");
  expect(app.texts()).toContain("4 次");
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("7 个");
  expect(app.texts()).toContain("竖排");
  expect(app.texts()).toContain("640");
  expect(calls(app, "applySettings").length).toBe(0);
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("编码：reloaded");
});

test("reload errors keep the last returned settings visible", async () => {
  const app = await openPreferences({ reloadError: "bad JSON" });
  await app.keyboard.press("ctrl+r");
  expect(app.texts()).toContain("配置加载失败：bad JSON");
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入方案：全拼");
  await app.press("设置分类：通用");

  expect(app.texts()).toContain("2 次");
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("8 个");
  expect(calls(app, "reloadConfig").length).toBe(1);
  expect(calls(app, "applySettings").length).toBe(0);
});

test("resource, config and startup errors remain visible while settings stay accessible", async () => {
  const resource = await openPreferences({ resourceError: true });
  expect(resource.texts()).toContain("fixture resources unavailable");
  await resource.press("设置分类：词库");
  expect(resource.texts()).toContain("词库路径：fixture.lx");
  await resource.press("设置分类：通用");
  expect(resource.shows("主动选词调频次数")).toBe(true);

  const config = await openPreferences({ configError: true });
  expect(config.texts()).toContain("fixture config invalid");
  await config.press("设置分类：中文输入");
  expect(config.texts()).toContain("输入方案：全拼");

  const startup = await openPreferences({ infoError: "dictionary SHA mismatch" });
  expect(startup.texts()).toContain("dictionary SHA mismatch");
  await startup.press("设置分类：词库");
  expect(startup.texts()).toContain("词库信息不可用");
  await startup.press("设置分类：通用");
  expect(startup.shows("主动选词调频次数")).toBe(true);
});

// Catches losing a failed AI save when navigating away from its form.
test("AI save errors survive category navigation without echoing replacement keys", async () => {
  const app = await openPreferences({ aiSaveError: "磁盘只读" });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.type("API key", "replacement-canary");
  await app.press("保存 AI 设置");
  await app.press("设置分类：词库");
  expect(app.texts().join(" · ")).not.toContain("保存失败：磁盘只读");
  await app.press("设置分类：云服务");
  expect(app.texts().join(" · ")).toContain("保存失败：磁盘只读");
  expect(app.texts().join(" · ")).not.toContain("replacement-canary");
});
// Catches conflating saving a key with a purpose-specific cloud grant.
test("cloud consent is a separate origin and exact-purpose action", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  expect(app.shows("授权云端候选增强")).toBe(true);
  expect(app.shows("授权云端自动纠错")).toBe(true);
  expect(app.shows("授权云端显式改写")).toBe(true);
  expect(app.texts().join(" · ")).toContain("cloud-rewrite-v1:produced-text");
});

test("native Preferences accepts keyboard and pointer input on the compact rows", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 640, height: 800 });
  await app.press("加载真实原生宿主");
  await app.waitFor("设置分类：候选窗口", { timeout: 20000 });
  await app.press("设置分类：候选窗口");
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
  await app.press("id:settings-page-size");
  await app.keyboard.press("ArrowUp");
  await app.keyboard.press("Escape");
  expect(app.texts()).toContain("8 个");
  expect(app.shows("5 个")).toBe(false);
  await app.keyboard.press("Enter");
  await app.keyboard.press("ArrowUp");
  await app.keyboard.press("Enter");
  expect(app.texts()).toContain("7 个");
  expect(app.shows("8 个")).toBe(false);
  await app.press("设置分类：通用");
  await app.press("id:settings-selection-threshold");
  await app.press("4 次");
  expect(app.texts()).toContain("4 次");
  expect(app.shows("1 次")).toBe(false);
  await app.press("暂停学习");
  await app.press("设置分类：候选窗口");

  expect(app.texts()).toContain("7 个");
  await app.press("设置分类：通用");
  expect(app.texts()).toContain("4 次");
});

test("production AI Preferences save and grant use the real generated native host", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 640, height: 800 });
  await app.press("加载真实原生宿主");
  await app.waitFor("设置分类：云服务", { timeout: 20000 });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.clear("云端服务地址");
  await app.type("云端服务地址", "http://api.example.com/v1");
  await app.type("API key", "synthetic-ui-only-key");
  await app.press("保存 AI 设置");
  expect(app.texts().join(" · ")).toContain("保存失败：云端 URL 无效");
  expect(app.texts().join(" · ")).toContain("请重新输入");
  expect(app.texts().join(" · ")).not.toContain("synthetic-ui-only-key");
  await app.clear("云端服务地址");
  await app.type("云端服务地址", "https://api.deepseek.com");
  await app.type("API key", "synthetic-ui-only-key");
  await app.press("保存 AI 设置");
  expect(app.texts()).toContain("AI 设置已保存。");
  expect(app.value("云端服务地址")).toBe("https://api.deepseek.com");
  expect(app.texts().join(" · ")).toContain("密钥：已配置（不回显）");
  expect(app.texts().join(" · ")).not.toContain("synthetic-ui-only-key");
  await app.press("授权云端显式改写");
  await app.press("确认授权当前地址和字段范围");
  expect(app.texts()).toContain("云端授权已保存。");
  expect(app.texts().join(" · ")).toContain("cloud-rewrite-v1:produced-text");
  await app.press("设置分类：词库");
  expect(app.texts()).not.toContain("云端授权已保存。");
  await app.press("设置分类：云服务");
  expect(app.texts()).toContain("云端授权已保存。");
});

test("real native AI persistence failures stay on the cloud page", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", {
    platform: "windows", width: 820, height: 600,
    host: { params: { saveFailure: true } },
  });
  await app.press("加载真实原生宿主");
  await app.waitFor("设置分类：云服务", { timeout: 20000 });
  await app.press("设置分类：云服务");
  await app.press("AI 模式：云端");
  await app.type("API key", "synthetic-failed-key");
  await app.scroll("preferences-page-scroll", 800);
  await app.press("保存 AI 设置");
  for (const category of ["通用", "候选窗口", "中文输入", "模糊音", "语音输入", "词库", "统计", "高级", "关于"]) {
    await app.press(`设置分类：${category}`);
    expect(app.texts().join(" · ")).not.toContain("保存失败：");
    expect(app.texts().join(" · ")).not.toContain("synthetic-failed-key");
  }
  await app.press("设置分类：云服务");
  await app.scroll("preferences-page-scroll", 800);
  expect(app.texts().join(" · ")).toContain("保存失败：");
  expect(app.texts().join(" · ")).not.toContain("synthetic-failed-key");
});

test("auxiliary switches changed one after the other are all kept", async () => {
  const app = await openPreferences({ height: 2400 });
  await app.press("设置分类：中文输入");
  await app.press("启用辅助码");
  await app.press("显示辅助码注释");
  await app.press("辅助码触发键 /");
  const saved = calls(app, "applySettings").map((post) => (post.data as { settings: { auxiliary: unknown } }).settings.auxiliary);
  expect(saved.at(-1)).toEqual({ enabled: true, trigger: "/", showAnnotations: true, keepEmpty: true });
  app.dispose();
});

for (const label of ["日期与时间候选", "启用辅助码"]) {
  test(`${label} keeps the keyboard focus after it changes`, async () => {
    const app = await openPreferences({ height: 2400 });
    await app.press("设置分类：中文输入");
    const focused = () => Boolean(app.viewStyle(label)?.borderWidths);
    for (let index = 0; index < 80 && !focused(); index++) await app.keyboard.press("Tab");
    expect(focused()).toBe(true);
    await app.keyboard.press("space");
    await app.keyboard.press("space");
    expect(calls(app, "applySettings").length).toBe(2);
    app.dispose();
  });
}

test("auxiliary tables download from the input page, then are selected on the dictionary page", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 1000, height: 2400,
    host: {
      params: { auxiliaryTables: true, returnedSettings: { auxiliary: { enabled: true, trigger: ";", showAnnotations: false, keepEmpty: true } } },
      handlers: { applySettings: null, dictionaryResourceCommand: null },
    },
  });
  await app.keyboard.press("ctrl+,");
  await app.press("设置分类：中文输入");
  await app.press("启用辅助码");
  await app.press("下载笔画码表");
  expect(app.host.posts().filter((post) => post.name === "dictionaryResourceCommand").map((post) => post.data))
    .toEqual([{ action: "download", id: "builtin-strokes" }]);
  expect(app.texts()).toContain("没有可用的已选辅助词库。");

  await app.press("设置分类：词库");
  expect(app.texts()).toContain("笔画 · 官方 · 3 条 · 2.0 KB · 可用");
  await app.press("查看许可证 笔画");
  expect(app.texts()).toContain("builtin-strokes 许可证全文");
  await app.press("选择辅助词库 笔画");
  expect(app.texts()).toContain("笔画 · 官方 · 3 条 · 2.0 KB · 使用中");

  // A pending removal does not survive leaving the page.
  await app.press("删除 笔画");
  expect(app.shows("确认删除 笔画")).toBe(true);
  await app.press("设置分类：通用");
  await app.press("设置分类：词库");
  expect(app.shows("确认删除 笔画")).toBe(false);
});

test("cloud checks require an explicit click and keep manual model and consent independent", async () => {
  const app = await openPreferences();
  await app.press("设置分类：云服务");
  expect(calls(app, "checkCloud").length).toBe(0);
  await app.type("API key", "draft-only");
  await app.press("获取模型");
  expect(calls(app, "checkCloud").at(-1)?.data).toMatchObject({ models: true, replacement: true });
  expect(app.texts().join("")).toContain("直接手填模型 ID");
  await app.clear("云端模型");
  await app.type("云端模型", "my-deepseek");
  await app.press("测试连接");
  expect(calls(app, "checkCloud").at(-1)?.data).toMatchObject({ models: false, model: "my-deepseek" });
  expect(calls(app, "configureAi").length).toBe(0);
  expect(calls(app, "setCloudConsent").length).toBe(0);
  expect(JSON.stringify(app.host.posts())).not.toContain("draft-only");
  expect(app.texts().join("")).not.toContain("draft-only");
  await app.press("保存 AI 设置");
  expect(app.value("云端模型")).toBe("my-deepseek");
});

test("a filtered list requires selection even when one valid model remains", async () => {
  const app = await openPreferences({ models: ["remaining"], filtered: true });
  await app.press("设置分类：云服务");
  const before = app.value("云端模型");
  await app.press("获取模型");
  expect(app.value("云端模型")).toBe(before);
  await app.press("选择模型");
  await app.press("remaining");
  expect(app.value("云端模型")).toBe("remaining");
});

test("five hundred models leave the settings controls in place", async () => {
  const app = await openPreferences({ models: Array.from({ length: 500 }, (_, index) => `model-${index}`) });
  await app.press("设置分类：云服务");
  await app.press("获取模型");
  expect(app.texts()).not.toContain("model-499");
  await app.press("选择模型");
  await app.keyboard.press("End");
  await app.keyboard.press("Enter");
  expect(app.value("云端模型")).toBe("model-499");
  await app.press("保存 AI 设置");
  expect(app.value("云端模型")).toBe("model-499");
});

test("multiple models require a choice and an endpoint edit invalidates the list", async () => {
  const app = await openPreferences({ models: ["first", "second"] });
  await app.press("设置分类：云服务");
  const before = app.value("云端模型");
  await app.press("获取模型");
  expect(app.value("云端模型")).toBe(before);
  await app.press("选择模型");
  await app.press("second");
  expect(app.value("云端模型")).toBe("second");
  await app.press("获取模型");
  expect(app.shows("选择模型")).toBe(true);
  await app.press("选择模型");
  expect(app.shows("first")).toBe(true);
  await app.keyboard.press("Escape");
  await app.type("云端服务地址", "/new");
  expect(app.shows("选择模型")).toBe(false);
  expect(app.texts()).not.toContain("first");
});

test("a late single model cannot replace the draft after changing address", async () => {
  const app = await openPreferences({ models: ["old-model"], delayedCheck: true });
  await app.press("设置分类：云服务");
  const before = app.value("云端模型");
  await app.press("获取模型");
  await app.type("云端服务地址", "/other");
  expect(calls(app, "checkCloud").at(-1)?.data).toMatchObject({ finished: true });
  expect(app.value("云端模型")).toBe(before);
  expect(calls(app, "configureAi").length).toBe(0);
});

test("candidateCountsOnlyInPanel", async () => {
  const app = await openPreferences();
  for (const category of ["通用", "云服务", "候选窗口"]) {
    await app.press(`设置分类：${category}`);
    for (const name of ["本地候选数", "AI 补充候选数"]) {
      expect(app.texts().filter(text => text === name).length).toBe(category === "候选窗口" ? 1 : 0);
    }
    expect(/每行候选上限|每页候选上限|替换槽位|horizontal|vertical/.test(app.texts().join(" "))).toBe(false);
  }
  expect(app.shows("label:本地候选数：8 个")).toBe(true);
  expect(app.shows("label:AI 补充候选数：2 个")).toBe(true);
  const labels = app.texts().filter(text => ["候选数量", "本地候选数", "AI 补充候选数", "布局", "排列方向", "本地候选宽度", "显示拼音"].includes(text));
  expect(labels).toEqual(["候选数量", "本地候选数", "AI 补充候选数", "布局", "排列方向", "本地候选宽度", "显示拼音"]);
});

test("pageDefaults", async () => {
  const app = await openPreferences({ width: 780, height: 540 });
  const categories = app.texts().slice(app.texts().indexOf("通用"), app.texts().indexOf("关于") + 1);
  expect(categories.length).toBe(10);
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("398");
  await app.press("id:settings-orientation");
  await app.press("竖排");
  expect(app.enabled("横向候选宽度")).toBe(false);
  expect(app.texts()).toContain("398");
  await app.press("设置分类：中文输入");
  expect(app.accessibility("中文标点全角")?.selected).toBe(true);
  expect(app.accessibility("英文标点半角")?.selected).toBe(true);
  app.dispose();
});

test("switchPageClearsConfirmation", async () => {
  const app = await openPreferences();
  await app.press("清除学习统计");
  expect(app.shows("确认清除学习统计")).toBe(true);
  await app.press("设置分类：词库");
  await app.press("设置分类：通用");
  const pendingClear = app.shows("确认清除学习统计");
  expect(pendingClear).toBe(false);
  app.dispose();
});

test("inactivePageCannotAct", async () => {
  const app = await openPreferences({ width: 780, height: 540 });
  await app.press("设置分类：云服务");
  await app.press("设置分类：关于");
  await app.keyboard.press("Tab");
  await app.keyboard.press("Enter");
  const writes = calls(app, "applySettings").length + calls(app, "configureAi").length;
  const reloads = calls(app, "reloadConfig").length;
  const requests = calls(app, "checkCloud").length;
  expect([writes, reloads, requests]).toEqual([0, 0, 0]);
  app.dispose();
});

test("fuzzy status follows selection and clear", async () => {
  const app = await openPreferences();
  await app.press("设置分类：模糊音");
  await app.press("z ↔ zh");
  expect(app.texts()).toContain("已启用 1 项");
  await app.press("清空模糊音");
  expect(calls(app, "applySettings")[1].data).toMatchObject({ settings: { fuzzyMask: 0 } });
  expect(app.texts()).toContain("未启用模糊音");
  app.dispose();
});

test("voice shortcut selection and restore preserve settings", async () => {
  const app = await openPreferences();
  await app.press("设置分类：语音输入");
  await app.press("按住说话 F9");
  expect(app.texts()).toContain("按住说话：F9");
  await app.press("恢复默认快捷键");
  expect(calls(app, "applySettings")[1].data).toMatchObject({ settings: { voice: { enabled: true, overlayDismissMs: 15000, windowsPreviewKey: "F8" } } });
  app.dispose();
});

test("statistics distinguish zero input from unavailable storage", async () => {
  for (const zeroStatistics of [true, false]) {
    const app = await openPreferences({ zeroStatistics });
    await app.press("设置分类：统计");
    expect(app.texts().includes("统计暂不可用：本机统计存储当前无法读取。")).toBe(!zeroStatistics);
    expect(app.texts().includes("0")).toBe(zeroStatistics);
    expect(app.texts()).toContain("等级词表不可用");
    app.dispose();
  }
});

test("retry shortcut focuses the preview and uses the selected key", async () => {
  const app = await openPreferences({ startPreviewClosed: true });
  await app.press("设置分类：语音输入");
  await app.press("按住说话 F9");
  await app.press("重试快捷键");
  await app.keyboard.press("F8");
  expect(app.texts()).toContain("语音最终预览：—");
  await app.keyboard.press("F9");
  expect(app.texts()).toContain("语音最终预览：本地最终文本");
  app.dispose();
});

test("dictionary groups and rows use the preference layout at minimum width", async () => {
  const app = await openPreferences({ width: 780, height: 540 });
  await app.press("设置分类：词库");
  const end = app.layout("首次使用自动初始化。词库按基础、扩展和辅助码分类保存在配置目录的 dict 文件夹，可随配置一起备份。")!;
  const title = app.layout("词库与方案")!;
  const path = app.layout("词库路径：fixture.lx")!;
  expect(title.y - end.y - end.height).toBe(16);
  expect(path.y - title.y - title.height).toBe(8);
  app.dispose();
});

test("missing English and Emoji resources offer local recovery without a download", async () => {
  const missing = { available: false, enabled: false, path: "", error: "resource is missing" };
  const app = await openPreferences({ supplementalSources: { english: missing, emoji: missing, pending: false, pendingMessage: "" } });
  await app.press("设置分类：中文输入");
  expect(app.texts().join(" ")).not.toContain("resource is missing");
  expect(app.texts()).toContain("缺少英文词库，请在词库页检查更新。");
  expect(app.texts()).toContain("缺少 Emoji 词库，请在词库页检查更新。");
  const before = app.host.posts();
  await app.press("管理英文候选词库");
  expect(app.shows("立即检查")).toBe(true);
  await app.press("设置分类：中文输入");
  await app.press("管理 Emoji 候选词库");
  expect(app.shows("立即检查")).toBe(true);
  expect(app.host.posts()).toEqual(before);
  app.dispose();
});
