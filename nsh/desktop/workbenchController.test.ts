import { expect, test } from "nsh/test";
import { mapKeystroke, WorkbenchController } from "./workbenchController";
import type { WorkbenchHost } from "./workbenchController";
import type { DesktopKey, DesktopSettings, DesktopSnapshot } from "./native";

function snapshot(overrides: Partial<DesktopSnapshot> = {}): DesktopSnapshot {
  return {
    status: "ready",
    generation: 0,
    preedit: [],
    displayPinyin: "",
    rawInput: "",
    candidates: [],
    windowStart: 0,
    highlight: 0,
    hasMore: false,
    commit: "",
    error: "",
    ...overrides,
  };
}

class FakeHost implements WorkbenchHost {
  frame = snapshot({
    candidates: [{ text: "你好", keySpan: 2, kind: 0, source: 0, flags: 0 }],
    rawInput: "nihao",
  });
  keys: DesktopKey[] = [];
  persists = 0;
  persistResult = "";
  repeatedGeneration = false;
  settings: DesktopSettings = {
    inputScheme: "quanpin",
    jianpinEnabled: true,
    fuzzyMask: 0,
    pageSize: 8,
    learningPaused: true,
    candidateOrientation: "horizontal",
    candidateHorizontalWidth: 398,
    showPinyinInCandidates: true,
  };

  snapshot(): DesktopSnapshot { return { ...this.frame }; }
  applySettings(next: DesktopSettings) {
    this.settings = { ...next };
    return { settings: { ...this.settings }, snapshot: this.snapshot(), persistenceError: "" };
  }
  reloadConfig() {
    return { settings: { ...this.settings }, snapshot: this.snapshot(), persistenceError: "" };
  }
  info() {
    return {
      info: { dictionaryPath: "base.lx", entryCount: 1, keyCount: 1, hasLanguageModel: true, hasLearner: true, scheme: "quanpin", schemeCode: 0 },
      error: "",
    };
  }
  persist(): string { this.persists += 1; return this.persistResult; }
  select(index: number): DesktopSnapshot {
    if (!this.repeatedGeneration) this.frame.generation += 1;
    this.frame.commit = this.frame.candidates[index]?.text ?? "";
    return this.snapshot();
  }
  processKey(key: DesktopKey): DesktopSnapshot {
    this.keys.push(key);
    if (!this.repeatedGeneration) this.frame.generation += 1;
    this.frame.commit = "";
    if (key.key === "Escape") {
      this.frame.rawInput = "";
      this.frame.candidates = [];
    } else if (key.key === "Backspace") {
      this.frame.rawInput = this.frame.rawInput.slice(0, -1);
    } else if (key.key === "Enter") {
      this.frame.commit = this.frame.rawInput;
    } else if (key.key === " " && this.frame.candidates.length) {
      this.frame.commit = this.frame.candidates[this.frame.highlight]?.text ?? "";
    } else if (/^[1-9]$/.test(key.key) && this.frame.candidates.length) {
      return this.select(this.frame.windowStart + Number(key.key) - 1);
    } else if (key.key === "ArrowRight" || key.key === "Tab") {
      this.frame.highlight += key.shift ? -1 : 1;
    } else if (key.key === "ArrowLeft") {
      this.frame.highlight -= 1;
    } else if (["ArrowUp", "PageUp", "-", "["].includes(key.key)) {
      this.frame.windowStart -= 1;
    } else if (["ArrowDown", "PageDown", "=", "]"].includes(key.key)) {
      this.frame.windowStart += 1;
    } else if (key.text.length === 1) {
      this.frame.rawInput += key.text;
      this.frame.candidates = [];
    }
    return this.snapshot();
  }
}

function controller(host = new FakeHost()) {
  const timers: { callback: () => void; cancelled: boolean }[] = [];
  const value = new WorkbenchController(host, (callback) => {
    const timer = { callback, cancelled: false };
    timers.push(timer);
    return () => { timer.cancelled = true; };
  });
  return { host, value, timers };
}

test("letters and zero digits append raw input", () => {
  const { host, value } = controller();
  host.frame.candidates = [];
  host.frame.rawInput = "";
  value.key("n"); value.key("i"); value.key("0");
  expect(value.state.snapshot.rawInput).toBe("ni0");
});

test("digit one and two select zero-based visible candidates", () => {
  const { host, value } = controller();
  host.frame.candidates.push({ text: "泥", keySpan: 1, kind: 0, source: 0, flags: 0 });
  value.key("2");
  expect(host.keys.at(-1)?.key).toBe("2");
  expect(value.state.committedText).toBe("泥");
});

test("an unavailable digit does not commit or report an engine error", () => {
  const { value } = controller();
  expect(value.key("9")).toBe(true);
  expect(value.state.committedText).toBe("");
  expect(value.state.snapshot.status).toBe("ready");
});

test("space selects the current candidate", () => {
  const { value } = controller();
  value.key("space");
  expect(value.state.committedText).toBe("你好");
});

test("enter commits raw input when there are no candidates", () => {
  const { host, value } = controller();
  host.frame.candidates = [];
  value.key("enter");
  expect(value.state.committedText).toBe("nihao");
});

test("shift enter and space preserve the shift raw-input request", () => {
  const { host, value } = controller();
  value.key("shift+enter"); value.key("shift+space");
  expect(host.keys[0].shift).toBe(true);
  expect(host.keys[1].shift).toBe(true);
});

test("escape and backspace edit through the host", () => {
  const { value } = controller();
  value.key("backspace");
  expect(value.state.snapshot.rawInput).toBe("niha");
  value.key("escape");
  expect(value.state.snapshot.rawInput).toBe("");
});

test("arrows, paging and tab map to native navigation", () => {
  const { host, value } = controller();
  value.key("right"); value.key("shift+tab"); value.key("pageup"); value.key("pagedown");
  expect(host.keys.map((key) => key.key)).toEqual(["ArrowRight", "Tab", "PageUp", "PageDown"]);
  expect(host.keys[1].shift).toBe(true);
});

test("ctrl alt meta and unsupported shifted printables are ignored", () => {
  const { host, value } = controller();
  expect(value.key("ctrl+a")).toBe(false);
  expect(value.key("alt+enter")).toBe(false);
  expect(value.key("meta+space")).toBe(false);
  expect(value.key("shift+a")).toBe(false);
  expect(host.keys.length).toBe(0);
});

test("candidate click selects an absolute index", () => {
  const { value } = controller();
  expect(value.select(0)).toBe(true);
  expect(value.state.committedText).toBe("你好");
  expect(value.select(99)).toBe(false);
});

test("repeated commit in the same generation is appended once", () => {
  const { host, value } = controller();
  host.repeatedGeneration = true;
  value.select(0); value.select(0);
  expect(value.state.committedText).toBe("你好");
});

test("commit persistence debounces and blur flushes immediately", () => {
  const { host, value, timers } = controller();
  value.select(0);
  expect(host.persists).toBe(0);
  expect(timers.length).toBe(1);
  timers[0].callback();
  expect(host.persists).toBe(1);
  value.select(0); value.select(0);
  expect(timers[1].cancelled).toBe(true);
  value.blur();
  expect(host.persists).toBe(2);
  expect(timers[2].cancelled).toBe(true);
});

test("persistence errors stay in controller state", () => {
  const { host, value } = controller();
  host.persistResult = "disk full";
  value.flushPersistence();
  expect(value.state.persistenceError).toBe("disk full");
});

test("clearing committed output does not clear the engine or allow duplicate commits", () => {
  const { host, value } = controller();
  host.repeatedGeneration = true;
  value.select(0);
  value.clearCommitted();
  expect(value.state.committedText).toBe("");
  expect(value.state.snapshot.rawInput).toBe("nihao");
  value.select(0);
  expect(value.state.committedText).toBe("");
});

test("resource errors disable key and selection input", () => {
  const { host, value } = controller();
  host.frame.status = "resourceError";
  host.frame.error = "missing dictionary";
  value.state.snapshot = host.snapshot();
  expect(value.key("n")).toBe(false);
  expect(value.select(0)).toBe(false);
  expect(host.keys.length).toBe(0);
});

test("paging punctuation is literal without candidates", () => {
  expect(mapKeystroke("minus", false)?.key).toBe("char");
  expect(mapKeystroke("minus", true)?.key).toBe("-");
  expect(mapKeystroke("plus", true)?.key).toBe("=");
});

test("dictionary polling recovers first initialization and keeps commits across generation resets", () => {
  const host = new FakeHost();
  host.frame.status = "resourceError"; host.frame.error = "missing dictionary";
  let release: string | null = null;
  const value = new WorkbenchController({
    snapshot: () => host.snapshot(), processKey: (key) => host.processKey(key), select: (index) => host.select(index),
    info: () => host.info(), persist: () => host.persist(), applySettings: (settings) => host.applySettings(settings), reloadConfig: () => host.reloadConfig(),
    dictionaryUpdates: () => JSON.stringify({ phase: release ? "current" : "failed", activeReleaseId: release, policy: { automaticChecks: true, automaticInstall: false } }),
  });
  value.pollDictionaryUpdates();
  expect(value.key("n")).toBe(false);
  host.frame.status = "ready"; host.frame.error = ""; release = "2026.11.13.1";
  value.pollDictionaryUpdates();
  value.select(0);
  expect(value.state.committedText).toBe("你好");
  host.frame = snapshot({ candidates: [{ text: "新版", keySpan: 1, kind: 0, source: 0, flags: 0 }] });
  release = "2026.11.13.2";
  value.pollDictionaryUpdates();
  value.select(0);
  expect(value.state.committedText).toBe("你好新版");
  expect(value.state.dictionaryUpdates?.activeReleaseId).toBe(release);
  value.dispose();
});

test("dictionary commands preserve explicit policy and stop after disposal", () => {
  const host = new FakeHost();
  const commands: string[] = [];
  const value = new WorkbenchController({
    snapshot: () => host.snapshot(), processKey: (key) => host.processKey(key), select: (index) => host.select(index),
    info: () => host.info(), persist: () => host.persist(), applySettings: (settings) => host.applySettings(settings), reloadConfig: () => host.reloadConfig(),
    dictionaryUpdateCommand: (action, checks, install) => { commands.push(`${action}:${checks}:${install}`); return JSON.stringify({ phase: "available", policy: { automaticChecks: checks, automaticInstall: install } }); },
  });
  value.dictionaryUpdate("policy", false, true);
  value.dictionaryUpdate("install");
  expect(commands.join(",")).toBe("policy:false:true,install:false:true");
  value.dispose(); value.dictionaryUpdate("check");
  expect(commands.length).toBe(2);
});
