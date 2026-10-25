# L2 上下文词组延伸与候选排序实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 Lingxi 自己的近期上屏上下文接入生产 L2，让当前输入后的 1–2 音节词组延伸和模糊音纠错进入统一候选管线，并在本地验证全部候选后按置信度排序、发布最多两个候选。

**Architecture:** 保留 L1 与 L2 的边界。Swift 负责隐私筛选、上下文发送、模型响应解析和 raw 候选传输；Rust/Engine 负责 fuzzy/correction/bounded-continuation 的权威证明、候选去重和排序。上下文延伸作为 L2 append-only candidate 进入现有两个尾槽，不恢复独立 association UI。

**Tech Stack:** Swift 5/AppKit tests, Rust 2024 workspace, `format`/`ai`/`engine`/`ffi` crates, existing L2 binary wire contract, Bun/Xcode test scripts where applicable.

**Spec:** `docs/superpowers/specs/2026-10-25-l2-context-bounded-association-ranking-design.md`

## Global Constraints

- L1 必须在 AI 关闭、离线、超时、取消或验证失败时独立工作。
- 上下文只来自 receipt 验证过的 Lingxi 自己上屏记录；继续遵守 16 段、1024 UTF-8 字节、单段 1024 字节和 300000 ms TTL 限制。
- `bounded_continuation` 最多追加 1–2 个音节；不得生成完整句子或开放式续写。
- L2 只追加到完整 L1 首行之后，最多占用配置的 1–2 个槽位；重复过滤只能比较 L1 首行，不能比较整张 L1 表。
- 模型 confidence 只能排序已经通过本地证明的候选，不能成为读音、上下文、隐私或身份校验的替代品。
- L3 已上屏句子自动纠错不在本计划内，继续保持 production fail-closed。
- 不新增运行时依赖，不修改生成客户端；Rust 测试使用仓库现有 cargo guard，Swift 测试使用现有 package/test 命令。
- 保留当前工作树中已有的首行测量修复，尤其是 `core/crates/ffi/src/host/l2.rs`、`core/crates/ffi/src/host/l2_promotion_apply.rs` 和对应测试的未提交变更。

## Review Focus

- **非法高置信度候选排在合法候选前**：必须验证全部候选后再选槽位；归属 Task 3。
- **L1 第二行重复误杀 L2**：必须只按真实首行过滤；归属 Task 3。
- **`xin → xing` 等启用的模糊音**：启用规则可以通过，未启用规则不能只靠 AI confidence 通过；归属 Task 2。
- **旧上下文或上下文变化后的迟到响应**：revision/digest/generation 不匹配时保持 L1 且丢弃 L2；归属 Task 4。
- **无上下文时的开放式延伸**：没有有效 context 时只能产生当前输入候选，不能发布 bounded continuation；归属 Task 4。

---

### Task 1: 扩展 L2 raw candidate 的置信度和候选类型 wire

**Files:**
- Modify: `core/crates/format/src/ai_contract.rs:RawL2Candidate`, `L2CandidateClaim`, `ValidatedL2Candidate`
- Modify: `core/crates/format/src/lib.rs` exports if the new rank metadata type is public
- Modify: `core/crates/ffi/src/ai_wire/contract/l2.rs` provider-response encode/decode and budget accounting
- Modify: `core/crates/ffi/src/ai_wire/l2_codec.rs` result schema, candidate encode/decode, and bounded validation
- Modify: `apple/macos/Sources/AIHostBridge/AIProviderRawResult.swift`
- Modify: `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift`
- Test: `core/crates/ffi/src/ai_wire/l2_codec.rs` tests and `core/crates/ai/tests/l2_provider_contract.rs`
- Test: `apple/macos/Tests/AIHostBridgeTests/AIL2WireCodecTests.swift`, `AIWireCodecTests.swift`, and `AIProviderTests/CloudEnvelopeTests.swift`

**Interfaces:**
- `RawL2Candidate` and the Swift `AIL2WireResultCandidate` carry `model_confidence_bps: u16`, canonical `normalized_syllables`, `typed_syllables`, `continuation_syllables`, and the existing proof-kind discriminator.
- `model_confidence_bps` is normalized from finite `0.0...1.0` to `0...10000`; non-finite or out-of-range input is rejected or clamped at the Swift raw boundary according to existing fail-closed response policy.
- Preserve `AIL2ProviderRawWord.confidence` as the provider-facing `Double`, but encode the bounded integer representation across Swift/Rust.

- [ ] **Step 1: Add failing round-trip tests**
  - Assert exact, correction, and bounded-continuation candidates preserve confidence, typed syllables, normalized syllables, and suffix syllables through the Swift/Rust wire.
  - Assert malformed confidence and trailing/unknown wire data are rejected.
  - Assert a candidate with confidence `0.9` remains distinguishable from one with `0.4`; do not use decision `model_confidence` for this test.
- [ ] **Step 2: Run the focused tests and verify they fail**
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --lib ai_wire::l2_codec::tests`
  - Run the focused Swift `AIL2WireCodecTests`/`AIWireCodecTests` test command from `apple/macos`.
  - Expected: compile or assertion failures because confidence is currently absent from the candidate wire.
- [ ] **Step 3: Implement the bounded metadata contract**
  - Extend the shared raw/claim structures without granting proof authority to the provider.
  - Update schema/version handling in `core/crates/ffi/src/ai_wire/l2_codec.rs`; preserve explicit rejection of old or malformed candidate layouts.
  - Update Swift encoder validation and Rust decode budget accounting together so every candidate remains bounded before allocation.
- [ ] **Step 4: Run the focused tests and verify they pass**
  - Run the same Rust and Swift commands; expected PASS.
- [ ] **Step 5: Commit**
  - Commit message: `feat(l2): carry candidate confidence through wire`

### Task 2: Make correction proof honor configured fuzzy pronunciation

**Files:**
- Modify: `core/crates/engine/src/engine/l2.rs:Engine::validate_l2_exact_coverage` correction branch and nearby private helpers
- Modify: `core/crates/pinyin/src/fuzzy.rs` only if a public bounded fuzzy-distance helper is needed; prefer existing `fuzzy_of`/`FuzzyMask`
- Test: `core/crates/engine/tests/l2_correction.rs` (create if absent)
- Test: `core/crates/engine/tests/l2_commit_ownership.rs` for registration/selection regressions if shared fixtures are affected

**Interfaces:**
- Add a private helper with an exact signature chosen by the existing Engine style, such as `fn fuzzy_correction_distance(&self, typed: &[String], normalized: &[String]) -> Result<usize, L2TokenError>`.
- The helper must use the Engine’s current fuzzy configuration (`self.config().fuzzy`) and `pinyin::fuzzy_of`; it must not accept arbitrary Levenshtein substitutions that are outside configured fuzzy rules.
- Keep the existing structural correction constraints: typed path exists, canonical candidate reading is valid, text/reading counts match, and correction distance remains bounded.

- [ ] **Step 1: Write failing engine tests**
  - `correction_accepts_enabled_in_ing_rule`: `xin` typed, `xing` canonical, `FuzzyRule::InIng` enabled, local proof succeeds.
  - `correction_rejects_disabled_in_ing_rule`: same candidate with an empty mask, proof fails.
  - `correction_rejects_non_fuzzy_substitution`: equal edit distance but no configured fuzzy pair, proof fails.
  - `bounded_continuation_keeps_exact_prefix_and_two_syllable_limit`: existing continuation behavior remains unchanged.
- [ ] **Step 2: Run tests to verify the new fuzzy tests fail**
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p engine --test l2_correction`
  - Expected: the current correction branch accepts any edit-distance substitution or lacks the configured-mask check.
- [ ] **Step 3: Implement configured fuzzy proof**
  - Compare typed and canonical syllable IDs through the enabled fuzzy mask.
  - Count only allowed substitutions toward the existing correction limit; reject insertion/deletion or unsupported substitutions unless the existing contract explicitly proves them.
  - Keep exact and bounded-continuation branches unchanged except for shared helper reuse.
- [ ] **Step 4: Run engine tests and relevant existing tests**
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p engine --test l2_correction`
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p engine --test l2_commit_ownership`
  - Expected: PASS.
- [ ] **Step 5: Commit**
  - Commit message: `fix(engine): require configured fuzzy proof for l2 correction`

### Task 3: Validate every candidate, rank deterministically, then apply first-row dedupe and slot limits

**Files:**
- Modify: `core/crates/ai/src/l2_contract.rs: L2ProviderResponse::validate_locally_with_extra_candidate and L2Result::revalidate_locally`
- Modify: `core/crates/format/src/ai_contract.rs` rank metadata carried by `L2CandidateClaim`/`ValidatedL2Candidate`
- Modify: `core/crates/ffi/src/host/l2.rs` only where the validated result is passed to the overlay; preserve the current first-row measurement fix
- Test: `core/crates/ai/tests/l2_provider_contract.rs`
- Test: `core/crates/ffi/src/host/l2/tests.rs`
- Test: `core/crates/ai/tests/l2_overlay.rs` if rank order affects overlay installation

**Interfaces:**
- Add a private deterministic rank representation, e.g. `CandidateRankKey`, built from `model_confidence_bps`, proof kind, fuzzy substitution cost, context evidence, and original index.
- Change validation to return all locally proven candidates within the bounded proposal budget before truncation; do not stop at two and do not stop before local proof.
- `L2Result::revalidate_locally` must sort valid candidates by the rank key, then retain the bounded candidate proposal set. The final `L2Overlay::install_with_first_row` remains responsible for the configured 1–2 display slots.
- Any first-row duplicate filtering must use the actual first-row slice/count. It must not use the full L1 page or all L1 candidates.

- [ ] **Step 1: Write failing ranking and dedupe tests**
  - `revalidate_keeps_later_valid_candidate_after_earlier_invalid_candidate`: an invalid high-confidence candidate cannot consume a slot or prevent a later valid candidate.
  - `revalidate_orders_valid_candidates_by_confidence`: lower-confidence response order cannot override higher-confidence valid candidate.
  - `revalidate_uses_local_quality_as_tie_breaker`: equal confidence favors exact proof over fuzzy proof, then lower fuzzy cost, then stable text/index order.
  - `overlay_dedupes_only_first_row`: a duplicate in L1 row two does not suppress an otherwise valid L2 candidate; a duplicate in row one does.
  - `bounded_continuation_competes_with_exact_and_correction`: all three candidate modes share the same two-slot selection.
- [ ] **Step 2: Run tests to verify they fail**
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p ai --test l2_provider_contract`
  - Run: `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --lib host::l2::tests`
  - Expected: provider order is retained, early truncation can hide later valid candidates, or full-page duplicate fixtures expose the wrong suppression scope.
- [ ] **Step 3: Implement validation and ranking**
  - Build claims for every bounded raw candidate and the host-built continuation candidate.
  - Prove every claim through the Engine callback, retaining only successful `ValidatedL2Candidate` values and their rank metadata.
  - Sort valid candidates by the documented tuple: model confidence descending; local proof quality descending; context evidence descending; fuzzy cost ascending; deterministic type/text/index tie-breakers.
  - Do not use model confidence as a proof or privacy gate.
  - Keep standalone `associations` empty at the publication boundary; context association is represented by a validated bounded-continuation candidate.
- [ ] **Step 4: Run focused tests and verify they pass**
  - Run the two commands from Step 2; expected PASS, including the existing first-row-only tests and the earlier first-row measurement regression.
- [ ] **Step 5: Commit**
  - Commit message: `fix(l2): rank validated candidates before slot selection`

### Task 4: Enable production bounded context and update cloud candidate semantics

**Files:**
- Modify: `apple/macos/Sources/InputController/PredictionCoordinator+Cloud.swift:CloudFacts construction`
- Modify: `apple/macos/Sources/InputController/InputController+Cloud.swift` if the request gate still blocks context-enabled L2
- Modify: `apple/macos/Sources/CloudAI/CloudCodec.swift` prompt and decoder validation for exact/correction/bounded-continuation
- Modify: `apple/macos/Sources/AIProvider/CloudLanguageModelProvider.swift` only where raw confidence/type/context values are mapped
- Modify: `apple/macos/Sources/AIProvider/ProviderDispatcher.swift` only if response ordering or cancellation interacts with the new candidate pool
- Test: `apple/macos/Tests/CloudAITests/CloudCodecTests.swift`
- Test: `apple/macos/Tests/CloudAITests/CloudCodecValidationTests.swift`
- Test: `apple/macos/Tests/AIProviderTests/CloudLanguageModelProviderTests.swift`
- Test: `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift`

**Interfaces:**
- The production context gate is `AssociationMode::Enabled` only when the current bounded `AIContextRecord` exists and privacy/consent gates pass; otherwise it is `DisabledWithoutContext`.
- Remove the fixed Swift `l2AssociationEnabled = false` blocker for this path. Keep legacy wire fields only for compatibility; do not add independent association UI.
- `CloudCodec` must accept correction candidates whose typed syllables match the user input and whose canonical syllables are locally provable; it must accept bounded continuation only with a current-input prefix and 1–2 appended syllables.
- The decoder must preserve all accepted provider candidates and their confidence; it must not select the final two.

- [ ] **Step 1: Write failing Swift tests**
  - Context-enabled request includes only the bounded, redacted context and has `association_mode == enabled`.
  - No-context request omits context and cannot return a bounded continuation.
  - Correction response preserves both typed and canonical syllables and confidence.
  - Response order remains observable before Rust ranking; Swift does not truncate to two.
  - Legacy `association` is normalized to bounded-continuation compatibility data and is never exposed as a separate UI list.
- [ ] **Step 2: Run focused Swift tests to verify they fail**
  - Run from `apple/macos`: `swift test --filter CloudCodecTests` and the focused provider/envelope filters used by the package.
  - Expected: fixed false gate, strict pinyin rejection, or response-order truncation fails the new assertions.
- [ ] **Step 3: Implement the production context gate and decoder changes**
  - Derive the mode from the validated runtime context rather than the retired fixed association flag.
  - Update prompt examples and response validation without trusting prompt-level confidence order.
  - Keep privacy screening, consent, secure-input handling, and context digest binding unchanged.
- [ ] **Step 4: Run focused Swift tests and verify they pass**
  - Run the commands from Step 2; expected PASS.
- [ ] **Step 5: Commit**
  - Commit message: `feat(macos): enable bounded l2 context candidates`

### Task 5: Integrate end-to-end behavior and diagnostics

**Files:**
- Modify: `apple/macos/Sources/InputController/PredictionCoordinator.swift` only if delivery diagnostics need accepted/rejected rank information
- Modify: `core/crates/ffi/src/host/l2.rs` diagnostics for candidate count, rejected count, rank mode, and context-enabled state
- Modify: `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift` or existing real-provider URLProtocol harness
- Test: `core/crates/ffi/src/host/l2/tests.rs`
- Test: `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift`
- Test: `apple/macos/Tests/AIHostBridgeTests/AIL2WireCodecTests.swift`

**Interfaces:**
- Diagnostics must distinguish provider candidates received, candidates locally proven, candidates removed by first-row dedupe, candidates published, and candidates rejected for missing context/fuzzy proof.
- No diagnostic may include raw sensitive context or full user text beyond existing bounded/privacy-safe logging policy.

- [ ] **Step 1: Write the failing integration tests**
  - Simulate a cloud response containing exact, fuzzy correction, bounded continuation, duplicate, invalid, and lower-confidence candidates.
  - Assert that the final Rust overlay contains the correct top 1–2 candidates and that L1 remains intact when all L2 candidates fail.
  - Change context revision between request and response and assert the response is discarded.
- [ ] **Step 2: Run the integration tests to verify they fail**
  - Run the focused Swift CloudEnvelope/AIHostBridge tests and `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --lib host::l2::tests`.
- [ ] **Step 3: Add diagnostics and finish integration wiring**
  - Add bounded counters/reasons at the existing L2 diagnostic seam; do not log sensitive context.
  - Confirm the provider response is not truncated before Rust ranking and that only the final overlay applies.
- [ ] **Step 4: Run the complete applicable verification**
  - `bash /tmp/lingxi-cargo-guard.sh cargo test -p ai --lib`
  - `bash /tmp/lingxi-cargo-guard.sh cargo test -p engine --lib`
  - `bash /tmp/lingxi-cargo-guard.sh cargo test -p ffi --lib`
  - `bash /tmp/lingxi-cargo-guard.sh cargo clippy -p ffi --lib --all-targets -- -D warnings`
  - `rustfmt --edition 2024 --check` on every changed Rust file.
  - Run the focused Swift test suites above and the repository’s build/install gates if the macOS package changes require them.
  - Run `git diff --check` and verify only intended files are modified.
- [ ] **Step 5: Commit**
  - Commit message: `test(l2): verify context ranking and fuzzy candidates`

## Self-Review

- **Spec coverage:** Context production gate is Task 4; bounded continuation and fuzzy proof are Task 2/4; confidence transport is Task 1; validation/ranking/first-row-only dedupe is Task 3; privacy and stale-response behavior are Task 4/5; L3 deferral is explicit in Global Constraints.
- **Step scan:** Each task has a RED test, focused failure run, implementation seam, passing run, and commit boundary. The ranking task owns the final slot selection rather than duplicating it in Swift.
- **Type consistency:** Confidence enters as `AIL2ProviderRawWord.confidence`, becomes `model_confidence_bps: u16` on the candidate wire, is retained through `RawL2Candidate`/`L2CandidateClaim`/`ValidatedL2Candidate`, and is consumed by Rust’s private `CandidateRankKey`.
- **Review focus:** Every listed failure mode has a named test in its owning task.
- **Proportion:** The plan changes existing seams and tests; it does not introduce a new UI, provider abstraction, or L3 subsystem.

## Handoff

After user review, execute the tasks in order. The first three tasks establish the data and Rust authority; Task 4 enables production context only after the local proof and ranking behavior exists; Task 5 supplies the integration evidence.
