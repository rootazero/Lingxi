import { expect, open } from "nsh/test";

export async function exerciseWorkbenchKeyboard(driver: "controlled" | "native" | "foreground") {
  const controlled = driver === "controlled";
  const capture = controlled ? { controlledCapture: true, injectLookup: true, controlLookup: "navigation" } : {};
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 820, height: 720,
    host: { params: { aiWords: true, twoAiWords: true, width: 580, ...capture } } });
  try {
    await app.waitFor("拼音输入框");
    await app.press("拼音输入框");
    const fallback = app.texts().some(text => text.includes("已回退到基础 L1 输入"));
    if (driver === "foreground" || controlled) expect(fallback).toBe(false);
    if (fallback) {
      // A background HWND has no verified input capture. Tab must still select L1.
      await app.keyboard.press("Tab");
      await app.keyboard.press("space");
      await app.waitFor("已提交：你号");
      expect(app.shows("id:candidate-ai-1")).toBe(false);
      return;
    }
    const actions = { Tab: "next-word", left: "previous-word", space: "confirm-word", "ctrl+/": "fixture-control-slash" };
    const press = (key: keyof typeof actions) => controlled ? app.press(actions[key]) : app.keyboard.press(key);
    await app.press("展开更多候选");
    await app.waitFor("第 8 项 · 快捷键 8 · 妮好");
    expect(app.shows("id:candidate-ai-1")).toBe(false);
    await app.press("收起候选");
    await app.press("拼音输入框");
    // Moving L1 focus changes the generation. Request supplements only at the L1 boundary.
    for (let index = 1; index < 8; index++) await press("Tab");
    expect(app.shows("id:candidate-ai-1")).toBe(false);
    await press("ctrl+/");
    await app.waitFor("AI 候选 · 第 9 项 · 快捷键 9 · 妮你");
    await app.waitFor("AI 候选 · 第 10 项 · 快捷键 0 · 你妮");
    const aiBackground = (word: string) => app.viewStyle(word === "妮你" ? "id:candidate-ai-1" : "id:candidate-ai-2")?.backgroundColor;
    const idle = aiBackground("妮你");
    expect(idle).toBeTruthy();
    await press("Tab");
    const selected = aiBackground("妮你");
    expect(selected).toBeTruthy();
    expect(selected).not.toBe(idle);
    await press("Tab");
    expect(aiBackground("你妮")).toBe(selected);
    await press("left");
    expect(aiBackground("妮你")).toBe(selected);
    await press("left");
    expect(aiBackground("妮你")).toBe(idle);
    expect(aiBackground("你妮")).toBe(idle);
    await press("Tab");
    expect(aiBackground("妮你")).toBe(selected);
    await press("Tab");
    await press("space");
    await app.waitFor("已提交：你妮");
    expect(app.shows("id:candidate-ai-2")).toBe(false);
  } finally {
    app.dispose();
  }
}
