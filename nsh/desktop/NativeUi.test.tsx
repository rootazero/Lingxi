// No host.handlers: the same production UI can run on headless and real Windows.
// AiWorkbench.fixture owns an isolated native config under the ignored test tree.
import { expect, open, test } from "nsh/test";

test("native candidate supplement overflow keeps L1 accessible", async () => {
  const texts = Array.from({ length: 8 }, (_, index) => `候选${index}词语`);
  const aiTexts = ["补充甲是一条需要测量的长候选", "补充乙是另一条需要测量的长候选"];
  const app = await open("./CandidateView.fixture.tsx", { platform: "windows", width: 650, height: 620,
    host: { params: { nativeFixture: true, width: 280, texts, aiTexts, deferAi: true } } });
  try {
    await app.waitFor("候选 1 候选0词语");
    await app.setViewport(360, 620);
    const labels = texts.map((word, index) => `候选 ${index + 1} ${word}`).filter(label => app.shows(label));
    expect(labels.length).toBeGreaterThan(1);
    await app.press("送达补充候选");
    await app.waitFor("id:candidate-supplements");
    expect(labels.every(label => app.shows(label))).toBe(true);
    await app.press("展开更多候选");
    expect(texts.every((word, index) => app.shows(`候选 ${index + 1} ${word}`))).toBe(true);
    await app.press("候选 8 候选7词语");
    await app.waitFor("已选 L1：7");
    expect(aiTexts.every(word => !app.shows(`AI 候选 ${word}`))).toBe(true);
    await app.press("收起候选");
    await app.press(`AI 候选 ${aiTexts[0]}`);
    await app.waitFor("已选 AI：ai-0/1");
    await app.press(`AI 候选 ${aiTexts[1]}`);
    await app.waitFor("已选 AI：ai-1/1");
    await app.press("更新候选代次");
    expect(aiTexts.every(word => !app.shows(`AI 候选 ${word}`))).toBe(true);
  } finally {
    app.dispose();
  }
});

test("native Workbench preview selects a supplement without renumbering originals", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 820, height: 720,
    host: { params: { aiWords: true, twoAiWords: true, width: 398 } } });
  try {
    await app.waitFor("第 1 项 · 快捷键 1 · 你好");
    expect(app.shows("第 2 项 · 快捷键 2 · 你号")).toBe(true);
    expect(app.shows("id:candidate-ai-1")).toBe(true);
    expect(app.shows("id:candidate-ai-2")).toBe(true);
    await app.press("id:candidate-ai-1");
    await app.waitFor("已提交：妮你");
    expect(app.shows("id:candidate-ai-1")).toBe(false);
  } finally {
    app.dispose();
  }
});

test("native preferences smoke keeps ten pages and scheme choices usable", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：中文输入", { timeout: 20000 });
    const window = app.window("main");
    for (const [width, height] of [[820, 600], [780, 540]]) {
      // The initial Win32 frame can leave less client space than requested.
      await app.setViewport(width, height);
      await app.waitUntil(() => window.state()?.contentBounds.size.height === height, { timeout: 3000 });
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
      await app.press("输入方式：全拼");
      await app.press("应用输入设置");
      expect(app.texts()).toContain("输入方案：全拼");
      await app.press("输入方式：双拼");
      await app.press("小鹤双拼");
      expect(app.texts()).toContain("输入方案：全拼");
      await app.press("应用输入设置");
      expect(app.texts()).toContain("输入方案：小鹤双拼");
      await app.keyboard.press("Escape");
    }
  } finally {
    app.dispose();
  }
});

test("native preferences resolves only its isolated file without launching Explorer", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：高级", { timeout: 20000 });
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
    await app.waitFor("已核对隔离目标：file");
    expect(app.texts()).not.toContain("已在资源管理器中定位配置文件。");
    expect(app.texts()).not.toContain("无法打开位置：配置文件不存在");
  } finally {
    app.dispose();
  }
});

test("native preferences resolves its isolated directory without launching Explorer", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：高级", { timeout: 20000 });
    await app.press("设置分类：高级");
    await app.press("打开数据目录");
    await app.waitFor("已核对隔离目标：directory");
    expect(app.texts()).not.toContain("已打开数据目录。");
  } finally {
    app.dispose();
  }
});

test("native input preview opens the v toolbar and reports a missing catalog", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：中文输入", { timeout: 20000 });
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    await app.press("拼音输入框");
    await app.keyboard.press("v");
    await app.keyboard.press("space");
    await app.waitFor("Emoji／符号资源不可用");
    await app.press("关闭工具栏");
    expect(app.shows("关闭工具栏")).toBe(false);
  } finally {
    app.dispose();
  }
});

test("owned Workbench keyboard reaches both supplement slots and returns to L1", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 820, height: 720,
    host: { params: { aiWords: true, twoAiWords: true, width: 398 } } });
  try {
    await app.waitFor("拼音输入框");
    // Headless cannot capture Win32 keys. No other error is a successful run.
    try {
      await app.screenshot();
    } catch (error) {
      if (String(error).includes("a screenshot needs a real platform")) return;
      throw error;
    }
    await app.press("展开更多候选");
    await app.waitFor("第 8 项 · 妮好");
    expect(app.shows("id:candidate-ai-1")).toBe(false);
    expect(app.shows("id:candidate-ai-2")).toBe(false);
    await app.press("收起候选");
    await app.press("拼音输入框");
    const aiBackground = (word: string) => app.viewStyle(word === "妮你" ? "id:candidate-ai-1" : "id:candidate-ai-2")?.backgroundColor;
    const idle = aiBackground("妮你");
    expect(idle).toBeTruthy();
    // Native measurement can replace the estimate during initial keystrokes.
    for (let index = 0; index < 8 && aiBackground("妮你") === idle; index++) {
      await app.keyboard.press("Tab");
    }
    const selected = aiBackground("妮你");
    expect(selected).toBeTruthy();
    expect(selected).not.toBe(idle);
    expect(app.accessibility("AI 候选 · 第 6 项 · 快捷键 6 · 妮你")?.selected).toBe(true);
    await app.keyboard.press("Tab");
    expect(aiBackground("你妮")).toBe(selected);
    expect(app.accessibility("AI 候选 · 第 7 项 · 快捷键 7 · 你妮")?.selected).toBe(true);
    await app.keyboard.press("left");
    expect(aiBackground("妮你")).toBe(selected);
    await app.keyboard.press("left");
    expect(aiBackground("妮你")).toBe(idle);
    expect(aiBackground("你妮")).toBe(idle);
    await app.keyboard.press("Tab");
    expect(aiBackground("妮你")).toBe(selected);
    await app.keyboard.press("Tab");
    await app.keyboard.press("space");
    await app.waitFor("已提交：你妮");
    expect(app.shows("id:candidate-ai-2")).toBe(false);
  } finally {
    app.dispose();
  }
});

// Run with --target windows --foreground to exercise the verified branch.
// In background or headless tests, L1 works without recording private data.
test("native L1 history and Core statistics require an owned foreground target", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", {
    platform: "windows", width: 820, height: 600, host: { params: { verifiedHistory: true } },
  });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：统计", { timeout: 20000 });
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    await app.press("拼音输入框");
    for (const letter of "nihao") await app.keyboard.press(letter);
    await app.waitFor("第 1 项 · 快捷键 1 · 你好");
    await app.keyboard.press("space");
    await app.waitFor("已提交：你好");
    const fallback = app.texts().some((text) => text.includes("已回退到基础 L1 输入"));
    await app.press("设置");
    await app.press("设置分类：统计");
    await app.waitFor("累计约等于 0 本中文书（按每本 500 字估算）。");
    expect(app.texts().some((text) => text.includes(`活跃输入：${fallback ? 0 : 1} 天。`))).toBe(true);
    await app.press("设置分类：通用");
    await app.scroll("preferences-page-scroll", 1000);
    await app.press("刷新历史计数");
    if (fallback) {
      await app.waitFor("0 条 · 0 字节");
    } else {
      await app.waitUntil(() => app.texts().some((text) => /^1 条 · [1-9]/.test(text)), { timeout: 5000 });
    }
    await app.press("清空输入历史");
    await app.press("确认清空输入历史");
    await app.waitFor("0 条 · 0 字节");
  } finally {
    app.dispose();
  }
});

test("native candidate disclosure keeps original words reachable", async () => {
  const app = await open("./CandidateView.fixture.tsx", {
    platform: "windows", width: 640, height: 800,
    host: { params: { width: 280, aiTexts: ["很长很长的 AI 甲", "很长很长的 AI 乙"] } },
  });
  try {
    await app.waitFor("展开更多候选");
    await app.press("展开更多候选");
    expect(app.shows("收起候选")).toBe(true);
    expect(app.shows("候选 8 妮好")).toBe(true);
    await app.press("收起候选");
    expect(app.shows("展开更多候选")).toBe(true);
  } finally {
    app.dispose();
  }
});

test("native preview keeps expanded L1 on capture retry and clears it on focus loss", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：中文输入", { timeout: 20000 });
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    await app.press("拼音输入框");
    for (const letter of "nihao") await app.keyboard.press(letter);
    await app.waitFor("第 1 项 · 快捷键 1 · 你好");
    await app.press("展开更多候选");
    await app.waitFor("收起候选");
    await app.press("拼音输入框");
    await app.keyboard.press("Tab");
    expect(app.accessibility("第 2 项 · 快捷键 2 · 你号")?.selected).toBe(true);
    expect(app.shows("收起候选")).toBe(true);
    await app.press("设置");
    await app.waitFor("设置分类：中文输入");
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    expect(app.shows("收起候选")).toBe(false);
  } finally {
    app.dispose();
  }
});

test("collapsed preview keeps the live page and commits the visible seventh word once", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  const seventh = "第 7 项 · 快捷键 7 · 倪";
  const preview = async () => {
    await app.keyboard.press("ctrl+shift+p");
    await app.waitFor("拼音输入框");
    await app.press("拼音输入框");
  };
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：中文输入", { timeout: 20000 });
    await preview();
    for (const letter of "ni") await app.keyboard.press(letter);
    await app.waitFor(seventh);
    for (let index = 0; index < 6; index++) await app.keyboard.press("Tab");
    expect(app.accessibility(seventh)?.selected).toBe(true);
    await app.press("设置");
    await app.press("设置分类：候选窗口");
    await app.press("id:settings-page-size");
    await app.press("5 个");
    await app.waitFor("label:本地候选数：5 个");
    await preview();
    expect(app.accessibility(seventh)?.selected).toBe(true);
    await app.keyboard.press("space");
    expect(app.texts()).toContain("已提交：倪");
    for (const letter of "ni") await app.keyboard.press(letter);
    await app.waitFor("编码：ni");
    expect(app.texts().filter(text => /^[1-8]$/.test(text))).toEqual(["1", "2", "3", "4", "5"]);
  } finally {
    app.dispose();
  }
});
