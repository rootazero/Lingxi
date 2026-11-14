# Windows NSH Supplemental Candidates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver officially generated English/inline Emoji candidates, real availability/settings, safe host replacement, and a verified Windows release package.

**Architecture:** Reuse existing resource generators and v5 host creation fields; no shared-engine or ABI change. Supplemental resources fail independently from Chinese L1. Resource-setting changes replace the host serially at an empty-composition boundary, transferring learning write ownership and preserving the one-shot commit; threshold changes continue through their setter.

**Tech Stack:** Existing Rust/serde/sha2 Windows adapter, NSH 0.5.0 Rust/TypeScript, existing Python corpus tooling and PowerShell packaging. This phase needs no new dependency.

**Spec:** `docs/superpowers/specs/2026-11-14-nsh-extended-capabilities-design.md`, approved 2026-11-14. This plan implements §4.A and applicable §7.2–7.3 only; other milestones remain open in the roadmap.

## Global Constraints

- 沿用 `D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`，不 push/merge/delete，不在 main 实施。
- 不改 core 源码、公开 C ABI、共享词库格式、macOS 源码，不手改 `.nsh` 生成声明。
- 不引入第三方 UI 库、测试依赖、模型框架、tokio 或新 bundled runtime。用户批准的 Windows 官方绑定留待确有平台 API 需求的后续任务。
- 凭据仅在该应用 `config.json` 存储，不使用 Keychain/系统凭据服务；不读取真实用户凭据、不输出 key。
- 未知 JSON 字段及其他平台字段保留。磁盘新增字段沿用 macOS 的 `english_candidates_enabled` / `emoji_candidates_enabled`，缺省均为 true；TS 对应 `englishCandidatesEnabled` / `emojiCandidatesEnabled`。
- 不改变 `DesktopSnapshot`、`SettingsResult` 既有字段、同步 L1、raw/display pinyin、绝对候选索引、错误快照和一次消费 commit。允许添加独立来源状态方法。
- 只交付 inline Emoji，不能称为搜索浏览器；候选的 kind/source/flags 保留真实 host 值。
- 历史像素 P95 63.6063 / 33.0539 / 32.2648 ms、external_boundary_confirmed 和 ≤20 ms 未达标结论不变，不做 presentation 优化。
- 测试先读适用规则/TDD 技能；真实学习使用临时目录。真包仅子进程 APPDATA 隔离，不设系统/用户环境变量。
- Canonical Rust command cwd=`platform-only/windows`: `cargo test --all-targets`；NSH exe=`C:/Users/zou/AppData/Local/nsh/bin/nsh.exe`，check/test app 参数必须是当前 worktree 的绝对 `nsh/desktop`。
- Evidence root=`C:/Temp/lingxi-nsh-english-emoji-20261114/`；SDD reports root=`.superpowers/sdd/2026-11-14-nsh-supplemental-candidates/`。

## Review Focus

1. One supplemental resource is missing, malformed, oversized or hash-mismatched: disable that source with a reason while Chinese L1 and the other valid source work (Task 1/2).
2. A previously unknown supplemental config key coexists with nested foreign-platform data: decode the bool with macOS defaults, preserve unrelated values exactly, reject invalid types without rewriting the file (Task 2).
3. A source toggle arrives during composition or just before selection: defer only source replacement, preserve raw/display/candidate identity, deliver the chosen text exactly once, then apply pending source state at the idle boundary (Task 2/3).
4. Old/rejected host destruction writes stale shared learning: successfully persist old state before reading it into a replacement, retire old and rejected-temporary writers, retain recoverable old behavior on failure and honor LoadBlocked (Task 2).
5. A user rapidly toggles a setting and then reloads, or saving fails after a successful swap: expose actual effective source state plus pending state, keep errors through navigation, and distinguish deferred/not-applied from applied-but-unsaved (Task 2/3/4).

## File ownership and interface map

- `nsh/desktop/scripts/prepare-supplemental-resources.ps1` (new): selective, explicit build-time acquisition and existing-generator invocation; no new corpus algorithms or runtime download.
- Existing `stage-resources.ps1` / `build-windows.ps1`: copy and verify formal resources/NOTICE; build release requires all formal assets while runtime still degrades individual missing/corrupt sources.
- `platform-only/windows/src/resources.rs`: independent validation and absolute paths for optional sources, retaining strict base/domain rules.
- `platform-only/windows/src/types.rs`, `config.rs`, `ffi_host.rs`, `host.rs`: source preferences, actual status, safe replacement and pending idle application.
- `nsh/desktop/src/lib.rs`, `native.ts`: source settings mapping and independent status method, contract version `3`.
- Existing Preferences/fixture/controller/tests: real source controls and status without adding placeholder categories or a second input router.
- New report `docs/superpowers/verification/2026-11-14-nsh-english-emoji.md` plus Windows README: current source/build identity and truthful acceptance.

### Task 1: Generate and validate formal supplemental resources

**Files:**
- Create: `nsh/desktop/scripts/prepare-supplemental-resources.ps1`.
- Modify: `platform-only/windows/src/resources.rs`, `platform-only/windows/tests/resources.rs`, `nsh/desktop/scripts/stage-resources.ps1`, `nsh/desktop/scripts/build-windows.ps1`.
- Update existing Windows/NSH Rust test/example `ResourcePaths` literals only as required by the additive resource model.
- Do not modify `core/`; generated files/raw caches remain ignored.

**Interfaces:**
- Consumes: existing `ResourcePaths::resolve_runtime`, `resolve_development`, `resolve_packaged`, `validate`; `core/tools/corpus/corpus/lexicon/english.py` and `emoji.py`, existing corpus CLI/source pins.
- Produces: `OptionalResourcePath { pub path: Option<PathBuf>, pub error: String }`; add `pub english: OptionalResourcePath` / `pub emoji: OptionalResourcePath` to `ResourcePaths`. `Some` means an absolute, validated path; unavailable has `None` and a nonempty, sanitized reason. Existing base/domain paths remain `PathBuf`.
- Produces: optional `english` / `emoji` manifest entries using existing length/SHA-256 file-manifest shape; missing optional entry degrades only that source. English output is `english-words.tsv` v2; Emoji is `emoji-annotations.tsv` v1; copy their actual license/NOTICE material into the bundle.
- Canonical outputs live under ignored `core/data/out/`; use existing `lexicon english --format v2` and `lexicon emoji` commands. Avoid the broad `make ... download` dependency that would fetch unrelated corpora.

- [ ] **Step 1: Add actual resource-boundary tests** in `tests/resources.rs`: absent English keeps base/domain and valid Emoji; corrupt/hash-mismatched Emoji keeps valid English; invalid version/columns/UTF-8/size are unavailable independently; absolute paths and Chinese strict failure still hold. Small fixtures are explicitly test inputs, never production assets.
- [ ] **Step 2: Run `cargo test --test resources` from `platform-only/windows`**, retain the genuine missing-interface/behavior RED output and exit code.
- [ ] **Step 3: Implement optional resolution/validation and selective acquisition/staging**. Inspect actual generator CLI/pins first. Fetch only required ESDB/CSpell/typos and Unicode/CLDR inputs through existing source definitions, record URLs/revisions/licenses/hashes, generate with existing code and preserve rank-fallback frequency semantics. Check parser-compatible byte/count caps and headers before claiming resources available. No invented frequencies, hand-written production lists, silent truncation, or new acquisition dependency.
- [ ] **Step 4: Run resource tests and `cargo test --all-targets`; execute preparation/staging against official source assets**, recording entry counts, byte sizes, hashes and NOTICE paths. Verify staging without an optional source still permits Chinese dev use; release packaging fails clearly if its formal resource input is absent. Preserve original base/domain hashes.
- [ ] **Step 5: Commit** `feat(windows): package english and emoji resources`; write task report with commands/RED/GREEN/counts/exits/source provenance and actual SHA. Report absent acquisition prerequisites rather than substituting fixtures.

### Task 2: Wire true source preferences and safe host replacement

**Files:**
- Modify: `platform-only/windows/src/types.rs`, `config.rs`, `ffi_host.rs`, `host.rs`.
- Test: `platform-only/windows/tests/config.rs`, `host_l1.rs`; new `host_sources.rs` if a focused integration file keeps responsibilities clear.

**Interfaces:**
- Consumes: Task 1 `ResourcePaths.english/emoji`, existing FFI `lx_host_create` v5 paths/flags, setter/process-with-intent APIs, `FfiHost::set_learning_write_disabled`, `ConfigStore` and `HostPaths`.
- Produces: `DesktopConfig.english_candidates_enabled: bool` and `.emoji_candidates_enabled: bool` with true defaults; disk snake_case names exactly as above.
- Produces: `SupplementalSourceStatus { pub available: bool, pub enabled: bool, pub path: String, pub error: String }`; `SupplementalSources { pub english: SupplementalSourceStatus, pub emoji: SupplementalSourceStatus, pub pending: bool, pub pending_message: String }`; `WindowsHost::supplemental_sources(&self) -> SupplementalSources`.
- Produces: `WindowsHost::engine_epoch(&self) -> u64`, increasing only on successful handle replacement. This is adapter identity, not a changed FFI generation or a new field on `DesktopSnapshot`.
- Existing `apply_settings`, `reload_config`, key/select/navigation methods keep their signatures. Settings return current applied values while source changes are deferred; `supplemental_sources` describes pending work. A newer source request supersedes the earlier pending pair. Persist desired source values only when safely applied.

- [ ] **Step 1: Add real tests**: default/malformed/foreign JSON round trips; real English exact and prefix candidates with actual kind; real Chinese-trigger Emoji kind 5; toggles isolate sources while Chinese stays available. Test availability=false => effective enabled=false with a reason even when requested default=true. Use valid tiny resources only in isolated integration fixtures, then separately validate formal resources in Task 4.
- [ ] **Step 2: Add transaction/learning tests and observe RED**: toggle during `nihao` leaves generation/raw/display/candidates unchanged; selection still commits original once; idle drains latest pending pair; setter-only threshold change leaves epoch/frame unchanged; replacement error keeps old epoch/engine usable; successful replacement followed by config-write failure reports applied-but-unsaved; real established learning survives success and rejected temporary/old host drops; LoadBlocked stays protected. Run focused config/host tests and record failing output before production changes.
- [ ] **Step 3: Implement source flags/path wiring and serial replacement**. Keep valid source paths alive for FFI call; preserve explicit/passive intent rules. Store required host construction paths internally. Persist old learning before replacement creation; suppress writes on rejected temporary handles and retire old writer before drop; swap only after creation succeeds. Preserve pending_commit across replacement without re-emitting a consumed commit. Defer while raw composition is nonempty, apply when process/select reaches idle, invalidate old adapter epoch results on success. Missing/bad supplement cannot fail the Chinese host. No sleeps/threads in key processing.
- [ ] **Step 4: Run `cargo test --all-targets` from Windows crate**, verify exact test totals/exits and no regressions in prior threshold/navigation/paging/raw Enter coverage. Inspect temporary learning output only; no real user learning/config.
- [ ] **Step 5: Commit** `feat(windows): activate supplemental candidate sources`; report every interface and real-learning/rollback invariant with evidence.

### Task 3: Expose real source settings and availability in NSH

**Files:**
- Modify: `nsh/desktop/src/lib.rs`, `native.ts`, `Preferences.tsx`, `Workbench.fixture.tsx` and only the existing controller/Workbench files needed to refresh independent source status after host actions.
- Test: `nsh/desktop/native.test.ts`, `Preferences.test.tsx`, `Workbench.test.tsx`, `workbenchController.test.ts` as behavior ownership requires.

**Interfaces:**
- Consumes: Task 2 config and `supplemental_sources`; canonical page-local candidates/absolute selection contract remains unchanged.
- Produces: native `DesktopHost.supplementalSources()` mapping the two source status records plus pending state; TS `SupplementalSourceStatus`, `SupplementalSources`, and `DesktopSettings.englishCandidatesEnabled/emojiCandidatesEnabled`.
- `contractVersion()` becomes `"3"`; both Rust conversions and all production test fixture defaults are updated. No manually edited generated declarations.
- Put English/Emoji controls within existing `chineseInput` candidate-supplement settings; keep five real categories. Show actual enabled/available/pending state and errors from host, including requested-but-unavailable clarity. No category navigation native call.

- [ ] **Step 1: Add production-component/native tests**: contract version 3 and bidirectional booleans; one host apply per toggle; host-returned settings; missing-resource reason, pending composition then idle refresh, applied-unsaved and across-page error retention; both 1000×800 and 640×800 layout with long reasons; existing five-category order unaffected.
- [ ] **Step 2: Run canonical `nsh.exe test <absolute-worktree>/nsh/desktop` and retain meaningful RED**; do not count syntax errors as behavior RED.
- [ ] **Step 3: Implement mappings, independent status refresh and controls** using existing controller/settings result pipeline. Do not overload `snapshot.error` or `persistenceError` with a fake pending failure. Keep form bindings released while Preferences is open. Regenerate declarations using canonical NSH CLI only.
- [ ] **Step 4: Run `nsh.exe check <absolute-worktree>/nsh/desktop` then `test`**, retain actual summary counts/exit codes and confirm fixtures model page-local arrays and real host-returned source values.
- [ ] **Step 5: Commit** `feat(nsh): expose english and emoji candidates`; report real bridge tests, UI behavior and remaining native acceptance gates.

### Task 4: Validate the official package and record the milestone

**Files:**
- Create: `docs/superpowers/verification/2026-11-14-nsh-english-emoji.md`.
- Modify: `platform-only/windows/README.md` with clearly dated current evidence; do not relabel historical runs.
- External-only helper scripts, JSON, screenshots and logs under the evidence root.

**Interfaces:**
- Consumes: Tasks 1–3, existing `build-windows.ps1`, official base/domain and new formal supplemental assets, `l1_perf` example.
- Produces: build source SHA plus binary/resource/NOTICE/ZIP hashes and sizes, launch-time child APPDATA/owned PID-HWND/DPI, true acceptance matrix. Source-independent later docs do not change the claimed build source.

- [ ] **Step 1: Run canonical Windows all-target tests and NSH check/test only if not already validated at identical final source**; build with the existing Windows release script and formal resources. Capture actual summaries/exits; a timed-out wrapper is not a passing build.
- [ ] **Step 2: Launch only the packaged exe with child-local test APPDATA**. Prove English exact/prefix and real Emoji trigger display/kind/selection, disabling each while Chinese works, missing/corrupt supplemental resource degradation in a copied package, active-composition deferred toggles and one-shot commit, threshold learning regression, reload/restart. Use no real user config/credentials. Check both logical sizes at actual 200% DPI with per-thread DPI-aware measurements and correctly bounded owned-window screenshots. State physical keyboard vs UIA Invoke accurately.
- [ ] **Step 3: Run `cargo run --release --example l1_perf` from Windows crate**, record P50/P95/P99/max and sample count; explicitly exclude NSH rendering. Preserve historical pixel results and do not claim ≤20 ms. No pixel remeasurement required absent a concrete regression concern.
- [ ] **Step 4: Write verification and README with current artifact identities**, formal source provenance/licenses/counts, genuine learning behavior, effective/pending/unavailable state, tests and manual steps. Keep native Preferences keyboard gate open until final milestone F; do not use headless passing tests to replace it.
- [ ] **Step 5: Commit** `docs(windows): verify english and emoji candidates`; report actual SHA and any mandatory condition missing. Parent performs this plan's whole-diff review/fix gate before proceeding to modes/keys.

## Coordinator self-review and authorization

Spec coverage: §4.A1–3→Task1, A4–5→Task2/3/4, A6→UI/report scope; §7.2–7.3→Task2 tests; all five Review Focus inputs have explicit owner tests. Public source-status/config names are identical across Task2/3; only additive TS/native mapping changes require contract 3. No future AI/voice dependency is introduced here.

User explicitly selected the full design and the option authorizing continued SDD. Plan decomposition and sequencing implement that already-approved contract, so the coordinator proceeds without an additional permission loop; architecture, dependency or privacy changes outside it still require a concrete ruling. No plan checklist is checked before its task is implemented, tested and reviewed.
