import { expect, test } from "nsh/test";
import { DesktopHost, developmentDictionaryPaths } from "./native";
import type { DesktopSettings } from "./native";

test("DesktopHost types nihao and consumes the selected commit once", () => {
  const config: DesktopSettings = {
    inputScheme: "quanpin",
    jianpinEnabled: true,
    fuzzyMask: 0,
    pageSize: 8,
    // Native headless tests have no native fs/promises. Paused learning keeps
    // this integration test read-only; real persistence is covered in Rust.
    learningPaused: true,
    candidateOrientation: "horizontal",
    candidateHorizontalWidth: 398,
    showPinyinInCandidates: false,
  };
  const dictionaries = developmentDictionaryPaths();
  const host = new DesktopHost(
    config,
    dictionaries.basePath,
    dictionaries.domainPath,
    dictionaries.appPath,
    `${dictionaries.appPath}/.nsh/native-test-config.json`,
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
  const info = host.info();
  expect(info.error).toBe("");
  expect(info.info.scheme).toBe("quanpin");
  expect(info.info.schemeCode).toBe(0);
  expect(info.info.dictionaryPath).toBe(dictionaries.basePath);
  expect(info.info.entryCount).toBeGreaterThan(0);
  expect(info.info.keyCount).toBeGreaterThan(0);
  host.dispose();
});
