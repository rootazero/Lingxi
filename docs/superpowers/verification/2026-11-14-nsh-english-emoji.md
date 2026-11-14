# English and Emoji formal package verification — 2026-11-14

Task4's mandatory English/Emoji proof is complete, pending the parent's fresh Task4 review and whole-branch milestone-A gate. This report covers the official Windows directory package and ZIP, not milestones B–F. Native Preferences Tab/Space/Enter acceptance remains intentionally **OPEN until milestone F**. No physical Preferences keyboard pass is claimed.

## Source and package identity

The original Task4 base is `77c450ea9241d58c3cdfac02184ceffe3af1a47e`. Three narrowly approved corrections were required by real package failures: `ffce14eddf8039a645821b4041b32fd1f3b6fd9f` (`fix(nsh): retain packaged resource manifest`) retains the existing manifest URL asset; `d2a9fe34d8291fe8f21eb3944a872e1c370209c9` (`fix(windows): enforce packaged resource manifest`) consumes that manifest at actual runtime resource admission. `3557bd84cf91223a3847b44c64b181ac0bf6db51` (`fix(nsh): consume host commits once`) replaces generation-based UI commit deduplication with the native host’s existing once-consumption channel. No core, public C ABI, native bridge, frame fields, contract version, macOS, generated runtime or dependency changes were made.

The successful final release was built from **`3557bd84cf91223a3847b44c64b181ac0bf6db51`**, captured in `task4-build-v5-source.sha` before invoking the existing build script. Later documentation-only commits are binary-source equivalent; they do not change the claimed build source.

The native EXE is byte-identical to the prior d2a9fe34 package because the latest correction is TypeScript. The current runtime bundle and ZIP differ. `task4-package-payload-identity-v5.json` verifies all 11 directory-package files against their ZIP entries, including the actual UI bundle and all copied non-resource payloads. `task4-native-package-bindings-v5.json` binds each of the 60 native record package paths to that same bundle by a post-capture read-only hash check; file modification times precede recorded launches. Original native JSON is unchanged. These additional payload identities prevent the unchanged EXE hash from being mistaken for a complete UI identity.

All evidence paths below are relative to the external root **`C:/Temp/lingxi-nsh-english-emoji-20261114/`** unless stated otherwise. `task4-package-identity-v5.json` contains machine-computed current identities, resource counts, all generated/staged/packaged paths and matching ZIP entries. `task4-tool-identities.json` confirms the canonical CLI `C:/Users/zou/AppData/Local/nsh/bin/nsh.exe` and the absolute app target `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop`.

| Artifact | Bytes | SHA-256 |
| --- | ---: | --- |
| `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe` | 66,098,176 | `73e91ba191abb8f1dec80a049512ff4aaea5f190c0a1c9ffec76da93ffc1f251` |
| `nsh/desktop/.nsh/out/lingxi-desktop.zip` | 76,418,031 | `6bf4cb804df1e66d3cc32e9acd3d0600560a5ed25ef53d40ec018206b6d7758c` |
| Packaged `nsh/bundle.nshc` | 28,769 | `f0ffd463f0c7095d486dea6ecc744c1a0ecd127c1693f980eccc3ff049e23873` |
| Packaged `nsh/assets/resources/manifest.json` | 899 | `d87077fc64117a11f305d7a76ca90ed8fc0b86c2ee658d280c0b633c60ec9588` |

The following files match byte-for-byte across `core/data/out`, staged resources, the directory package and ZIP. The manifest also matches staged/package/ZIP. TSV entry counts exclude the version header and blank lines and were counted from actual bytes.

| Resource | Bytes | Entries | SHA-256 |
| --- | ---: | ---: | --- |
| `base.lx` | 53,270,120 | — | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `domain.lx` | 38,329,568 | — | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| `english-words.tsv` | 10,464,985 | 187093 | `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540` |
| `emoji-annotations.tsv` | 133,838 | 8794 | `5b8ff2f5431d5cce174680ff888b335eabf3e4be4309517ed3bc6ff9ad575845` |
| `NOTICE-english.txt` | 7,687 | — | `3106c22080b524bd4402074d41a96ad802f081bf7867228fa862537c21c6a447` |
| `NOTICE-emoji.txt` | 2,528 | — | `2fa5cbf6ee1f5231138ac4eee2bb821d80466535ed0cff7732e86742a95d1a1f` |

## Formal provenance and notices

The existing `nsh/desktop/scripts/prepare-supplemental-resources.ps1` is the acquisition/generation entry point; Task1 produced the formal assets. Task4 reused identical outputs without regeneration or download. `task4-source-input-identity.json` records 16 actual input blob hashes/sizes and verifies the local ESDB and typos checkout revisions; pinned CSpell/Unicode blob hashes match the preparer's declared inputs.

- ESDB: `1e5b7d3a72f47a71da5d28686c1dd4b397178485`, retained upstream permissive redistribution notice and its source notices.
- CSpell software terms: `65f28f9681c3ad24947357769e7f593aea3bec12`, MIT.
- typos: `b41eb62e9a8096c9ba6636e2365d3f56018a203c`, MIT.
- Unicode CLDR `release-47` Chinese/English annotations and Unicode Emoji `15.1`, pinned input SHA-256 values and the complete Unicode permission notice in `NOTICE-emoji.txt`.

Both packaged NOTICE files retain their complete source license text. The English NOTICE header labels ESDB “MIT”; its embedded ESDB text is the upstream permissive notice rather than the standard MIT text. This verification relies on the retained full terms, not that header classification, and did not rewrite the formal asset. The English resource uses audited source provenance with `rank-fallback`, not invented measured frequencies; `applic → application` uses the existing approved completion preference.

## Acceptance matrix

| Brief condition | Status | Current evidence |
| --- | --- | --- |
| Canonical Windows all-targets | PASS | `task4-runtime-manifest-all-targets.log/.exit`: 3 + 13 + 21 + 19 + 17 = **73 passed**, zero failed, plus zero-test example target; exit 0 at final Rust source d2a9fe34; the later controller-only correction leaves Rust unchanged |
| Existing release build, check/test/package | PASS | `task4-build-v5.log/.exit`: Windows 73 passed; NSH **69/69 passed**, zero failed; fail-fast script exit 0 establishes successful check/test/package |
| Formal exact/prefix and actual kinds | PASS | Current native `hello → hello`, `applic → application`; production-host helper proves English `kind=1, flags=1` |
| Real Emoji trigger/display/selection | PASS | Current native `nihao → 👋`; helper proves `kind=5, flags=0`; selected value appears exactly once |
| Independent disable while Chinese works | PASS | Each native toggle changes effective status independently; real `nihao` Chinese candidates remain; native selection/once-only output prove Chinese with each disabled pair |
| Missing/corrupt optional resources | PASS | Three verified current-EXE package copies: absent English, malformed Emoji and parser-valid same-size Emoji SHA mismatch; only affected source unavailable, nonempty reason, Chinese remains usable |
| Active composition, latest pair and one-shot commit | PASS | Current raw input and candidate array preserved while pending, latest pair applied at idle, `你好` committed once and not repeated after idle |
| Actual threshold/learning, rebuild/reload/restart | PASS | Native threshold 2→1 latch produces provisional V1 then established P; source host replacement retains rows and subsequent real candidate order; reload/restart retain threshold/order |
| Wide/narrow statuses and real long reason at 200% | PASS | Actual owned HWND captures at both requested logical clients; source statuses, SHA reason and real invalid-config reason visible/wrapped |
| Direct-host release percentiles | PASS (scope only) | 201 samples; values below exclude NSH rendering and first-pixel latency |
| Documentation and resource identity | PASS | This report, dated README section, machine identity and 107-file evidence index |
| Native Preferences Tab/Space/Enter | OPEN by plan | Final milestone F; UIA controls and SendKeys composition evidence do not close it |
| Historical first-pixel P95 ≤20 ms | UNMET, unchanged | Historical external-boundary finding preserved; no new pixel measurement or driver/OS attribution |

## Commands and source regression

From the current worktree's `platform-only/windows`, the focused resources suite first failed before the runtime correction: `cargo test --test resources` reported **13 passed / 4 failed**, exit 101 (`task4-runtime-manifest-red-full.log/.exit`). Failures exercised the actual runtime resolver: it admitted parser-valid same-length hash mismatches, ignored optional metadata, admitted a missing mandatory manifest, and hid an invalid packaged manifest through development fallback. The matching-manifest case already passed. After the correction the focused suite reported **17/17 passed**, exit 0 (`task4-runtime-manifest-green-final.log/.exit`).

Five regression tests were added in `platform-only/windows/tests/resources.rs`: `packaged_runtime_accepts_matching_manifest_and_formatted_resources`, `packaged_runtime_disables_only_parser_valid_same_length_hash_mismatch`, `packaged_runtime_optional_metadata_and_missing_data_degrade_independently`, `packaged_runtime_requires_valid_manifest_and_strict_mandatory_entries`, and `runtime_does_not_hide_packaged_manifest_failure_with_development_files`. Existing layout fixtures now write their correctly computed required manifests. Both optional sources cover malformed/missing metadata, unsafe names, wrong length, absent data and oversized data, while valid companion and mandatory paths remain usable. Matching data and strict mandatory name/length/hash/manifest failures are covered at the production resolver entry point.

Final commands (all exact logs retain full output):

```text
cwd D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/platform-only/windows
cargo test --all-targets
  -> task4-runtime-manifest-all-targets.log/.exit, 73 passed, exit 0
cargo run --release --example l1_perf
  -> task4-l1-perf-v5.log/.exit, exit 0

cwd D:/Workspace/Lingxi/.worktrees/nsh-settings-parity
powershell.exe -NoProfile -ExecutionPolicy Bypass -File D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/scripts/build-windows.ps1
  -> task4-build-v5.log/.exit, exit 0

cwd C:/Temp/lingxi-nsh-english-emoji-20261114/proof
cargo run --release --manifest-path C:/Temp/lingxi-nsh-english-emoji-20261114/proof/Cargo.toml --bin task4-formal-proof -- D:/Workspace/Lingxi/.worktrees/nsh-settings-parity/nsh/desktop/.nsh/out/lingxi-desktop C:/Temp/lingxi-nsh-english-emoji-20261114/task4-formal-host-v3
  -> task4-formal-host-v3.log/.exit, 9 assertion groups passed, exit 0
```

The unchanged build script resolves the current worktree from its own path, pushes the absolute desktop directory, and runs canonical NSH `check`, `test` and `package --target windows` there. No main-checkout commands or overlapping native builds were used. NSH test-generated learning artifacts were preserved outside the worktree. Inno Setup was unavailable: directory/ZIP packaging succeeded; no installer or signing result is claimed.

The runtime now reads the real packaged manifest and validates actual lengths/SHA-256 before admitting resources. Base/domain stay strict. Optional missing/invalid metadata or data disable only that source with a reason. Manifest names never redirect file paths. Development's raw core-output discovery remains explicit; a complete package with an invalid manifest cannot silently use development data. Public resource struct fields/method signatures remain compatible. Startup hashing adds I/O; its startup cost is not benchmarked here, and no hash work was added per key.

## Reproduced commit collision and consumer correction

Strengthening the disable probes to actually commit Chinese exposed a real interaction. `task4-native-normal-v9.json` lost the later pending-source commit; v10 still had no submitted output after a bounded 12-second observation. `task4-native-normal-uia-v11.json` invoked the same actual visible candidate instead of sending digit 1 and failed identically, excluding the digit/focus route as the cause. These failed records remain excluded and unchanged.

The external production-host sequence `task4-commit-epochs-v2/commit-epochs.json` used the formal d2a9fe34 package resources. Actual earlier commits were epoch 1 / generation 7 and epoch 3 / generation 7; idle host replacements retained old commit text at epoch 2 / generation 0 and epoch 4 / generation 0; the new pending-pair commit was epoch 5 / generation 0. Native `consume_commit()` returned the real commit once and then empty. This is causal historical evidence, not the final package identity.

The exact production-controller + actual `createUserHost` RED in `task4-controller-red-exact.log/.exit` showed seven observed outputs `[你好, 你好, 你好你好, 你好, 你好你好, empty, empty]` instead of seven single `你好` values: generation-only dedup both replayed old commits and lost a distinct real commit when generations restarted. Adding epoch to that inference would still classify a preserved old commit as new after replacement.

The permanent regression `real source replacements preserve distinct commits with reused generations` in `workbenchController.test.ts` uses the actual existing `DesktopHost` native bridge, official base/domain paths and learning paused, with explicit ignored `.nsh` learning/config paths. It does not read/write real user APPDATA or mock the ABI. Its explicit constructor does not supply optional sources; full optional-resource behavior remains the separate formal native proof. The equivalent safe-path RED (`task4-controller-red-explicit.log/.exit`) failed before the correction. The focused GREEN (`task4-controller-green.log/.exit`) passed 1/1 and logs all seven expected single outputs, including replay no-op and clear-output/replay no-op.

`WorkbenchController` now consumes only the existing host-owned pending commit via `consumeCommit()` and schedules persistence only for new consumed text. Returned frame generation is left untouched. Unit and UI fixtures own one independent pending value and never re-arm it on ordinary frame reads or replay. No new serial, epoch field, queue, public native API or ABI was added. Canonical current-worktree NSH `check` exited 0 (`task4-consume-check-v1.log/.exit`), and full `test` reported **69/69 passed, zero failed**, exit 0 (`task4-consume-test-v1.log/.exit`, 1m26s), before the separate source commit and fresh release build.

The final current-package native run additionally verifies actual Chinese output stays exactly once across both idle source replacements (`Chinese-English-disabled-after-source-replacement.png` and `Chinese-Emoji-disabled-after-source-replacement.png`), then selects the pending composition with an OS-injected digit 1 via SendKeys and observes one output after idle. Final evidence uses the new source/EXE exclusively; old v9/v10/v11 failures are retained.

## Native method, identity and dimensions

All accepted launches use `ProcessStartInfo.UseShellExecute=false`, with `EnvironmentVariables['APPDATA']` set **only on the child** to the evidence-root subdirectory recorded in each JSON. No parent/user environment or real user configuration, learning or credentials was read or edited. Only owned windows were foregrounded, and owned processes were closed in `finally`. Restart deliberately reused that run's isolated APPDATA.

The external PowerShell helper invokes actual Preferences controls using UIA TogglePattern/InvokePattern, invokes the production input helper to restore root focus, then sends keys with `SendKeys.SendWait` to the verified owned foreground window. Candidate selection uses UIA Invoke on the actual visible candidate button. This is OS-injected composition input plus UIA activation; it is not a physical Preferences Tab/Space/Enter test. No control was focused after the input helper Invoke. External bounded waits observe real UI state; no product delay, poll, frame callback or focus router was added.

Each of the **60 records across five runs / 6 owned launches** embeds source SHA, EXE SHA, image path, launch UTC, owned PID/HWND, child APPDATA, method, DPI, desktop dimensions, separate outer/client dimensions and screenshot path. `task4-evidence-index.json` independently verifies these fields, actual image bytes, and every PNG dimension/hash. Each record uses source `3557bd84cf91223a3847b44c64b181ac0bf6db51` and EXE `73e91ba191abb8f1dec80a049512ff4aaea5f190c0a1c9ffec76da93ffc1f251`.

The measuring thread sets `SetThreadDpiAwarenessContext(-4)` and restores its previous context in `finally`. Current physical desktop is **3024×1898 at 192 DPI**. DPI-unaware virtual desktop metrics were not used to reject feasible sizes.

| Requested logical client | Measured physical client | Measured physical outer window |
| --- | --- | --- |
| 1000×800 | 2000×1600 | 2026×1671 |
| 640×800 | 1280×1600 | 1306×1671 |

Screenshots are GDI captures bounded to the owned HWND's actual outer rectangle, not desktop/taskbar captures. Wide Preferences uses left navigation; narrow Preferences uses compact top navigation. Current source-status/SHA-error and wide/narrow long-error screenshots were also visually inspected for readable controls and wrapping.

| Accepted native JSON (matching `.log` / `.exit`) | Records | Result |
| --- | ---: | --- |
| `task4-native-normal-v12.json` | 40 | 0 / PASS |
| `task4-native-missing-english-v6.json` | 6 | 0 / PASS |
| `task4-native-corrupt-emoji-v6.json` | 6 | 0 / PASS |
| `task4-native-hash-mismatch-emoji-v8.json` | 6 | 0 / PASS |
| `task4-native-long-error-v6.json` | 2 | 0 / PASS |

The recorded native command prefix is `powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:/Temp/lingxi-nsh-english-emoji-20261114/task4-native-v5.ps1`. Arguments were:

```text
-Run task4-native-normal-v12
-Run task4-native-missing-english-v6 -Mode missing-english -Package C:/Temp/lingxi-nsh-english-emoji-20261114/task4-v5-copy-missing-english
-Run task4-native-corrupt-emoji-v6 -Mode corrupt-emoji -Package C:/Temp/lingxi-nsh-english-emoji-20261114/task4-v5-copy-corrupt-emoji
-Run task4-native-hash-mismatch-emoji-v8 -Mode hash-emoji -Package C:/Temp/lingxi-nsh-english-emoji-20261114/task4-v5-copy-hash-emoji
-Run task4-native-long-error-v6 -Mode long-error
```

These are retained runs; reproduction must use fresh `-Run` names rather than overwrite evidence.

## Native steps and learning evidence

1. Open Settings → 中文输入 at both logical sizes; verify English/Emoji available and enabled. Back in Workbench, invoke the input helper, type `hello`, capture `hello-before-selection`, invoke visible `hello`, and verify exactly one output before/after idle. Repeat `applic → application` and `nihao → 👋`. Screenshots are under `task4-native-normal-v12-screenshots/`, including `hello-before-selection.png`, `applic-before-selection.png`, `Emoji-before-selection.png` and their after-selection/idle pairs.
2. Toggle English off, wait for effective disabled status, verify `hello` has no English supplement and `nihao` retains Chinese. Restore English, wait for effective enabled, disable Emoji independently, and verify the Emoji trigger is absent while Chinese remains. Captures include `English-disabled.png`, `English-disabled-input.png`, `Chinese-English-disabled.png`, `Emoji-disabled.png` and `Chinese-Emoji-disabled.png`.
3. With `nihao` active, visit Preferences, change the sources twice, capture `active-pending-first` / `active-pending-latest`, and return to the unchanged raw input/candidate array (`active-preserved`). Send an OS-injected digit 1 via SendKeys for the original first Chinese candidate once; `active-commit` and `active-idle-no-repeat` retain a single `你好`. At idle the latest requested pair is effective (`idle-pair-applied`).
4. Set selection threshold 2 while idle. Begin `tianqi`; change threshold to 1 and queue a source toggle while active. The current composition still uses its latched threshold 2 and keeps the original candidate array. Explicitly select `天启`; the actual isolated selection file contains provisional V1. The next composition uses threshold 1; the next explicit selection establishes P. Source replacement does not discard those rows. Reload configuration and restart with the same isolated APPDATA; threshold remains 1 and the actual learned first candidate is `天启` (`restart-real-learning-order.png`).

Actual native learning rows (TAB separated, canonical key includes a space):

```text
tian qi	天启	V	1	0	0	7	-
tian qi	天启	P	0	0	8	8	-
```

5. Each of `task4-v5-copy-*-identity.json` verifies a copied EXE identical to the current EXE before the resource fault. Missing English shows `resource is missing`. Malformed Emoji shows a shared-parser reason. The same-byte-length hash case changes only the valid sorted `爱心` value `🤎` to `💙`, keeps the manifest unchanged, and now visibly shows `resource SHA256 does not match manifest`; English stays enabled and real Chinese input still produces `你好`. Review `task4-native-hash-mismatch-emoji-v8-screenshots/settings-640.png` and `Chinese-with-unavailable-source.png`.
6. The long-error run uses a fresh isolated config whose threshold has an invalid string type, producing the real configuration decoder error. `task4-native-long-error-v6-screenshots/settings-1000.png` and `settings-640.png` show actual wrapped text and visible controls at both sizes; no synthetic UI assets were used.

`task4-formal-host-v3/formal-host-results.json` is separate **production-host/kind evidence**, not a screenshot substitute. Its external Rust project references the existing Windows crate, uses actual `ResourcePaths::resolve_packaged_runtime` and the exact formal packaged paths, and records real candidates/config/learning rows. It proves `hello` and `application` have `kind=1, flags=1` (Chinese kind 1 alone is not English), and `👋` has `kind=5, flags=0`. Nine groups cover formal availability, exact, prefix, Emoji, independent disables, active latest-pair/once-commit/reload, restart and true threshold/source-rebuild/reload/restart. No fixture resource replaces these formal proofs. The helper confirms Chinese candidate availability under each independent disable; actual selection and exactly-once output in those states are proved by the native suite. Canonical tests continue to cover page-local candidate arrays and absolute selection indices.

## Direct-host performance and retained gates

The current release example uses official development-resolved resources, 20 warmups, 201 measured `n` events with Escape between samples, and learning paused. Scope is `WindowsHost::process_key` plus owned snapshot; it excludes OS injection, NSH rendering and presentation. `task4-l1-perf-v5.log` reports:

| Samples | P50 | P95 | P99 | Max |
| ---: | ---: | ---: | ---: | ---: |
| 201 | 1.228000 ms | 1.402700 ms | 2.083700 ms | 2.130700 ms |

Historical first-pixel P95 values **63.6063 / 33.0539 / 32.2648 ms** and `external_boundary_confirmed` remain historical and unchanged. The **≤20 ms first-pixel gate remains UNMET**. No new pixel probe was justified or run, and these results attribute no cause to an OS, driver or compositor. Native Preferences keyboard acceptance remains **OPEN until F**; whole-milestone acceptance belongs to the parent review.

## Failed attempts retained and excluded

Only the accepted current-source native table above is used for this proof. Earlier files were not overwritten or promoted into current evidence.

| Attempt | Actual outcome / exclusion |
| --- | --- |
| Initial nested PowerShell build wrapper | Incomplete output / no exact exit; not a passing build |
| `task4-build-v2` | Exit 1: real packaged manifest absent; led to approved URL-retention fix |
| `task4-build-v3`, old native/source identities | Successful historical package from ffce14ed; superseded by current source after runtime fix |
| Native v1 batch | Missing `Get-FileHash` cmdlet before launch; replaced with .NET SHA256 |
| Normal v2 / v3 | `hell` was exact `Hell`, not the intended prefix example; then source activation was observed too early. Corrected to approved `applic` and bounded state waits |
| Normal v4 | Learning assertion filtered `tianqi` instead of canonical `tian qi`; actual V1 row existed; filter corrected |
| Normal v5 | Screenshot sequence completed, but PS5 Get-Content metadata caused runaway JSON serialization. Owned harness stopped; incomplete JSON excluded; plain .NET line reads used thereafter |
| Early hash-copy setup / hash v2 | Setup assertions were not launches; changing a key broke sorted grammar, so its parser-degradation pass did not prove a valid-grammar hash mismatch |
| `task4-native-hash-mismatch-emoji-v4` | Exit 2 on old EXE: valid sorted, same-length changed Emoji was incorrectly available; concrete RED for approved runtime fix |
| New-package normal v6 / fault batch | Old expected-identity file caused hash guard rejection before launch, zero records; excluded |
| Normal v7 | Current EXE exercised all cases, but record embedded old source SHA; excluded despite its internal PASS. Normal v8 corrected and enforced both identity guards |
| Long-error v4 | Wrong external mode spelling selected a different assertion branch; excluded; v5 uses validated `long-error` |
| Normal v9 / v10 / UIA v11 | Real old-package generation-collision failures; led to the approved consume-channel correction and fresh final package |
| Ancillary exit recorder / first evidence audit | Recorder missed an already exited owned PID; initial Windows slash-prefix comparison failed. Accepted runs use owning subprocess exit files and normalized pathlib checks |

The accepted evidence audit verifies 107 files, all 60 record identities and screenshot bounds. Owned test processes were closed; generated learning artifacts are retained externally. No push, merge, main checkout write, forced add of ignored SDD files, asset regeneration or later-milestone implementation occurred. Parent fresh review must cover all three approved corrections and this report before modes/keys work begins.
