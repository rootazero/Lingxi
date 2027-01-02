import { expect, test } from "nsh/test";
import { DesktopHost, contractVersion, developmentDictionaryPaths } from "./native";
import type { AiSettingsUpdate, DesktopSettings } from "./native";

const wrapperContractVersion = contractVersion;

test("native and wrapper contract versions agree at version 8", async () => {
  const { contractVersion } = await import("lingxi-desktop/native");
  expect(contractVersion()).toBe("8");
  expect(wrapperContractVersion()).toBe(contractVersion());
});

test("DesktopHost persists AI preferences without exposing the configured key", () => {
  const configName = `native-ai-settings-${Date.now()}.json`;
  const host = contractHost({}, configName);
  const current = host.aiPreferences();
  const update: AiSettingsUpdate = {
    masterEnabled: true,
    l2Enabled: true,
    l3AutoConsent: true,
    provider: "local",
    replacementSlots: current.replacementSlots,
    localEndpoint: current.localEndpoint,
    localModel: "fixture-local-model",
    cloudEndpoint: current.cloudEndpoint,
    cloudModel: current.cloudModel,
    responseSpeed: current.responseSpeed,
    cloudKeyAction: "keep",
    cloudKey: "",
  };
  expect(current.replacementSlots).toBe(2);
  expect(host.setCandidateSlots(0).saved).toBe(false);
  expect(host.setCandidateSlots(3).saved).toBe(false);
  const count = host.setCandidateSlots(1);
  expect(count.saved).toBe(true);
  expect(count.preferences.provider).toBe(current.provider);
  expect(count.preferences.masterEnabled).toBe(current.masterEnabled);
  expect(count.preferences.replacementSlots).toBe(1);
  const saved = host.configureAi(update);
  expect(saved.saved).toBe(true);
  expect(saved.preferences.masterEnabled).toBe(true);
  expect(saved.preferences.replacementSlots).toBe(1);
  expect(saved.preferences.localModel).toBe("fixture-local-model");
  expect(saved.preferences.hasCloudKey).toBe(false);
  expect(JSON.stringify(saved.preferences)).not.toContain("cloudKey");
  host.dispose();

  const reloaded = contractHost({}, configName);
  const persisted = reloaded.aiPreferences();
  expect(persisted.masterEnabled).toBe(true);
  expect(persisted.l2Enabled).toBe(true);
  expect(persisted.l3AutoConsent).toBe(true);
  expect(persisted.replacementSlots).toBe(1);
  expect(persisted.localModel).toBe("fixture-local-model");
  expect(persisted.hasCloudKey).toBe(false);
  reloaded.dispose();
});

test("DesktopHost types nihao and consumes the selected commit once", () => {
  const config: DesktopSettings = {
    inputScheme: "quanpin",
    inputModeSwitchKey: "shift",
    chinesePunctuationMode: "fullwidth",
    englishPunctuationMode: "halfwidth",
    smartPunctuationEnabled: true,
    jianpinEnabled: true,
    fuzzyMask: 0,
    pageSize: 8,
    selectionThreshold: 1,
    // Native headless tests have no native fs/promises. Paused learning keeps
    // this integration test read-only; real persistence is covered in Rust.
    learningPaused: true,
    englishCandidatesEnabled: true,
    emojiCandidatesEnabled: true,
    candidateOrientation: "horizontal",
    candidateHorizontalWidth: 398,
    showPinyinInCandidates: false,
  };
  const dictionaries = developmentDictionaryPaths();
  const host = new DesktopHost(
    config,
    dictionaries.basePath,
    dictionaries.domainPath,
    `${dictionaries.appPath}/.nsh/test-data/native-l1-learning`,
    `${dictionaries.appPath}/.nsh/test-data/native-test-config.json`,
  );

  expect(host.snapshot().error).toBe("");
  expect(host.snapshot().status).toBe("ready");
  let typed = host.snapshot();
  for (const character of "nihao") {
    typed = host.processKey({
      key: character,
      text: character,
      shift: false,
      ctrl: false,
      alt: false,
    });
  }
  expect(typed.status).toBe("ready");
  expect(typed.rawInput).toBe("nihao");
  expect(typed.generation).toBeGreaterThan(0);
  expect(typed.candidates.length).toBeGreaterThan(0);
  expect(typed.candidates[0].text.length).toBeGreaterThan(0);

  const expected = typed.candidates[0].text;
  const selected = host.processKey({
    key: "1",
    text: "1",
    shift: false,
    ctrl: false,
    alt: false,
  });
  expect(selected.commit).toBe(expected);
  expect(selected.generation).toBeGreaterThan(typed.generation);
  expect(host.consumeCommit()).toBe(expected);
  expect(host.consumeCommit()).toBe("");
  expect(host.snapshot().commit).toBe("");
  expect(host.persist()).toBe("");
  const settings = host.settings();
  expect(settings.persistenceError).toBe("");
  expect(settings.settings.inputScheme).toBe("quanpin");
  expect(settings.settings.pageSize).toBe(8);
  expect(settings.settings.selectionThreshold).toBe(1);
  const info = host.info();
  expect(info.error).toBe("");
  expect(info.info.scheme).toBe("quanpin");
  expect(info.info.schemeCode).toBe(0);
  expect(info.info.dictionaryPath).toBe(dictionaries.basePath);
  expect(info.info.entryCount).toBeGreaterThan(0);
  expect(info.info.keyCount).toBeGreaterThan(0);
  host.dispose();
});

test("DesktopHost numeric selection uses page-local candidates and absolute page offsets", () => {
  const host = contractHost({ pageSize: 3 });
  const typed = contractType(host, "nihao");
  expect(typed.hasMore).toBe(true);

  const firstPage = host.processKey(contractKey("PageDown"));
  expect(firstPage.windowStart).toBeGreaterThan(0);
  expect(firstPage.candidates.length).toBeGreaterThan(0);
  const firstExpected = firstPage.candidates[0].text;
  const firstSelected = host.processKey(contractKey("1", "1"));
  expect(firstSelected.commit).toBe(firstExpected);
  expect(host.consumeCommit()).toBe(firstExpected);
  expect(host.consumeCommit()).toBe("");
  host.dispose();

  const lastHost = contractHost({ pageSize: 3 });
  contractType(lastHost, "nihao");
  const lastPage = lastHost.processKey(contractKey("PageDown"));
  const lastOffset = lastPage.candidates.length;
  expect(lastOffset).toBeGreaterThan(0);
  expect(lastOffset).toBeLessThanOrEqual(9);
  const lastExpected = lastPage.candidates[lastOffset - 1].text;
  const lastSelected = lastHost.processKey(contractKey(String(lastOffset), String(lastOffset)));
  expect(lastSelected.commit).toBe(lastExpected);
  expect(lastHost.consumeCommit()).toBe(lastExpected);
  expect(lastHost.consumeCommit()).toBe("");
  lastHost.dispose();
});

test("DesktopHost ignores numeric keys outside the current page", () => {
  const host = contractHost({ pageSize: 3 });
  contractType(host, "nihao");
  const paged = host.processKey(contractKey("PageDown"));
  const before = host.snapshot();
  const unavailable = host.processKey(contractKey(String(paged.candidates.length + 1)));
  expect(unavailable.generation).toBe(before.generation);
  expect(unavailable.commit).toBe("");
  expect(unavailable.rawInput).toBe(before.rawInput);
  host.dispose();
});

// These tests exercise the real native contract. Linux runs the same tests once
// Task 3 supplies its platform adapter; no simulated Linux host is used here.
function contractHost(settings: Partial<DesktopSettings> = {}, configName = "native-contract-config.json") {
  const dictionaries = developmentDictionaryPaths();
  return new DesktopHost(
    {
      inputScheme: "quanpin",
      inputModeSwitchKey: "shift",
      chinesePunctuationMode: "fullwidth",
      englishPunctuationMode: "halfwidth",
      smartPunctuationEnabled: true,
      jianpinEnabled: true,
      fuzzyMask: 0,
      pageSize: 3,
      selectionThreshold: 1,
      learningPaused: true,
      englishCandidatesEnabled: true,
      emojiCandidatesEnabled: true,
      candidateOrientation: "horizontal",
      candidateHorizontalWidth: 398,
      showPinyinInCandidates: false,
      ...settings,
    },
    dictionaries.basePath,
    dictionaries.domainPath,
    `${dictionaries.appPath}/.nsh/test-data/${configName}-learning`,
    `${dictionaries.appPath}/.nsh/test-data/${configName}`,
  );
}

function contractKey(key: string, text = "") {
  return { key, text, shift: false, ctrl: false, alt: false };
}

function contractType(host: DesktopHost, text: string) {
  let result = host.snapshot();
  for (const character of text) result = host.processKey(contractKey(character, character));
  return result;
}

function contractInput(phase: string, logicalKey = "", decodedText = "") {
  return {
    phase, logicalKey, decodedText, shift: false, ctrl: false, alt: false,
    meta: false, capsLock: false, altGr: false, repeat: false,
  };
}

test("DesktopHost native input bridge preserves text commands, mode state and commit-once", () => {
  const host = contractHost({ pageSize: 3 }, "native-input-stream.json");
  let typed = host.snapshot();
  for (const character of "nihao") typed = host.processInput(contractInput("text", character, character));
  expect(typed.rawInput).toBe("nihao");
  expect(host.inputState().mode).toBe("chinese");

  const selected = host.processInput(contractInput("text", "1", "1"));
  expect(selected.commit).toBeTruthy();
  expect(host.consumeCommit()).toBe(selected.commit);
  expect(host.consumeCommit()).toBe("");

  host.setInputMode("english");
  expect(host.inputState().mode).toBe("english");
  const direct = host.processInput(contractInput("text", "-", "-"));
  expect(direct.commit).toBe("-");
  expect(host.consumeCommit()).toBe("-");
  expect(host.consumeCommit()).toBe("");

  host.setInputMode("chinese");
  for (const character of "ni") host.processInput(contractInput("text", character, character));
  const entered = host.processInput(contractInput("key_down", "Enter"));
  expect(entered.commit).toBeTruthy();
  expect(host.consumeCommit()).toBe(entered.commit);
  expect(host.consumeCommit()).toBe("");

  const beforeInvalid = host.snapshot();
  const invalid = host.processInput(contractInput("invalid"));
  expect(invalid.generation).toBe(beforeInvalid.generation);
  expect(host.inputState().punctuationMode).toBe("fullwidth");
  const applied = host.applySettings({
    ...host.settings().settings,
    inputModeSwitchKey: "disabled",
    chinesePunctuationMode: "halfwidth",
    englishPunctuationMode: "fullwidth",
  });
  expect(applied.settings.inputModeSwitchKey).toBe("disabled");
  expect(applied.settings.chinesePunctuationMode).toBe("halfwidth");
  expect(applied.settings.englishPunctuationMode).toBe("fullwidth");
  host.setInputMode("english");
  const punctuation = host.processInput(contractInput("text", ",", ","));
  expect(punctuation.commit).toBe("，");
  expect(host.consumeCommit()).toBe("，");
  expect(host.consumeCommit()).toBe("");
  host.dispose();
});
test("DesktopHost bridge preserves decoded non-US English text and consumes each commit once", () => {
  const host = contractHost({}, "native-input-non-us.json");
  host.setInputMode("english");
  for (const decodedText of ["é", "🙂"]) {
    const result = host.processInput(contractInput("text", decodedText, decodedText));
    expect(result.commit).toBe(decodedText);
    expect(result.rawInput).toBe("");
    expect(host.consumeCommit()).toBe(decodedText);
    expect(host.consumeCommit()).toBe("");
  }
  host.dispose();
});
test("native contract exposes version 8 and round-trips every selection threshold", () => {
  expect(contractVersion()).toBe("8");
  for (const threshold of [0, 1, 2, 3, 4]) {
    const host = contractHost({}, `native-selection-threshold-${threshold}.json`);
    const next: DesktopSettings = {
      inputScheme: "quanpin",
      inputModeSwitchKey: "shift",
      chinesePunctuationMode: "fullwidth",
      englishPunctuationMode: "halfwidth",
      smartPunctuationEnabled: true,
      jianpinEnabled: true,
      fuzzyMask: 0,
      pageSize: 8,
      learningPaused: true,
      englishCandidatesEnabled: true,
      emojiCandidatesEnabled: true,
      candidateOrientation: "horizontal",
      candidateHorizontalWidth: 398,
      showPinyinInCandidates: false,
      selectionThreshold: threshold,
    };
    const applied = host.applySettings(next);
    expect(applied.persistenceError).toBe("");
    expect(applied.settings.selectionThreshold).toBe(threshold);
    expect(host.settings().settings.selectionThreshold).toBe(threshold);
    host.dispose();

    const reloaded = contractHost({}, `native-selection-threshold-${threshold}.json`);
    expect(reloaded.reloadConfig().settings.selectionThreshold).toBe(threshold);
    reloaded.dispose();
  }
});


test("DesktopHost projects native output and native clear/undo without replaying commits", () => {
  const host = contractHost({}, "native-output-bridge.json");
  const typed = contractType(host, "nihao");
  const selected = host.select(typed.windowStart);
  const output = host.outputSnapshot();
  expect(output.text).toBe(selected.commit);
  expect(output.revision).toBeGreaterThan(0);
  expect(output.canUndo).toBe(true);
  const proof = host.outputProof();
  expect(proof.eligible).toBe(true);
  expect(proof.readback).toBe(selected.commit);
  expect(host.consumeCommit()).toBe(selected.commit);
  expect(host.consumeCommit()).toBe("");
  expect(host.outputSnapshot().text).toBe(selected.commit);

  expect(host.undoOutput(output.revision)).toBe(true);
  expect(host.outputSnapshot().text).toBe("");
  expect(host.outputProof().eligible).toBe(false);
  expect(host.consumeCommit()).toBe("");

  const reselected = host.select(host.snapshot().windowStart);
  expect(reselected.commit).toBe("");
  host.clearOutput();
  expect(host.outputSnapshot().text).toBe("");
  expect(host.outputProof().eligible).toBe(false);
  host.dispose();
});

test("native proof status fails closed after input invalidates the owner epoch", () => {
  const host = contractHost({}, "native-output-proof-status.json");
  const typed = contractType(host, "nihao");
  host.select(typed.windowStart);
  expect(host.outputProof().eligible).toBe(true);
  host.processKey(contractKey("n", "n"));
  const proof = host.outputProof();
  expect(proof.eligible).toBe(false);
  expect(proof.readback).toBe("");
  expect(host.outputSnapshot().text).toBe("你好");
  host.dispose();
});
test("native proof status fails closed for direct untrusted output", () => {
  const host = contractHost({}, "native-output-untrusted.json");
  host.setInputMode("english");
  const direct = host.processInput(contractInput("text", "x", "x"));
  expect(direct.commit).toBe("x");
  const proof = host.outputProof();
  expect(proof.eligible).toBe(false);
  expect(proof.readback).toBe("");
  expect(host.outputSnapshot().text).toBe("x");
  host.dispose();
});
test("DesktopHost exposes typed dictionary and learning maintenance values from the real bridge", () => {
  const host = contractHost({}, "native-task4-maintenance.json");
  const library = host.dictionaryLibrary();
  expect(library.entries.length).toBeGreaterThanOrEqual(2);
  expect(library.entries.some((entry) => entry.role === "base")).toBe(true);
  expect(library.entries.some((entry) => entry.bundled)).toBe(true);
  expect(library.effectiveBaseId).toBeTruthy();
  const statistics = host.learningStatistics();
  expect(typeof statistics.statistics.learningEnabled).toBe("boolean");
  expect(statistics.error ?? "").toBe("");
  const selected = host.selectBaseDictionary(library.effectiveBaseId);
  expect(selected.library.effectiveBaseId).toBe(library.effectiveBaseId);
  expect(selected.cancelled).toBe(false);
  const clearStatistics = host.clearLearningStatistics();
  expect(typeof clearStatistics.applied).toBe("boolean");
  expect(clearStatistics.statistics).toBeTruthy();
  const clearExpressions = host.clearPersonalExpressions();
  expect(typeof clearExpressions.applied).toBe("boolean");
  expect(clearExpressions.statistics).toBeTruthy();
  host.dispose();
});

test("DesktopHost returns production operation conversions for overwrite, applied and learning outcomes", () => {
  const host = contractHost({}, "native-task4-operation-results.json");
  const library = host.dictionaryLibrary();
  const entry = library.entries[0];
  const overwrite = host.exportDictionary(entry.id, entry.path, false);
  expect(typeof overwrite.applied).toBe("boolean");
  expect(typeof overwrite.saved).toBe("boolean");
  expect(typeof overwrite.cancelled).toBe("boolean");
  expect(overwrite.error ?? "").toBeTruthy();
  const selected = host.selectBaseDictionary(library.effectiveBaseId);
  expect(selected.library.entries.length).toBeGreaterThanOrEqual(2);
  expect(typeof selected.applied).toBe("boolean");
  expect(typeof selected.saved).toBe("boolean");
  expect(selected.cancelled).toBe(false);
  const statistics = host.learningStatistics();
  expect(typeof statistics.statistics.userWords).toBe("number");
  expect(typeof statistics.applied).toBe("boolean");
  expect(typeof (statistics.error ?? "")).toBe("string");
  const cleared = host.clearLearningStatistics();
  expect(typeof cleared.statistics.counts).toBe("number");
  expect(typeof cleared.statistics.ngrams).toBe("number");
  expect(typeof cleared.applied).toBe("boolean");
  expect(typeof (cleared.error ?? "")).toBe("string");
  host.dispose();
});
test("DesktopHost snapshots own nested values across mutations and later calls", () => {
  const host = contractHost();
  const old = contractType(host, "ni");
  const saved = JSON.stringify(old);
  const copy = host.snapshot();
  copy.candidates[0].text = "mutated candidate";
  copy.preedit[0].text = "mutated preedit";
  expect(JSON.stringify(host.snapshot())).toBe(saved);
  contractType(host, "hao");
  host.processKey(contractKey("Backspace"));
  expect(JSON.stringify(old)).toBe(saved);
  host.dispose();
});


test("DesktopHost selects absolute indices after paging and consumes each commit once", () => {
  const host = contractHost();
  const initial = contractType(host, "nihao");
  expect(initial.hasMore).toBe(true);
  const paged = host.processKey(contractKey("PageDown"));
  expect(paged.windowStart).toBeGreaterThan(0);
  const expected = paged.candidates[0].text;
  const selected = host.select(paged.windowStart);
  expect(selected.status).toBe("ready");
  expect(selected.commit).toBe(expected);
  expect(host.consumeCommit()).toBe(expected);
  expect(host.consumeCommit()).toBe("");
  expect(host.snapshot().commit).toBe("");
  expect(selected.commit).toBe(expected);
  expect(host.persist()).toBe("");
  expect(host.consumeCommit()).toBe("");
  host.dispose();
});

test("DesktopHost retains the previous valid snapshot on engine error and recovers", () => {
  const host = contractHost();
  const before = contractType(host, "nihao");
  const failed = host.select(0xffffffff);
  expect(failed.status).toBe("engineError");
  expect(failed.error.length).toBeGreaterThan(0);
  expect({ ...failed, status: before.status, error: before.error }).toEqual(before);
  expect(host.snapshot()).toEqual(failed);
  const recovered = host.processKey(contractKey("a", "a"));
  expect(recovered.status).toBe("ready");
  expect(recovered.error).toBe("");
  expect(recovered.rawInput).toBe("nihaoa");
  host.dispose();
});

test("DesktopHost exposes unavailable supplemental source reasons and effective flags", () => {
  const host = contractHost({ englishCandidatesEnabled: true, emojiCandidatesEnabled: true });
  const sources = host.supplementalSources();
  expect(sources.pending).toBe(false);
  expect(sources.english.available).toBe(false);
  expect(sources.english.enabled).toBe(false);
  expect(sources.english.error).toContain("not provided by explicit host constructor");
  expect(sources.emoji.available).toBe(false);
  expect(sources.emoji.enabled).toBe(false);
  expect(sources.emoji.error).toContain("not provided by explicit host constructor");
  expect(host.settings().settings.englishCandidatesEnabled).toBe(false);
  expect(host.settings().settings.emojiCandidatesEnabled).toBe(false);
  host.dispose();
});
test("DesktopHost reports deferred source replacement and drains it after composition becomes idle", () => {
  const host = contractHost({ englishCandidatesEnabled: false, emojiCandidatesEnabled: false }, "native-supplemental-pending.json");
  contractType(host, "nihao");
  const baseline = host.settings().settings;
  const applied = host.applySettings({
    ...baseline,
    selectionThreshold: 4,
    englishCandidatesEnabled: true,
    emojiCandidatesEnabled: true,
  });
  expect(applied.settings.selectionThreshold).toBe(4);
  expect(applied.settings.englishCandidatesEnabled).toBe(false);
  expect(applied.settings.emojiCandidatesEnabled).toBe(false);
  expect(applied.persistenceError).toBe("");
  expect(host.supplementalSources().pending).toBe(true);
  expect(host.supplementalSources().pendingMessage).toContain("当前组合结束");
  expect(host.snapshot().error).toBe("");

  const idle = host.processKey(contractKey("Escape"));
  expect(idle.rawInput).toBe("");
  expect(host.supplementalSources().pending).toBe(false);
  expect(host.settings().settings.selectionThreshold).toBe(4);
  expect(host.settings().settings.englishCandidatesEnabled).toBe(false);
  expect(host.settings().settings.emojiCandidatesEnabled).toBe(false);
  host.dispose();
});
test("DesktopHost round-trips every public settings field through apply, settings and reload", () => {
  const host = contractHost();
  const next: DesktopSettings = {
    inputScheme: "xiaohe",
    inputModeSwitchKey: "shift",
    chinesePunctuationMode: "fullwidth",
    englishPunctuationMode: "halfwidth",
    smartPunctuationEnabled: true,
    jianpinEnabled: false,
    fuzzyMask: 0x7ff,
    pageSize: 5,
    pagingKeys: "brackets",
    spacingHanLatin: true,
    spacingHanDigit: true,
    dateTimeCandidatesEnabled: false,
    vShortcutsEnabled: false,
    privacyMode: true,
    workbenchDisableAi: true,
    workbenchDisableLearning: true,
    workbenchDisableHistory: true,
    workbenchHistory: { enabled: true, ttlDays: 60, maxRecords: 500, maxMib: 5 },
    voice: { enabled: false, overlayDismissMs: 20_000, windowsPreviewKey: "F9" },
    auxiliary: { enabled: true, trigger: "=", showAnnotations: true, keepEmpty: false },
    learningPaused: true,
    englishCandidatesEnabled: false,
    emojiCandidatesEnabled: false,
    candidateOrientation: "vertical",
    candidateHorizontalWidth: 800,
    showPinyinInCandidates: true,
    selectionThreshold: 4,
  };
  const applied = host.applySettings(next);
  expect(applied.persistenceError).toBe("");
  expect(applied.snapshot.status).toBe("ready");
  expect(applied.settings).toEqual(next);
  applied.settings.candidateOrientation = "horizontal";
  expect(host.settings().settings).toEqual(next);
  const reloaded = contractHost({}, "native-contract-config.json");
  const loaded = reloaded.reloadConfig();
  expect(loaded.persistenceError).toBe("");
  expect(loaded.settings).toEqual(next);
  expect(reloaded.settings().settings).toEqual(next);
  reloaded.dispose();
  host.dispose();
});

// Catches leaking write-only secrets or treating saving as a send grant in the real bridge.
test("native AI key actions and separate grants retain redacted state", async () => {
  const name = `native-ai-grants-${Date.now()}.json`;
  const host = contractHost({}, name);
  const p = host.aiPreferences();
  const update: AiSettingsUpdate = { ...p, provider: "cloud", responseSpeed: "balanced",
    cloudKeyAction: "replace", cloudKey: "synthetic-write-only-key" };
  expect(host.configureAi(update).saved).toBe(true);
  expect(host.aiPreferences().responseSpeed).toBe("balanced");
  expect(host.aiPreferences().hasCloudKey).toBe(true);
  expect(host.aiPreferences().cloudConsent?.granted ?? false).toBe(false);
  expect(JSON.stringify(host.aiPreferences())).not.toContain("synthetic-write-only-key");
  const granted = host.setCloudConsent("cloud-rewrite-v1:produced-text", true, host.aiState().cloudTarget);
  expect(granted.saved).toBe(true);
  expect(granted.preferences.cloudConsent?.target === host.aiState().cloudTarget).toBe(true);
  expect(host.setCloudConsent("cloud-rewrite-v1:produced-text", true, "stale").saved).toBe(false);
  expect(granted.preferences.cloudConsent?.fieldScope).toBe("cloud-rewrite-v1:produced-text");
  const scopeChanged = host.setCloudConsent("cloud-l3-auto-v1:produced-sentence", true, host.aiState().cloudTarget);
  expect(scopeChanged.preferences.cloudConsent?.fieldScope).toBe("cloud-l3-auto-v1:produced-sentence");
  expect(host.setCloudConsent("all-fields", true, host.aiState().cloudTarget).saved).toBe(false);
  expect(host.setCloudConsent("cloud-l3-auto-v1:produced-sentence", false, host.aiState().cloudTarget).preferences.cloudConsent?.granted).toBe(false);
  expect(host.configureAi({ ...update, cloudKeyAction: "keep", cloudKey: "ignored-replacement" }).preferences.hasCloudKey).toBe(true);
  expect(host.configureAi({ ...update, cloudKeyAction: "clear", cloudKey: "" }).preferences.hasCloudKey).toBe(false);
  host.dispose();
});
// Catches holding a class borrow across the async bridge and accidentally disabling synchronous L1.
test("native async advance default-off leaves synchronous L1 and commit once intact", async () => {
  const host = contractHost({}, `native-ai-off-${Date.now()}.json`);
  const pending = host.advanceAi();
  const typed = contractType(host, "nihao");
  expect(typed.rawInput).toBe("nihao");
  const selected = host.select(typed.windowStart);
  const output = host.outputSnapshot();
  expect(output.text).toBe(selected.commit);
  await pending;
  expect(host.outputSnapshot().text).toBe(output.text);
  expect(host.consumeCommit()).toBe(selected.commit);
  expect(host.consumeCommit()).toBe("");
  const rewrite = await host.startRewrite();
  expect(rewrite.preview == null).toBe(true);
  expect(host.outputSnapshot().text).toBe(output.text);
  host.dispose();
});

test("native AI Scheduler wakes and reports local failure without blocking newer L1 input", async () => {
  const host = contractHost({}, `native-ai-local-failure-${Date.now()}.json`);
  const p = host.aiPreferences();
  expect(host.configureAi({ ...p, provider: "local", masterEnabled: true, l2Enabled: true,
    localEndpoint: "http://127.0.0.1:1/v1/chat/completions", localModel: "isolated-unavailable-model",
    cloudKeyAction: "keep", cloudKey: "" }).saved).toBe(true);
  const first = contractType(host, "ni");
  host.setAiFirstRow(first.generation, first.candidates.length);
  const oldWake = host.advanceAi();
  const latest = contractType(host, "hao");
  expect(latest.rawInput).toBe("nihao");
  host.setAiFirstRow(latest.generation, latest.candidates.length);
  const latestWake = host.advanceAi();
  await oldWake;
  await latestWake;
  expect(host.snapshot().rawInput).toBe("nihao");
  // A real refused connection may outlive the canonical Scheduler deadline.
  // Both failures are safe; a wrong admission origin must fail this assertion.
  const status = host.aiState().l2Status;
  expect(status.includes("Transport") || status.includes("Expired")).toBe(true);
  expect(host.aiState().words.length).toBe(0);
  expect(host.outputSnapshot().text).toBe("");
  expect(host.select(latest.windowStart).commit.length).toBeGreaterThan(0);
  expect(host.consumeCommit().length).toBeGreaterThan(0);
  expect(host.consumeCommit()).toBe("");
  host.dispose();
});
