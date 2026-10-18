# Foundation Models 续写诊断分层实施计划

> **〔2026-10-18 执行约束（Task 0 文档同步）〕** 不得按旧 rank/reorder/Continuation 步骤执行；独立续写窗口/诊断产物不得定义当前联想区 UI/Tab 行为（`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` 已批准，§16）；仅 throw/parse 分层与 provider 可观测性经验可在重审后继续。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在离线测试侧记录 Foundation Models 续写请求的 throw/parse 分层、可用性、解析终态、谓词标签与固定长度分桶，并以脱敏聚合产物解释现有失败标签边界。

**Architecture:** 仅修改 `Tests/TrackBTests` 的旁路 observer、runner 记录模型、私有 artifact writer 与 mock-only XCTest；原 `AppleFoundationModelsProvider`、production API、prompt、评分谓词和选择策略保持不变。observer 在调用链内短暂观察 backend 返回与 throw，runner 只持久化枚举、布尔值、固定分桶、版本名和既有数值字段；Python 仅在既有 report/aggregate 消费新 schema 必需时增加离线契约校验。

**Tech Stack:** Swift 6、Swift Concurrency actor、Foundation `Codable`、XCTest、既有 `FoundationModelBackend`/`ScriptedBackend` fake、Python 3 标准库与既有 `track_b_bench.py` 报告测试。

**Spec:** `docs/superpowers/specs/2026-10-14-fm-continuation-diagnostics-design.md`

## Global Constraints

- 本计划对应状态：草案，待用户批准；执行前不得把计划视为实现授权。
- 范围仅限离线测试侧；禁止 production prompt、production API、Provider 行为、评分谓词、阈值、generation、取消、slot 或 L1 separation 变化。
- 只做 throw/parse 分层；不记录、匹配或持久化 Apple SDK typed throw cause、动态错误类型、关联值、`localizedDescription`、`NSError.userInfo` 或调用栈。
- `backendErrors` 与既有 `errorCode == 1` 只保留原语义；二者都不能单独解释为 backend throw。
- `backendReturn` 必须区分 `notCalled`、`threw`、`emptyAfterTrim`、`nonemptyAfterTrim`；`enteredRespond` 必须来自 wrapper 实际入口事实。
- `availability` 必须区分 `notObserved`、`available`、`unavailable`；不可用、未调用、取消和解析未执行不得互相伪造。
- `parseRejected` 使用 `notAttempted`、`accepted`、`empty`、`over4096Bytes`；`parserAccepted` 使用 `notObserved`、`yes`、`no`，两者保持可检查的一致关系。
- 长度只持久化 trim 后 scalar、grapheme、UTF-8 固定分桶：前两者为 `0`/`1–12`/>`12`，后者为 `0`/`1–4096`/>`4096`；未知不得编码为零。
- `predicateRevision` 只能标识 `frozen`、`development`、`diagnostic`；`promptRevision` 只能标识 `original`、`continuation-prefix-v1`、`continuation-columns-v1`。
- 新增诊断 records 与 tracked aggregate 不得包含 input、context、anchor、topic、prompt、raw reply、error description、文本 hash 或新身份字段；既有私有 PhaseRecord 的 caseID/round/stamp 保持不变。raw reply 仅可进入既有 ignored.local 短暂文件，并必须清理。
- 原历史 raw 已清理，不能解释过去实际模型语义；不得由历史 labels、长度或 errorCode 回推旧回答内容或真实 SDK 原因。
- 当前 aggregate 的 `backendErrors`/code 1 不能等于 throw；候选相对 baseline 的正例提高尚未达到门槛，不得形成 winner 或生产推广结论。
- 不修改冻结 30、27/30、原谓词、策略、L1 separation；native future 需要独立批准，精确预算不从历史预算继承。
- 测试环境固定 `native env=0`；不得构建、运行或生成 native/frozen final/候选提升资格。
- 所有实现任务先写 RED，再写最小 GREEN；计划中的命令只供获批执行时使用，本次不运行。

## Review Focus

- `throw` 与返回空白的可观测终态必须不同；由 Task 1/3 的 `testBackendReturnSeparatesThrowFromTrimmedEmpty` 固定。
- `notCalled`、`unavailable`、`cancelled`、`parse-not-attempted` 不得靠 error code 或长度推断；由 Task 1/3 的 `testObservationStatesRemainUnknownWhenNoRespondOrParse` 固定。
- scalar、grapheme 与 UTF-8 在组合字符、emoji、4096/4097 边界上必须分别分桶；由 Task 1/3 的 `testLengthBucketsUseTrimmedScalarGraphemeAndUTF8Boundaries` 固定。
- topic 仅在 context、同义词、anchor 合法前缀和 context 复述的语义局限不得改变原谓词；由 Task 3 的 `testDiagnosticLabelsPreserveLiteralPredicateBoundaries` 固定。
- 序列化与 cleanup 失败路径不得泄漏输入、context、anchor、topic、prompt、raw、错误描述或实际 hash；由 Task 2/3 的 `testRecordsContainOnlyRedactedDiagnostics` 与 `testWriterCleanupRemovesPrivateRawArtifacts` 固定。

---

### Task 1: 扩展测试侧 observation 与旁路 parser 诊断

**Files:**
- Modify: `apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift:6-40`
- Modify: `apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift:42-78`
- Test: `apple/macos/Tests/TrackBTests/ContinuationDiagnosticsTests.swift`
- Reference only: `apple/macos/Sources/AIProvider/AppleFoundationModelsProvider.swift:60-65`
- Reference only: `apple/macos/Sources/AIProvider/AIProviderPrompt.swift:68`

**Interfaces:**
- Preserve `func diagnosticLabels(result: AIProviderResult, observation: BackendObservation, criteria: DiagnosticCriteria) -> Set<DiagnosticLabel>` exactly; it remains the original independent-label function.
- Preserve `func isAvailable() async -> Bool` and `func respond(instructions: String, prompt: String) async throws -> String` on `ObservedFoundationModelBackend` exactly.
- Preserve `actor BackendObservationActor` and its existing call sites; extend its test-target state and methods without exposing a production observer.
- `BackendObservation` remains an internal `Equatable, Sendable` value used by `snapshot()`, with test-only diagnostic fields representing backend return, respond entry, availability, parse state, parser acceptance, length buckets, predicate revision and prompt revision; it must not contain SDK typed-cause fields, and no raw text field may remain in the persisted projection.
- `parseSuffix` is not changed or exposed; the test-side parser conclusion must be derived from the same trim and UTF-8 boundary rules and be marked as a bypass observation when Provider parsing was not executed.

- [ ] **Step 1: Write RED tests for the expanded observation contract.**

  Add focused XCTest methods in `ContinuationDiagnosticsTests.swift` asserting:
  `backendReturn == .threw` and `enteredRespond == true` after a throwing fake;
  `backendReturn == .emptyAfterTrim` and `parseRejected == .empty` after `" \n\t"`;
  `backendReturn == .nonemptyAfterTrim` and `parseRejected == .accepted` after a valid reply;
  no respond call yields `.notCalled`, `enteredRespond == false`, and `parseRejected == .notAttempted`;
  unavailable remains `.unavailable` without throw; cancellation and a provider result with no parser execution retain `.notAttempted`/`.notObserved`.
- [ ] **Step 2: Run the focused RED command and record the expected failure.**

  Run from `/Volumes/TBU4/Workspace/Lingxi-fm-quality-impl`:
  `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter ContinuationDiagnosticsTests`.
  Expected: FAIL because the new diagnostic states and assertions are not implemented; no native authorization path may be entered.
- [ ] **Step 3: Implement the minimal internal state machine in `ContinuationDiagnostics.swift`.**

  Record respond entry before delegating; record only whether the delegate returned or threw. Classify a returned value after `trimmingCharacters(in: .whitespacesAndNewlines)` as empty or nonempty, without retaining it in the diagnostic value. Preserve the underlying return and throw behavior exactly.
- [ ] **Step 4: Implement fixed length buckets and parser state without changing Provider code.**

  Compute scalar count, grapheme count and UTF-8 byte count only while the returned value is transient. Map counts to the exact fixed bucket strings from Global Constraints. Emit `notAttempted` when no actual parser decision is known, and never map unknown to zero. Keep typed SDK causes entirely outside the state and Codable projection.
- [ ] **Step 5: Keep labels and revisions compatible with existing predicates.**

  Retain `DiagnosticLabel` independent set semantics and the exact scalar `startsWith` anchor check, literal topic `contains`, existing invalid/overlong regex and existing max-character input. Add only revision metadata to the diagnostic projection; do not alter `ContinuationQuality.passes`, `ContinuationDevelopment.developmentPasses`, or `DevelopmentSummary.record` behavior.
- [ ] **Step 6: Run the focused GREEN command.**

  Run the same `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter ContinuationDiagnosticsTests` command.
  Expected: PASS for the new and existing diagnostic tests, with no assertion that maps `backendErrors` or code 1 to throw.

- [ ] **Step 7: Commit the independently reviewable observation change.**

  After review of the staged tree, use:
  `git add apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift apple/macos/Tests/TrackBTests/ContinuationDiagnosticsTests.swift`
  `git commit -m "test: add continuation throw parse diagnostics"`

---

### Task 2: Add redacted runner records and private artifact cleanup

**Files:**
- Modify: `apple/macos/Tests/TrackBTests/NativeQualityRunner.swift:110-180`
- Modify: `apple/macos/Tests/TrackBTests/NativeQualityRunner.swift:216-302`
- Modify: `apple/macos/Tests/TrackBTests/NativeQualityRunner.swift:332-405`
- Test: `apple/macos/Tests/TrackBTests/NativeQualityRunnerTests.swift`
- Test: `apple/macos/Tests/TrackBTests/ContinuationDiagnosticsTests.swift` only if serialization helper coverage belongs there

**Interfaces:**
- Preserve `func runPhase(_ run: AuthorizedRun, backendFactory: BackendFactory, artifactWriter: any ArtifactWriter) async throws -> PhaseSummary` exactly.
- Preserve `protocol ArtifactWriter: Sendable`, including `func writeReply(_ reply: String, caseID: String, round: Int) async throws` and `func removeRawReplies() async throws`; raw writing remains private and cleanup remains mandatory.
- Preserve `struct PhaseRecord: Codable, Sendable` as the records writer boundary, but add only the approved enum/bucket/version diagnostic fields; keep existing caseID, round, stamp, outcome, error code and timing fields unchanged because they are the existing private record contract, and do not introduce a new identity field.
- Preserve `func writeSummary(_ summary: PhaseSummary) async throws` on `PrivateArtifactWriter`; records remain ignored.local/private and aggregate output remains an aggregate, never a raw record dump.
- Preserve `ExperimentBackend` prompt equality guard, one-call behavior and existing `BackendObservationActor` injection.

- [ ] **Step 1: Write RED tests for schema allowlist and no-text leakage.**

  Extend `NativeQualityRunnerTests.swift` with a synthetic reply containing recognizable input/context/anchor/topic/prompt/error markers. Encode `summary.records` and assert absence of every marker, absence of hash-like derived identifiers, absence of SDK type names/descriptions, and presence only of approved enum, bucket and revision values. Assert that existing caseID/round/stamp fields remain unchanged and no new identity field is introduced by the diagnostic fields; test the separate transient raw writer cleanup path independently.

- [ ] **Step 2: Run the runner RED command with native disabled.**

  Run:
  `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter NativeQualityRunnerTests`.
  Expected: FAIL only at the new schema assertions until the PhaseRecord projection is updated; authorization tests must remain offline and must not call a backend.
- [ ] **Step 3: Update `PhaseRecord` construction at the existing `runPhase` call site.**

  At the existing record construction after `diagnosticLabels`, project the observation to backend return, respond entry, availability, parser state, parser acceptance, fixed length buckets, labels and revision names. Keep `outcome`, `errorCode`, `duration` and existing aggregate counters under their current contracts. Do not serialize returned text, prompt text, exact lengths or error values.
- [ ] **Step 4: Make cleanup and raw lifetime explicit for every path.**

  Retain `PrivateArtifactWriter.writeReply` only as an ignored.local transient artifact path, and ensure `removeRawReplies()` executes after success, factory throw, writer throw, cancellation and cleanup failure exactly once per existing contract. A cleanup failure must remain `RunnerBlocked.cleanup`; its output must contain no payload.
- [ ] **Step 5: Add aggregate schema projection without changing quality semantics.**

  Aggregate only counts approved enum values, labels and fixed buckets. Do not reinterpret `backendErrors`, code 1, candidate improvements, safe abstains or frozen thresholds. Keep `aggregate.records = []` and do not copy old aggregate identity fields into tracked documents.
- [ ] **Step 6: Run the runner GREEN command and inspect only offline artifacts.**

  Run the same `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter NativeQualityRunnerTests` command.
  Expected: PASS for cleanup, cancellation, writer failure, no raw leakage and schema allowlist assertions; no native process or authorized phase is executed.
- [ ] **Step 7: Commit the runner and writer change after staged-tree review.**

  Use:
  `git add apple/macos/Tests/TrackBTests/NativeQualityRunner.swift apple/macos/Tests/TrackBTests/NativeQualityRunnerTests.swift`
  `git commit -m "test: redact continuation diagnostic records"`

---

### Task 3: Cover the complete mock-only diagnostic vector set

**Files:**
- Modify: `apple/macos/Tests/TrackBTests/ContinuationDiagnosticsTests.swift`
- Modify: `apple/macos/Tests/TrackBTests/NativeQualityRunnerTests.swift` if runner integration vectors require it
- Modify: `apple/macos/Tests/TrackBTests/ContinuationDevelopmentTests.swift` only for compatibility assertions around existing `DevelopmentSummary.record`

**Interfaces:**
- Use existing `ScriptedBackend.Reply`, `ObservedFoundationModelBackend`, `AppleFoundationModelsProvider`, `ContinuationQuality.request`, `diagnosticLabels`, `DevelopmentSummary.record`, `RunnerSpyBackend` and `RunnerSpyWriter`.
- Do not add a public API or a production test hook; all vectors remain XCTest-local or test-target internal.
- Keep `ContinuationQuality.classify`, `ContinuationQuality.passes`, `developmentPasses`, `SelectionPolicy.accepts` and all frozen values unchanged.

- [ ] **Step 1: Write RED tests for reply and parser boundaries.**

  Cover empty string, pure whitespace, trim result exactly 4096 UTF-8 bytes and exactly 4097 UTF-8 bytes. Assert `threw` differs from `emptyAfterTrim`; assert 4096 is accepted and 4097 is `over4096Bytes`; assert parse rejection may co-exist with empty or `invalidOrOverlong` labels without changing outcome.
- [ ] **Step 2: Add RED tests for text-shape and predicate boundaries.**

  Use original synthetic vectors for a topic appearing only in context, a suffix containing a synonym, combining sequences and emoji where scalar differs from grapheme, a legal short anchor collision, full anchor repetition, and context repetition without anchor prefix. Assert only the existing literal predicates fire; do not call any result a semantic root cause.
- [ ] **Step 3: Add RED tests for unavailable, cancellation and parse-not-attempted states.**

  Use existing fake backends and forged provider results only to model offline state transitions. Assert unavailable has no respond entry, cancellation retains the cancellation result and unknown parse state, no provider call yields `notCalled`, and a thrown backend yields `threw` with `parseRejected == notAttempted`.

- [ ] **Step 4: Add RED privacy tests for all error paths.**

  Serialize records after success, throw, empty, overlong, unavailable, cancellation and writer failure using recognizable markers. Assert no input/context/anchor/topic/prompt/raw/error description/SDK type name/actual hash is present, and unknown length is never encoded as zero.

- [ ] **Step 5: Run the focused RED command with `native env=0`.**

  Run:
  `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter 'ContinuationDiagnosticsTests|ContinuationDevelopmentTests|NativeQualityRunnerTests'`.
  Expected: FAIL at newly added assertions before implementation is complete; the command must remain offline.

- [ ] **Step 6: Implement only the minimum test-target behavior needed by the failing vectors.**

  Reuse the observation and record projection from Tasks 1–2. Do not modify any production source, prompt candidate, metric, threshold, historical artifact or native authorization file. Keep all labels independent and sorted only for stable serialization.

- [ ] **Step 7: Run the focused GREEN command and check the evidence boundary.**

  Run the same filter command with `LINGXI_NATIVE_FM_QUALITY=0`.
  Expected: PASS for all mock vectors and privacy assertions; report text must state that tests prove observation and predicate boundaries only, not native quality or GenerationError distribution.

- [ ] **Step 8: Commit the vector coverage.**

  Use:
  `git add apple/macos/Tests/TrackBTests/ContinuationDiagnosticsTests.swift apple/macos/Tests/TrackBTests/NativeQualityRunnerTests.swift apple/macos/Tests/TrackBTests/ContinuationDevelopmentTests.swift`
  `git commit -m "test: cover continuation diagnostic vectors"`

---

### Task 4: Keep Python report/aggregate contract aligned only if required

**Files:**
- Inspect first: `core/tools/experiments/track_b_bench.py`
- Inspect first: `core/tools/experiments/test_track_b_bench.py`
- Modify only if required: `core/tools/experiments/track_b_bench.py`
- Test only if modified: `core/tools/experiments/test_track_b_bench.py`

**Interfaces:**
- Preserve `build_report(document, results, mode, provenance=None)` and the existing mock/native distinction.
- Preserve `mock_results(document)` and the existing `native_quality == "pending"` result for mock mode.
- Any new reader must consume only approved diagnostic enums, fixed buckets, labels and revisions; it must reject raw text and typed SDK cause fields rather than normalize them.

- [ ] **Step 1: Write a RED contract test only if current Python consumption rejects the approved Swift schema.**

  Feed a minimal redacted diagnostic aggregate/records fixture containing backend return, parser state, availability, labels, fixed buckets and revisions. Assert accepted values and rejection of input, context, prompt, raw, error description, SDK type name, hash and unknown numeric length fields.

- [ ] **Step 2: Run the existing Python contract command in offline mode.**

  Run from `/Volumes/TBU4/Workspace/Lingxi-fm-quality-impl/core/tools/experiments`:
  `env LINGXI_NATIVE_FM_QUALITY=0 python3 -m unittest test_track_b_bench.py`.
  Expected: current tests pass if no Python change is needed; otherwise the new contract test fails before the minimal reader validation is added.

- [ ] **Step 3: Implement the smallest existing-report extension, if necessary.**

  Add validation or aggregation only at the current report boundary. Keep native quality, performance, gates, frozen 30/27/30 values, original predicates, selection policy and candidate winner behavior unchanged. Do not create a new FM native runner or a new budget.

- [ ] **Step 4: Run Python GREEN and verify mock-only status.**

  Run the same command with `LINGXI_NATIVE_FM_QUALITY=0`.
  Expected: PASS; any mock report continues to say native quality is pending and does not claim the candidate improved production quality.

- [ ] **Step 5: Commit only if this task changed tracked Python files.**

  If no change was necessary, record that fact in the review notes and make no empty commit. If changed, use:
  `git add core/tools/experiments/track_b_bench.py core/tools/experiments/test_track_b_bench.py`
  `git commit -m "test: validate continuation diagnostic aggregate"`

---

### Task 5: Final review, commands and handoff

**Files:**
- Review all files modified by Tasks 1–4.
- Review: `docs/superpowers/specs/2026-10-14-fm-continuation-diagnostics-design.md`
- Do not modify production source or native authorization artifacts.

**Interfaces:**
- No new interface; verify exact existing signatures listed in Tasks 1–4 remain source-compatible.
- The final report must describe schema fields and observed states, not model semantics inferred from deleted raw replies.

- [ ] **Step 1: Review the diff against every spec section.**

  Check that background/evidence history is stated accurately: original frozen baseline was 1 pass / 29 fail / 0 fallback over 30; original dev baseline was 1 positive / 19 semantic fail / 4 fallback with 4 backend errors; candidates had prefix 7/20 and columns 3/20, both safeAbstain 0 and backendErrors 3. Do not add historical hashes or raw identities.

- [ ] **Step 2: Review schema and privacy mechanically.**

  Search changed files for `typedThrowCause`, `localizedDescription`, `userInfo`, SDK type-name serialization, raw reply persistence, prompt/context/input/anchor/topic fields, text hashes and exact persisted lengths. Confirm `typedThrowCause` has no definition or serialized value, and only approved enums, buckets, labels and revision names are serialized.

- [ ] **Step 3: Run the full offline validation set, if execution is approved.**

  Run:
  `env LINGXI_NATIVE_FM_QUALITY=0 swift test --package-path apple/macos --filter 'ContinuationDiagnosticsTests|ContinuationDevelopmentTests|NativeQualityRunnerTests'`
  and, if Task 4 changed Python,
  `env LINGXI_NATIVE_FM_QUALITY=0 python3 -m unittest test_track_b_bench.py` from `core/tools/experiments`.
  Expected: all selected offline tests pass; no native, frozen final, candidate promotion or external model call occurs.

- [ ] **Step 4: Inspect staged tree before each final commit and after the last commit.**

  Use `git status --short`, `git diff --check`, `git diff --cached --check`, and `git diff --cached --stat`. Confirm every intended edit is staged and no untracked private artifact is included. The execution agent must not claim a test passed unless it actually ran.

- [ ] **Step 5: Commit the final review only when all prior commits and checks are complete.**

  If an integration-only commit is needed, use:
  `git commit -m "test: finalize continuation diagnostics contract"`
  Do not use scopes in commit messages. Do not commit generated ignored.local output or historical aggregate copies.

- [ ] **Step 6: Handoff a review report before any native request.**

  Report actual commands and results, changed files, schema fields, privacy checks, known gaps and skipped validations. Explicitly state that historical raw was cleaned, past semantic causes cannot be recovered, code 1/backendErrors is not throw, candidate improvement is below the gate, and any future native measurement needs separate approval with an exact budget; native future budget is not inherited.

## Self-review coverage and known gaps

- Coverage is mapped to all nine mock-only requirements in spec §7: trim-empty and throw, 4096/4097 bytes, context-only topic, synonym, scalar/grapheme, anchor collision/repetition, context repetition without anchor, unavailable/notCalled/cancelled/parse-not-attempted, and marker-based no-leakage.
- The plan preserves the original predicates and does not claim that `topicMismatch` proves semantic irrelevance or that `anchorRepeat` proves repetition; those remain literal predicate labels.
- The plan preserves `backendErrors` and error code semantics, so historical aggregate counts cannot be reinterpreted as throw counts.
- The plan intentionally does not define a typed SDK cause schema, production observer, retry path, fallback change, metric change, threshold change, native budget, native checkpoint, final gate, or production prompt promotion; it only carries existing prompt revision names as diagnostic metadata.
- The exact future native case set, call count, time window and stop condition remain pending a separate approval as required by the spec.
- Python work is conditional because the current repository has the existing `track_b_bench.py` report contract rather than a dedicated FM aggregate reader; no unrelated reporting refactor is authorized.
- No test counts are asserted in this plan beyond values already fixed by the spec or existing fixtures; execution must report actual counts.
- This document is a pending approval draft; writing it did not modify code, run tests, run native, build, or create a commit.
