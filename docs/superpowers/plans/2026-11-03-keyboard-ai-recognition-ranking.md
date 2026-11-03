# Keyboard AI Recognition and Ranking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Improve complete-expression recognition and fixed-expression completion, and make locally validated Exact promotion reachable in production.

**Architecture:** Preserve the existing Swift Cloud codec → Rust proof → overlay → token selection pipeline and wire schema v1. Select supplement categories before truncation; authorize complete Exact promotion independently of tail slots and legacy calibration placeholders. Use real enabled dictionaries for the new diagnostics.

**Tech Stack:** Swift Package Manager/XCTest, Rust workspace/Cargo, existing Cloud provider and macOS InputController.

**Spec:** `docs/superpowers/specs/2026-11-03-keyboard-ai-recognition-ranking-design.md` (approved 2026-11-03).

## Global Constraints

- L1 独立、AI 异步；用户选择、导航冻结、隐私授权、安全输入、generation/stamp/nonce/digest 检查全部保留。
- 完整 Exact 置首至少 4 音节；expression completion 至少 4 个已输入音节，绝不自动取得 Space 首选。
- provider 最多四词、补充槽 1–2 个、wire schema v1；不提高 confidence 门槛、不硬编码三个答案、不要求整句在词库。
- 原始 L1 首项紧随获批置首项，其他 L1 次序稳定；置首不消耗补充槽。
- 云端凭据仅由现有生产配置 loader 读取，不打印、不走旁路；诊断学习 home 必须隔离。
- 每条 Cargo 命令经共同 `/tmp/lingxi-cargo.lock` 和 `/tmp/lingxi-cargo-guard.sh`；不提交 `.lx`、个人配置或构建产物。
- 按键/L1/L2 P95 分别 ≤5/20/2 ms，同时报告 P50/P95/P99；未经当前实测不声称通过。
- 在隔离 worktree 实现，不安装、替换输入法、合并或推送。

## Review Focus

- 置首目标不在尾槽或已与 L1 去重时仍有独立 Exact proof 和可选 token。
- 一槽模式在识别已由 L1 或置首满足时，保留合法补全。
- 小鹤双拼使用规范读音进行置首比较，raw key span 仍覆盖全部未选输入。
- malformed/重复 decision 或错误 proof 不影响合法 sibling 补充候选。
- 真实词库下 decoder、proof、slot、Space 与学习均有分阶段证据，fixture 不伪装质量证据。

---

### Task 1: Make completion visible without changing the L1 baseline

**Files:** Modify `core/crates/ai/src/l2_contract.rs`, `core/crates/ai/src/l2_overlay.rs`, and their existing test modules.

**Interfaces:** Preserve `revalidate_locally(...) -> Result<ValidatedL2Response, ...>` and `L2Overlay::install_with_first_row(...)`; output retains candidate identities and supplement capacity.

- [ ] Add failing tests for two-slot best recognition + completion, one-slot novel recognition, one-slot recognition already in L1 + completion, and valid completion surviving four-candidate truncation after sentence merge. Assert original L1 order and dedup remain intact.
- [ ] Run guarded `cargo test -p ai l2_` from `core`; confirm the new category assertions fail.
- [ ] Select categories after local proof and L1 dedup, before slot limits. Preserve best valid completion across the internal cap without losing best complete recognition; keep other-category fallbacks stable.
- [ ] Run guarded `cargo test -p ai`; expect all tests pass.
- [ ] Commit `fix(ai): preserve recognition and completion slots`.

### Task 2: Reachable and locally checked complete Exact promotion

**Files:** Modify `core/crates/ai/src/l2_promotion.rs`, `core/crates/ffi/src/host/l2.rs`, `core/crates/ffi/src/host/l2_promotion_apply.rs` only if needed, and existing AI/FFI L2 promotion tests.

**Interfaces:** Retain schema-v1 `DecisionClaim` and existing host promotion/selection API. Add a distinct full-expression policy branch consuming a current validated Exact claim and `PromotionGateInput`; audit evidence distinguishes this branch from calibrated legacy evidence without fabricated sample statistics.

- [ ] Add failing AI and FFI tests: context-free ≥4 Exact wins without test calibration; no semantic decision => no promotion; three-syllable/contextless, correction, completion, wrong pinyin/span/stamp, frozen navigation and acted-on generation reject promotion. Verify decision target can be absent from visible tail, original index0 becomes index1, and Space commits selected token once.
- [ ] Add independent Xiaohe exact-promotion and one-slot completion-after-promotion regressions. Retain legacy short-context tests and negative privacy/stale checks.
- [ ] Run guarded targeted AI/FFI tests; observe the new production-path tests fail.
- [ ] Resolve promotion against request-bound original L1 index0 using `engine.l2_request_pinyin()`, not raw Xiaohe display text. Require target Exact proof independently of supplement projection, complete raw span, unchanged binding/state, explicit promote action and ≥4 syllables. Preserve quote verification when present; do not require absent production calibration/risk classifiers. Do not synthesize calibration evidence.
- [ ] Use existing token registration/application and selection learning. A promoted item is excluded from tail capacity, with category selection recomputed from remaining candidates where necessary.
- [ ] Run guarded `cargo test -p ai -p ffi` and format check; expect pass. Commit `feat(ai): enable validated complete expression promotion`.

### Task 3: Simplify Cloud recognition instructions and decision decoding

**Files:** Modify `apple/macos/Sources/CloudAI/CloudCodec.swift`, `apple/macos/Tests/CloudAITests/CloudCodecTests.swift`.

**Interfaces:** Preserve `CloudL2Codec.encodeL2` / `decodeL2` and optional `AIL2DecisionClaim`; same schema and bounds. Complete ≥4 decision may omit quote; optional quote, if present, remains verified against provided context.

- [ ] Add failing tests for ≥4 context-free promotion decode, short contextless refusal, invalid/missing/duplicate decision isolation, and unchanged strict Exact/completion pinyin boundaries.
- [ ] Run `swift test --filter CloudCodecTests` from `apple/macos` with current FFI archive; observe new decision tests fail.
- [ ] Replace repetitive restrictive prompt prose with recognition → compare original L1 first → optional fixed-expression completion. Instruct whole-input natural-language recognition and genuine homophone preference, preserve user prefix and avoid invented ordinary-prefix continuation. Reserve at most one completion among four words; `promote` names exactly one preferred full Exact target. Keep prompt generic and free of example answers.
- [ ] Allow contextless decode only for complete ≥4 input; Rust remains final proof/authorization owner. Do not discard words when optional decision is malformed.
- [ ] Run CloudCodecTests; expect pass. Commit `fix(cloud): recognize complete expressions before candidate preference`.

### Task 4: Real-resource reported regressions and quality evidence

**Files:** Modify `apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift`, `CloudTestSupport.swift` if needed, `core/tools/experiments/general_expression/README.md`; add focused helper/test files if existing files exceed a reasonable size.

**Interfaces:** Preserve fixture and frozen acceptance mode. Add explicit reported-only real-resource mode, case filter and safe metadata; expose proposal/decoded/proved/published and effective first candidate/Space result without logging secrets.

- [ ] Add regressions proving real-resource mode never calls `fixtureDictionary`, requires readable real resources, and independently handles quanpin/Xiaohe. Keep reported cases outside frozen acceptance corpus.
- [ ] Add user reports: yihangbailu / 无颜见江东父老 / 你偎倚在我怀里, with Xiaohe `niwwyizdwohkli`. Each independent repetition starts with a clean learner; explicit selection and reload verify learning.
- [ ] Run offline fixture/codec/resource-selection tests; expect no regression, with new-mode tests failing before implementation and passing afterward.
- [ ] Run configured reported mode through production configuration/privacy/transport using real enabled resources, three repetitions per example and scheme; collect stage losses, semantic false positives, effective first/Space and learning. Use same clean-mode resource policy for baseline/candidate comparison; report incomplete/missing cells as failures.
- [ ] Run frozen acceptance once after prompt changes with unchanged corpus; compare recall and semantic negatives to an isolated baseline. If quality fails, diagnose stage losses and make generic fixes, never encode answers.
- [ ] Commit `test(ai): validate reported expressions with real dictionaries`.

### Task 5: Integration, performance, documentation and independent review

**Files:** Modify `CLAUDE.md`, `AGENTS.md`, `core/CLAUDE.md`, `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` with dated pointers; create `docs/research/2026-11-03-keyboard-ai-recognition-ranking-validation.md`.

**Interfaces:** Existing benchmark entrypoints from `docs/guides/2026-11-02-ai-performance-validation-playbook.md`; no new runtime dependencies or benchmark formulas.

- [ ] Sync conflicting 1018/old promotion policy statements to v2 + approved design while retaining privacy and L1 boundaries.
- [ ] Run guarded affected Rust tests, fmt and clippy; Swift Cloud/TrackB focused integration including Space/learning/navigation/stale cases. Run broader workspace checks when needed by touched interfaces.
- [ ] Run current key/L1/L2 benchmarks using real full base and domain; record P50/P95/P99, sample counts/resources and measurement limits. Escalate unresolved performance regressions to available Opus 5.5 reviewer/implementer per user instruction.
- [ ] Write quality/performance report with actual output hashes/source commits and missing evidence; no synthetic success or old timing reuse.
- [ ] Commit tested result, then dispatch fresh independent whole-branch review with spec, plan, diff and actual validation. Fix material findings and rerun affected checks. Verify clean branch and provide reviewable commits/worktree path without installing/merging/pushing.

## Execution record

Implementation uses one integration writer for the coupled Rust/Swift paths, with an independent final reviewer. User's design approval and project autonomy instructions authorize proceeding through reversible implementation and validation. A separate ledger in the plan workspace records commits, tests and any implementation rulings.
