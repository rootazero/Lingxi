import { expect, open, test } from "nsh/test";

test("automatic bridge failure keeps L1 available without manual feedback", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 560,
    host: { params: { controlledCapture: true, unavailableCaptureSessions: [1], rejectAutomatic: true } },
  });
  await app.press("拼音输入框");
  await app.keyboard.press("a");
  expect(app.texts()).toContain("编码：nihaoa");
  expect(app.texts()).not.toContain("原生 AI 任务未完成；L1 仍可使用");
  expect(app.texts()).not.toContain("补查失败");
});

function openLookup(controlLookup: string) {
  return open("./Workbench.fixture.tsx", { platform: "windows", width: 640, height: 980,
    host: { params: { controlledCapture: true, injectLookup: true, controlLookup } } });
}

test("unavailable lookup never presents pending feedback", async () => {
  const app = await openLookup("unavailable");
  await app.press("fixture-control-slash");
  expect(app.texts()).not.toContain("正在补查");
  expect(app.texts()).toContain("当前无法补查");
});

test("automatic rejection cannot finish the manual lookup", async () => {
  const app = await openLookup("pending");
  await app.press("control");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("正在补查");
  await app.press("fail-auto");
  expect(app.texts()).toContain("正在补查");
  await app.press("finish");
  expect(app.texts()).toContain("没有新增");
});

test("reused automatic work alone completes manual feedback", async () => {
  const app = await openLookup("reuse");
  await app.press("control");
  await app.press("fixture-control-slash");
  await app.press("repeat");
  expect(app.texts()).toContain("正在补查");
  await app.press("finish");
  expect(app.texts()).toContain("没有新增");
  expect(app.texts()).toContain("follow-ups 1");
  await app.press("poll");
  expect(app.texts()).toContain("follow-ups 1");
});

for (const mode of ["word-reuse", "word-manual", "promotion-reuse"]) {
  for (const confirm of ["click", "space"]) {
    test(`${mode} keeps the displayed candidate selectable by ${confirm}`, async () => {
      const app = await openLookup(mode);
      if (mode !== "word-manual") await app.press("control");
      await app.press("fixture-control-slash");
      expect(app.texts()).toContain("正在补查");
      await app.press("finish");
      const promoted = mode === "promotion-reuse";
      const label = promoted ? "AI 推荐 · 第 2 项 · 快捷键 2 · 你号" : "AI 候选 · 第 2 项 · 快捷键 2 · 妮你";
      expect(app.shows(label)).toBe(true);
      expect(app.texts()).not.toContain("正在补查");
      expect(app.texts()).toContain("follow-ups 0");
      await app.press("finish");
      await app.press("poll");
      expect(app.shows(label)).toBe(true);
      expect(app.texts()).toContain("follow-ups 0");
      if (confirm === "click") await app.press(label);
      else {
        await app.press("next-word");
        await app.press("confirm-word");
      }
      expect(app.texts()).toContain(promoted ? "已提交：你号" : "已提交：妮你");
    });
  }
}

test("rejected reused automatic promise finishes the lookup", async () => {
  const app = await openLookup("reject-reuse");
  await app.press("control");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("正在补查");
  await app.press("fail-auto");
  expect(app.texts()).toContain("补查失败");
  expect(app.texts()).not.toContain("正在补查");
});

test("same generation replacement preserves the revoked lookup outcome", async () => {
  const app = await openLookup("replace");
  await app.press("control");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("正在补查");
  await app.press("finish");
  expect(app.texts()).toContain("当前无法补查");
});

test("poll observes silent native identity loss and retains the outcome a full interval", async () => {
  const app = await openLookup("silent");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("正在补查");
  await app.press("invalidate");
  await app.press("poll");
  expect(app.texts()).toContain("当前无法补查");
  await app.press("poll");
  expect(app.texts()).not.toContain("当前无法补查");
});

test("second lookup reuses the first manual promise rejection", async () => {
  const app = await openLookup("twice");
  await app.press("fixture-control-slash");
  await app.press("release");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("正在补查");
  await app.press("fail-auto");
  expect(app.texts()).toContain("补查失败");
});

test("native focus loss immediately dismisses lookup", async () => {
  const app = await openLookup("terminal");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("没有新增");
  await app.press("blur");
  expect(app.texts()).not.toContain("没有新增");
});

test("terminal lookup survives the imminent poll and expires one full interval later", async () => {
  const app = await openLookup("terminal");
  await app.press("fixture-control-slash");
  await app.press("poll");
  expect(app.texts()).toContain("没有新增");
  await app.press("poll");
  expect(app.texts()).not.toContain("没有新增");
});

test("repeating captured lookup after completion waits for a fresh press", async () => {
  const app = await openLookup("terminal");
  await app.press("fixture-control-slash");
  await app.press("repeat");
  expect(app.texts()).toContain("没有新增");
  await app.press("release");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("当前无法补查");
});

test("captured physical Control Slash keeps focus and the current page", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 560, host: { params: { controlledCapture: true, injectLookup: true, observeFocusLost: true } },
  });
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("没有新增");
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("你好");
  expect(app.texts()).toContain("focusLost calls: 0");
});

test("manual lookup preserves the focused composition and leaves ordinary keys available", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 360, host: { params: { controlledCapture: true, unavailableCaptureSessions: [1], observeKeys: true, observeFocusLost: true } },
  });
  await app.press("拼音输入框");
  // The unavailable capture already released its owner once before fallback bound the keys.
  expect(app.texts()).toContain("focusLost calls: 1");
  expect(app.shows("AI 补查")).toBe(true);
  await app.press("AI 补查");
  expect(app.texts()).toContain("没有新增");
  expect(app.texts()).toContain("编码：nihao");
  await app.keyboard.press("ctrl+/");
  expect(app.texts()).toContain("当前无法补查");
  expect(app.texts()).toContain("focusLost calls: 1");
  expect(app.texts()).toContain("processKey calls: 0");
  await app.keyboard.press("a");
  expect(app.texts()).not.toContain("当前无法补查");
  expect(app.texts()).toContain("编码：nihaoa");
});

test("Workbench refreshes the mounted Dictionary summary after a live base switch", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { dictionaryLibrary: {
      entries: [
        { id: "bundled-base", role: "base", displayName: "Bundled base", path: "fixture.lx", byteLength: 1024, sha256: "fixture-base-sha", entryCount: 10, keyCount: 2, bundled: true, available: true, error: null },
        { id: "private-base", role: "base", displayName: "Private base", path: "private.lx", byteLength: 2048, sha256: "fixture-private-sha", entryCount: 12, keyCount: 8, bundled: false, available: true, error: null },
      ],
      effectiveBaseId: "bundled-base", enabledExtensionIds: [],
      pendingDesiredBaseId: null, pendingEnabledExtensionIds: [], pendingMessage: null, libraryError: null,
    } } },
  });
  if (app.shows("设置")) await app.press("设置");
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("词库路径：fixture.lx");
  expect(app.texts()).toContain("词条：10 · 键数：2");

  await app.press("选择基础词库 private-base");
  expect(app.texts()).toContain("当前基础词库：private-base");
  expect(app.texts()).toContain("词库路径：private.lx");
  expect(app.texts()).toContain("词条：12 · 键数：8");
  expect(app.texts()).not.toContain("词库路径：fixture.lx");
});

test("dictionary picker ignores a delayed result after selection changes context", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { delayedLibraryDialog: true, delayedLibraryDialogKey: "selection" } },
  });
  await app.press("设置");
  await app.press("设置分类：词库");
  await app.press("导入基础词库");
  expect(app.texts()).toContain("fixture-dialog-open");
  await app.press("选择基础词库 bundled-base");
  await new Promise((resolve) => setTimeout(resolve, 1100));
  expect(app.texts()).not.toContain("stale-import.lx");
});

test("dictionary picker ignores a delayed import result after reloadConfig", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: {
      delayedLibraryDialog: true,
      delayedLibraryDialogKey: "reload",
      observeDictionaryOperations: true,
    } },
  });
  await app.press("设置");
  await app.press("设置分类：词库");
  await app.press("导入基础词库");
  expect(app.texts()).toContain("fixture-dialog-open");
  await app.keyboard.press("ctrl+r");
  await new Promise((resolve) => setTimeout(resolve, 1100));
  expect(app.texts()).toContain("dictionary import calls: 0");
  expect(app.texts()).toContain("dictionary export calls: 0");
  expect(app.texts()).not.toContain("stale-import.lx");
});

test("dictionary picker ignores a delayed export result after applySettings", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: {
      delayedLibraryDialog: true,
      delayedLibraryDialogKey: "apply",
      observeDictionaryOperations: true,
    } },
  });
  await app.press("设置");
  await app.press("设置分类：词库");
  await app.press("导出词库 bundled-base");
  expect(app.texts()).toContain("fixture-dialog-open");
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-page-size");
  await app.press("5 个");
  await new Promise((resolve) => setTimeout(resolve, 1100));
  expect(app.texts()).toContain("dictionary import calls: 0");
  expect(app.texts()).toContain("dictionary export calls: 0");
  expect(app.texts()).not.toContain("stale-import.lx");
});

test("real Workbench renders prerecorded input, candidates, commit, paging and settings", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 800 });
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("ni hao");
  expect(app.texts()).toContain("你好");

  await app.press("下一页");
  expect(app.texts()).toContain("您");
  await app.press("上一页");
  expect(app.texts()).not.toContain("您");

  await app.press("你好");
  expect(app.texts()).toContain("已提交：你好");

  await app.press("清空输出");
  expect(app.texts()).toContain("已提交：—");

  expect(app.texts()).toContain("已提交：—");

  await app.press("设置");
  await app.press("设置分类：中文输入");
  expect(app.texts()).toContain("输入方案：全拼");
  await app.press("设置分类：候选窗口");
  expect(app.texts()).toContain("8 个");
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("编码：—");
});

test("Pending preedit is rendered and supplies the pinyin fallback instead of rawInput", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { noPinyin: true, distinctPreedit: true } },
  });
  expect(app.texts()).toContain("编码：pending-segments");
  expect(app.texts()).toContain("pending-segments");
  expect(app.texts()).not.toContain("编码：raw-fallback");
});

test("Raw preedit is rendered instead of rawInput", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { noPinyin: true, distinctPreedit: true, rawPreedit: true } },
  });
  expect(app.texts()).toContain("编码：raw-segments");
  expect(app.texts()).toContain("raw-segments");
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

test("page-two candidates render and absolute-index selection commits exactly once", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.keyboard.press("plus");
  expect(app.texts()).toContain("您");
  expect(app.texts()).toContain("逆差");
  await app.press("您");
  expect(app.texts()).toContain("已提交：您");
  expect(app.texts()).not.toContain("已提交：您您");
});

test("minus paging returns from page-local candidates to page one", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.keyboard.press("plus");
  expect(app.texts()).toContain("您");
  await app.keyboard.press("minus");
  expect(app.texts()).toContain("你好");
  expect(app.texts()).not.toContain("您");
});

test("Preferences native keys are not routed to the Workbench and bindings return once", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: { observeKeys: true } },
  });
  expect(app.texts()).toContain("原生输入捕获不可用：owned_window_preview_title_count_0；已回退到基础 L1 输入");
  await app.press("设置");
  await app.keyboard.press("a");
  expect(app.texts()).toContain("processKey calls: 0");

  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("a");
  await app.keyboard.press("b");
  expect(app.texts()).toContain("processKey calls: 2");
  expect(app.texts()).toContain("编码：nihaoab");

  await app.press("设置");
  await app.keyboard.press("c");
  expect(app.texts()).toContain("processKey calls: 2");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("d");
  expect(app.texts()).toContain("processKey calls: 3");

  await app.press("设置");
  await app.keyboard.press("e");
  expect(app.texts()).toContain("processKey calls: 3");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("f");
  expect(app.texts()).toContain("processKey calls: 4");
});

test("capture release sends a typed focus boundary before Preferences remount", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { controlledCapture: true, observeFocusLost: true } },
  });
  expect(app.texts()).toContain("focusLost calls: 0");
  await app.press("设置");
  expect(app.texts()).toContain("focusLost calls: 1");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("设置");
  expect(app.texts()).toContain("focusLost calls: 2");
});

test("disclosure restores input focus without retrying capture until the input is clicked", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 820, height: 720,
    host: { params: { controlledCapture: true, backgroundCapture: true, unavailableCaptureSessions: [1, 3], observeKeys: true, observeFocusLost: true } },
  });
  try {
    await app.waitFor("展开更多候选");
    expect(app.texts()).toContain("focusLost calls: 1");
    await app.press("展开更多候选");
    await app.waitFor("收起候选");
    expect(app.texts()).toContain("capture session: 1 active: false");
    await app.press("收起候选");
    await app.waitFor("展开更多候选");
    expect(app.texts()).toContain("focusLost calls: 1");
    await app.press("展开更多候选");
    await app.press("拼音输入框");
    expect(app.texts()).toContain("capture session: 3 active: false");
    expect(app.texts()).toContain("focusLost calls: 2");
    expect(app.shows("收起候选")).toBe(true);
    await app.keyboard.press("Tab");
    expect(app.accessibility("第 2 项 · 快捷键 2 · 你号")?.selected).toBe(true);
  } finally {
    app.dispose();
  }
});

test("Workbench captures on the first reported preview focus and after close/reopen", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { startPreviewClosed: true, controlledCapture: true, observeKeys: true, observeFocusLost: true } },
  });
  const preview = app.window("input-preview");
  expect(preview.state()).toBe(null);
  expect(app.texts()).toContain("capture session: -1 active: false");
  await app.keyboard.press("a");
  expect(app.texts()).toContain("processKey calls: 0");

  await app.keyboard.press("ctrl+shift+p");
  expect(preview.state()?.focused).toBe(true);
  expect(app.texts()).toContain("capture session: 1 active: true");
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("capture session: 1 active: true");
  expect(app.texts()).toContain("focusLost calls: 0");

  await preview.pressClose();
  expect(preview.state()).toBe(null);
  expect(app.texts()).toContain("focusLost calls: 1");
  await app.keyboard.press("b");
  expect(app.texts()).toContain("processKey calls: 0");

  await app.keyboard.press("ctrl+shift+p");
  expect(preview.state()?.focused).toBe(true);
  expect(app.texts()).toContain("capture session: 3 active: true");
  expect(app.texts()).toContain("processKey calls: 0");
  expect(app.texts()).not.toContain("STALE");
  expect(app.texts()).toContain("focusLost calls: 1");
});

test("production capture sessions reject stale callbacks and accept each fresh Preferences remount", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { controlledCapture: true, observeKeys: true } },
  });
  expect(app.texts()).toContain("processKey calls: 0");
  expect(app.texts()).not.toContain("STALE");
  expect(app.texts()).toContain("capture session: 1 active: true");
  expect(app.texts()).toContain("capture window: input-preview");

  await app.press("设置");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("a");
  expect(app.texts()).toContain("processKey calls: 0");
  expect(app.texts()).not.toContain("STALE");

  await app.press("设置");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("b");
  expect(app.texts()).toContain("processKey calls: 0");
  expect(app.texts()).not.toContain("STALE");
  expect(app.texts()).toContain("capture session: 5 active: true");
});

test("production capture unavailable remount shows one error and fallback remains single bound", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { controlledCapture: true, observeKeys: true, unavailableCaptureSessions: [3] } },
  });
  await app.press("设置");
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("原生输入捕获不可用：fixture_capture_unavailable；已回退到基础 L1 输入");
  expect(app.texts().filter((text) => text === "原生输入捕获不可用：fixture_capture_unavailable；已回退到基础 L1 输入").length).toBe(1);

  await app.press("拼音输入框");
  await app.keyboard.press("a");
  await app.press("设置");
  await app.keyboard.press("ctrl+shift+p");
  await app.press("拼音输入框");
  await app.keyboard.press("b");
  expect(app.texts()).toContain("processKey calls: 1");
});
test("Workbench uses L1 fallback on first-open capture failure and retries only on fresh focus", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { startPreviewClosed: true, controlledCapture: true, observeKeys: true, unavailableCaptureSessions: [1] } },
  });
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("原生输入捕获不可用：fixture_capture_unavailable；已回退到基础 L1 输入");

  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("capture session: 1 active: false");
  expect(app.texts()).toContain("原生输入捕获不可用：fixture_capture_unavailable；已回退到基础 L1 输入");
  await app.keyboard.press("a");
  expect(app.texts()).toContain("processKey calls: 1");

  await app.press("设置");
  await app.keyboard.press("b");
  expect(app.texts()).toContain("processKey calls: 1");
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).not.toContain("原生输入捕获不可用：fixture_capture_unavailable；已回退到基础 L1 输入");
  expect(app.texts()).toContain("capture session: 4 active: true");
  await app.keyboard.press("c");
  expect(app.texts()).toContain("processKey calls: 1");
});

test("a load error reported by the frame and by the host is shown once", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700,
    host: { params: { resourceError: true, infoError: "fixture resources unavailable" } },
  });
  expect(app.texts()).toContain("fixture resources unavailable");
  app.dispose();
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

test("settings shows the application menus and runs their actions inside the window", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", locale: "zh-CN", width: 820, height: 600,
    host: { params: { appRoot: true, reloadError: "菜单重载" } },
  });
  const settings = app.window("main");
  expect(settings.state()?.contentBounds.size).toEqual({ width: 820, height: 600 });
  expect(app.texts()).toContain("灵犀偏好设置");
  expect(app.accessibility("role:toolbar[应用菜单]")?.name).toBe("应用菜单");
  expect(app.accessibility("灵犀")?.name).toBe("灵犀");
  await app.press("编辑");
  expect(app.shows("复制")).toBe(true);
  await app.keyboard.press("escape");
  await app.press("灵犀");
  expect(app.accessibility("role:menuitem[重新读取配置 Ctrl+R]")?.disabled).toBe(false);
  await app.press("重新读取配置");
  expect(app.texts()).toContain("配置加载失败：菜单重载");
  await app.press("窗口");
  await app.press("输入预览");
  expect(app.window("input-preview").state()?.focused).toBe(true);
  expect(app.texts()).toContain("灵犀输入预览");
  expect(app.count("role:toolbar[应用菜单]")).toBe(1);
  expect(app.count("id:灵犀输入预览")).toBe(1);
  expect(app.count("id:灵犀输入预览 >> role:toolbar[应用菜单]")).toBe(0);
  expect(app.count("id:灵犀偏好设置 >> role:toolbar[应用菜单]")).toBe(1);
  expect(app.count("灵犀")).toBe(1);
  await app.press("输入预览内容 >> 设置");
  expect(settings.state()?.focused).toBe(true);
});

test("preview reload shortcut preserves the pending composition during controlled capture", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 820, height: 600,
    host: { params: { controlledCapture: true, observeKeys: true }, handlers: { reloadConfig: null } },
  });
  expect(app.window("input-preview").state()?.focused).toBe(true);
  expect(app.texts()).toContain("capture session: 1 active: true");
  expect(app.texts()).toContain("编码：nihao");
  await app.keyboard.press("ctrl+r");
  expect(app.host.posts().filter((post) => post.name === "reloadConfig").length).toBe(1);
  expect(app.window("input-preview").state()?.focused).toBe(true);
  expect(app.texts()).toContain("processKey calls: 0");
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).toContain("已提交：—");
});

test("settings menus support the keyboard and retain all shortcuts at minimum size", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 780, height: 540,
    host: { params: { appRoot: true, reloadError: "快捷键重载" } },
  });
  await app.keyboard.press("tab");
  await app.keyboard.press("right");
  await app.keyboard.press("right");
  await app.keyboard.press("enter");
  expect(app.shows("输入预览")).toBe(true);
  await app.keyboard.press("down");
  await app.keyboard.press("enter");
  expect(app.window("input-preview").state()?.focused).toBe(true);
  await app.window("input-preview").pressClose();
  await app.keyboard.press("ctrl+shift+p");
  expect(app.window("input-preview").state()?.focused).toBe(true);
  await app.keyboard.press("ctrl+,");
  expect(app.window("main").state()?.focused).toBe(true);
  await app.keyboard.press("ctrl+r");
  expect(app.texts()).toContain("配置加载失败：快捷键重载");
  expect(app.window("main").state()?.contentBounds.size).toEqual({ width: 780, height: 540 });
  expect(app.layout("id:preferences-page-scroll")?.clipped).toBe(false);
  expect(app.layout("设置分类：关于")?.clipped).toBe(false);
});

test("the app opens its settings window, which owns the preview and saves when closed", async () => {
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 820,
    host: { params: { appRoot: true, observePersistence: true }, handlers: { persist: null } },
  });
  const settings = app.window("main");
  expect(settings.state()?.visible).toBe(true);
  await app.keyboard.press("ctrl+shift+p");
  expect(app.window("input-preview").state()?.focused).toBe(true);
  await app.keyboard.press("1");
  await settings.pressClose();
  expect(settings.state()).toBe(null);
  expect(app.window("input-preview").state()).toBe(null);
  expect(app.host.posts().filter((post) => post.name === "persist").length).toBe(1);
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
  expect(narrow.shows("展开更多候选")).toBe(false);

  const wide = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 1000, host: { params: { vertical: true, width: 800 } },
  });
  expect(wide.texts()).toContain("你好");
  expect(wide.texts()).toContain("妮好");
});


test("idle adoption updates visible catalog and learning after unrelated settings", async () => {
  const library = {
    entries: [], effectiveBaseId: "old-base", enabledExtensionIds: [],
    pendingDesiredBaseId: "new-base", pendingEnabledExtensionIds: [],
    pendingMessage: "dictionary selection is deferred until composition ends", libraryError: null,
  };
  const learning = {
    learningEnabled: true, statisticsClearPending: false, userWords: 0, counts: 0,
    ngrams: 0, tick: 0, droppedEntries: 0, skippedLines: 0, blockedFiles: 0, corruptFiles: 0,
  };
  const app = await open("./Workbench.fixture.tsx", {
    platform: "windows", width: 700, host: { params: {
      dictionaryLibrary: library,
      dictionaryAfterCommit: { ...library, effectiveBaseId: "new-base", pendingDesiredBaseId: null, pendingMessage: null },
      learningStatistics: learning,
      learningAfterCommit: { ...learning, counts: 1, ngrams: 1, tick: 1 },
    } },
  });
  await app.press("设置");
  await app.press("设置分类：通用");
  await app.press("id:settings-selection-threshold");
  await app.press("2 次");
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("当前基础词库：old-base");
  expect(app.texts().some((text) => text.includes("待应用：基础 new-base"))).toBe(true);
  await app.keyboard.press("ctrl+shift+p");
  expect(app.texts()).toContain("编码：nihao");
  await app.press("你号");
  expect(app.texts()).toContain("已提交：你号");
  await app.press("设置");
  await app.press("设置分类：词库");
  expect(app.texts()).toContain("当前基础词库：new-base");
  expect(app.texts().some((text) => text.includes("待应用：基础"))).toBe(false);
  await app.press("设置分类：通用");
  expect(app.texts()).toContain("用户词：0 · 计数：1 · n-gram：1 · tick：1");
});

// Exercises the production component's explicit intent and display/confirmation flow;
// real native transaction/proof/network behavior is separately tested in WindowsHost.
test("AI rewrite shows complete replacement and requires confirm; cancel and stale previews never apply", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", host: { params: { rewritePreview: true } } });
  await app.press("你好");
  expect(app.texts()).toContain("已提交：你好");
  await app.press("请求显式改写预览");
  expect(app.texts()).toContain("完整替换文本：你好，世界");
  expect(app.texts()).toContain("改写原文：你好");
  expect(app.texts()).toContain("已提交：你好");
  await app.press("取消改写");
  expect(app.texts()).toContain("已提交：你好");
  expect(app.shows("确认应用改写")).toBe(false);
  await app.press("请求显式改写预览");
  await app.press("确认应用改写");
  expect(app.texts()).toContain("已提交：你好，世界");
  await app.press("撤销输出");
  expect(app.texts()).toContain("已提交：你好");
  await app.press("请求显式改写预览");
  await app.press("清空输出");
  expect(app.shows("确认应用改写")).toBe(false);
  expect(app.texts()).toContain("已提交：—");
});

// Catches a fallback-keymap window blur retaining native proof/send authority.
test("fallback focus release invalidates the native owner even after capture is unavailable", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700,
    host: { params: { observeFocusLost: true } } });
  expect(app.texts()).toContain("focusLost calls: 1");
  await app.press("设置");
  expect(app.texts()).toContain("focusLost calls: 2");
});

test("native AI overlay words render with their own one-shot token selection", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", host: { params: { controlledCapture: true, injectLookup: true, aiWords: true } } });
  await app.press("fixture-control-slash");
  expect(app.shows("id:candidate-ai-1")).toBe(true);
  await app.press("id:candidate-ai-1");
  expect(app.texts()).toContain("已提交：妮你");
  expect(app.shows("id:candidate-ai-1")).toBe(false);
  expect(app.texts()).toContain("编码：—");
});

test("vertical AI overlays preserve every original L1 candidate at narrow and wide sizes", async () => {
  for (const width of [640, 1000]) {
    const app = await open("./Workbench.fixture.tsx", { platform: "windows", width, height: 800,
      host: { params: { controlledCapture: true, injectLookup: true, vertical: true, aiWords: true, twoAiWords: true } } });
    await app.press("fixture-control-slash");
    expect(app.shows("id:candidate-ai-1")).toBe(true);
    expect(app.shows("id:candidate-ai-2")).toBe(true);
    expect(app.texts()).toContain("妮好");
    await app.press("妮好");
    expect(app.texts()).toContain("已提交：妮好");
  }
});

test("slotFailureRollsBack", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 1000, height: 800,
    host: { params: { aiSaveError: "无法写入配置" }, handlers: { setCandidateSlots: null } } });
  await app.press("设置");
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-candidate-slots");
  await app.press("1 个");
  expect(app.shows("label:AI 补充候选数：2 个")).toBe(true);
  expect(app.texts().join(" ")).toContain("无法写入配置");
});

test("saved slot survives active host failure and offers retry", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 1000, height: 800,
    host: { params: { slotApplyError: "配置未应用" }, handlers: { setCandidateSlots: null } } });
  await app.press("设置");
  await app.press("设置分类：候选窗口");
  await app.press("id:settings-candidate-slots");
  await app.press("1 个");
  expect(app.shows("label:AI 补充候选数：1 个")).toBe(true);
  expect(app.texts().join(" ")).toContain("重启后生效");
  await app.press("重试应用 AI 补充候选数");
  expect(app.shows("label:AI 补充候选数：1 个")).toBe(true);
});

test("lateReplyWhileExpanded", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 640, height: 1100,
    host: { params: { controlledCapture: true, injectLookup: true, controlLookup: "word-manual", grid: true } } });
  await app.press("展开更多候选");
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("manualRequests 0");
  expect(app.texts()).toContain("当前无法补查");
  expect(app.shows("第 10 项 · 逆差")).toBe(true);
  await app.press("第 10 项 · 逆差");
  expect(app.texts()).toContain("已提交：逆差");
});

function previewGrid(overrides: Record<string, unknown> = {}) {
  return open("./Workbench.fixture.tsx", { platform: "windows", width: 1050, height: 1200,
    host: { params: { controlledCapture: true, injectLookup: true, controlLookup: "pending", grid: true,
      aiWords: true, twoAiWords: true, width: 580, ...overrides } } });
}

test("eleventhItem digit0 and click11 use distinct targets", async () => {
  const app = await previewGrid({ addedFirst: true });
  await app.press("fixture-control-slash");
  expect(app.shows("第 9 项 · 快捷键 9 · 妮好")).toBe(true);
  expect(app.shows("AI 候选 · 第 10 项 · 快捷键 0 · 妮你")).toBe(true);
  expect(app.shows("AI 候选 · 第 11 项 · 你妮")).toBe(true);
  await app.press("digit0");
  expect(app.texts()).toContain("已提交：妮你");
  app.dispose();
  const click = await previewGrid({ addedFirst: true });
  await click.press("fixture-control-slash");
  await click.press("AI 候选 · 第 11 项 · 你妮");
  expect(click.texts()).toContain("已提交：你妮");
  click.dispose();
});

test("shortRowKeepsIdentity across scrolling, collapse and re-expansion", async () => {
  const app = await previewGrid({ longGrid: true });
  await app.press("展开更多候选");
  for (let i = 0; i < 5; i++) await app.press("row-down");
  expect(app.shows("第 1 项 · 你好")).toBe(false);
  expect(app.shows("第 42 项 · 快捷键 2 · 完整候选文本第42项")).toBe(true);
  await app.press("digit9");
  await app.press("digit0");
  expect(app.texts()).toContain("已提交：—");
  await app.press("收起候选");
  await app.press("row-up");
  await app.press("展开更多候选");
  await app.press("row-down");
  await app.press("confirm-word");
  expect(app.texts()).toContain("已提交：完整候选文本第41项");
  app.dispose();
});


test("failed local slice cannot turn a promoted item into a local target", async () => {
  const app = await previewGrid({ addedFirst: true, sliceFailure: true });
  await app.press("展开更多候选");
  expect(app.texts()).toContain("当前无法展开候选");
  expect(app.texts()).not.toContain("新增");
  await app.press("confirm-word");
  expect(app.texts()).toContain("已提交：—");
  await app.press("收起候选");
  app.dispose();
});

test("hidden eighth local cannot steal the first visible supplement digit", async () => {
  const app = await previewGrid({ sevenColumns: true });
  expect(app.shows("AI 候选 · 第 8 项 · 快捷键 8 · 妮你")).toBe(false);
  await app.press("fixture-control-slash");
  expect(app.texts()).toContain("倪好");
  expect(app.texts()).not.toContain("妮好");
  expect(app.shows("AI 候选 · 第 8 项 · 快捷键 8 · 妮你")).toBe(true);
  await app.press("digit8");
  expect(app.texts()).toContain("已提交：妮你");
  app.dispose();
});

test("late manual reply cannot reset the active row or restore expanded targets", async () => {
  const app = await previewGrid({ controlLookup: "word-manual", longGrid: true, aiWords: false });
  await app.press("fixture-control-slash");
  await app.press("展开更多候选");
  for (let i = 0; i < 5; i++) await app.press("row-down");
  await app.press("finish");
  expect(app.texts()).toContain("manualRequests 1");
  expect(app.shows("id:candidate-ai-1")).toBe(false);
  expect(app.shows("第 42 项 · 快捷键 2 · 完整候选文本第42项")).toBe(true);
  expect(app.shows("第 9 项 · 您")).toBe(true);
  await app.press("第 42 项 · 快捷键 2 · 完整候选文本第42项");
  expect(app.texts()).toContain("已提交：完整候选文本第42项");
  app.dispose();
});

for (const [action, repeated, expected, expand] of [
  ["digit1", "repeat1", "你好", false],
  ["digit9", "repeat9", "妮你", false],
  ["confirm-word", "repeatSpace", "你好", true],
] as const) {
  test(`held preview choice consumes repeats until release: ${action}`, async () => {
    const app = await previewGrid();
    if (action === "digit9") await app.press("fixture-control-slash");
    if (expand) await app.press("展开更多候选");
    await app.press(action);
    await app.press(repeated);
    await app.press("releaseOther");
    await app.press(repeated);
    expect(app.texts()).toContain(`已提交：${expected}`);
    expect(app.texts()).toContain("consumed 3 text 0 promoted 0");
    await app.press(repeated.replace("repeat", "release"));
    await app.press(action);
    expect(app.texts()).toContain("consumed 3 text 1 promoted 0");
    app.dispose();
  });
}

for (const supplement of [false, true]) {
  test(`held collapsed space confirms once: ${supplement ? "AI supplement" : "local"}`, async () => {
    const app = await previewGrid();
    if (supplement) {
      for (let i = 0; i < 7; i++) await app.press("next-word");
      await app.press("fixture-control-slash");
      await app.press("next-word");
    }
    await app.press("confirm-word");
    await app.press("repeatSpace");
    await app.press("releaseOther");
    await app.press("repeatSpace");
    expect(app.texts()).toContain(supplement ? "已提交：妮你" : "已提交：你好");
    const initial = supplement ? 0 : 1;
    expect(app.texts()).toContain(`consumed 2 text ${initial} promoted 0`);
    await app.press("releaseSpace");
    await app.press("repeatSpace");
    await app.press("confirm-word");
    await app.press("repeatSpace");
    expect(app.texts()).toContain(`consumed 2 text ${initial + 3} promoted 0`);
    app.dispose();
  });
}

test("focus loss releases a held preview selection", async () => {
  const app = await previewGrid();
  await app.press("digit1");
  await app.press("blur");
  await app.press("repeat1");
  expect(app.texts()).toContain("consumed 1 text 1 promoted 0");
  app.dispose();
});

test("two marks route only the installed primary through its publication", async () => {
  for (const [action, text, count] of [
    ["digit1", "你好", 0], ["digit2", "你号", 1],
    ["AI 推荐 · 第 2 项 · 快捷键 2 · 你号", "你号", 1],
  ] as const) {
    const app = await previewGrid({ secondPrimary: true });
    await app.press(action);
    expect(app.texts()).toContain(`已提交：${text}`);
    expect(app.texts().some(line => line.endsWith(`promoted ${count}`))).toBe(true);
    app.dispose();
  }
});

test("promoted first choice uses its publication for click, digit and space", async () => {
  for (const action of ["AI 推荐 · 第 1 项 · 快捷键 1 · 新增", "digit1", "confirm-word"]) {
    const app = await previewGrid({ addedFirst: true });
    await app.press(action);
    expect(app.texts()).toContain("已提交：新增");
    expect(app.texts().some(text => text.endsWith("promoted 1"))).toBe(true);
    app.dispose();
  }
});

test("ArrowDown opens in place and ArrowUp collapses only at the first row", async () => {
  const app = await previewGrid({ longGrid: true });
  await app.press("row-down");
  expect(app.shows("收起候选")).toBe(true);
  expect(app.shows("第 1 项 · 快捷键 1 · 你好")).toBe(true);
  await app.press("row-down");
  expect(app.shows("第 9 项 · 快捷键 1 · 您")).toBe(true);
  await app.press("row-up");
  expect(app.shows("第 1 项 · 快捷键 1 · 你好")).toBe(true);
  await app.press("row-up");
  expect(app.shows("展开更多候选")).toBe(true);
  app.dispose();
});

test("Win32 punctuation acts once per text event across slices and preserves the last row", async () => {
  const app = await previewGrid({ longGrid: true, navigationKeys: true });
  await app.press("open-bracket");
  expect(app.shows("第 1 项 · 快捷键 1 · 你好")).toBe(true);
  expect(app.shows("收起候选")).toBe(true);
  await app.press("open-bracket");
  expect(app.shows("第 41 项 · 快捷键 1 · 完整候选文本第41项")).toBe(true);
  await app.press("row-down");
  await app.press("close-bracket");
  expect(app.shows("展开更多候选")).toBe(true);
  await app.press("close-bracket");
  expect(app.shows("第 1 项 · 快捷键 1 · 完整候选文本第33项")).toBe(true);
  await app.press("minus-key");
  expect(app.texts()).toContain("完整候选文本第25项");
  await app.press("equals");
  expect(app.texts()).toContain("完整候选文本第33项");
  expect(app.texts()).toContain("consumed 7 text 0 promoted 0");
  await app.press("row-up");
  await app.press("展开更多候选");
  expect(app.shows("第 1 项 · 你好")).toBe(false);
  expect(app.shows("第 25 项 · 快捷键 1 · 完整候选文本第25项")).toBe(true);
  await app.press("confirm-word");
  expect(app.texts()).toContain("已提交：完整候选文本第25项");
  app.dispose();
});

test("reopening a later collapsed row keeps that row at the top", async () => {
  const app = await previewGrid({ longGrid: true });
  await app.press("展开更多候选");
  await app.press("row-down");
  await app.press("收起候选");
  await app.press("展开更多候选");
  expect(app.shows("第 1 项 · 你好")).toBe(false);
  expect(app.shows("第 9 项 · 快捷键 1 · 您")).toBe(true);
  app.dispose();
});

test("seven measured columns override pageSize eight for row and page navigation", async () => {
  const app = await previewGrid({ sevenColumns: true, longGrid: true, navigationKeys: true });
  await app.press("equals");
  expect(app.shows("第 1 项 · 快捷键 1 · 妮好")).toBe(true);
  await app.press("row-down");
  expect(app.shows("第 8 项 · 快捷键 1 · 妮好")).toBe(true);
  expect(app.shows("第 1 项 · 你好")).toBe(false);
  expect(app.shows("第 42 项 · 完整候选文本第42项")).toBe(true);
  await app.press("next-word");
  await app.press("equals");
  expect(app.shows("第 36 项 · 快捷键 1 · 完整候选文本第36项")).toBe(true);
  await app.press("minus-key");
  expect(app.shows("第 1 项 · 快捷键 1 · 你好")).toBe(true);
  await app.press("row-down");
  await app.press("close-bracket");
  await app.press("open-bracket");
  await app.press("confirm-word");
  expect(app.texts()).toContain("已提交：您");
  await app.press("open-bracket");
  expect(app.texts()).toContain("consumed 9 text 1 promoted 0");
  app.dispose();
});

test("empty expanded slice has no digit or space target and still closes via bracket", async () => {
  const app = await previewGrid({ addedFirst: true, sliceFailure: true, navigationKeys: true });
  await app.press("row-down");
  expect(app.texts()).toContain("当前无法展开候选");
  await app.press("digit1");
  await app.press("confirm-word");
  expect(app.texts()).toContain("已提交：—");
  await app.press("close-bracket");
  expect(app.shows("展开更多候选")).toBe(true);
  app.dispose();
});
