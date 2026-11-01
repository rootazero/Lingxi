# General Expression Learning Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 提高未见过的自然表达识别率，使用户确认过的表达可以立即、离线并在保存重启后按全拼或双拼再次召回。

**Architecture:** AI 识别新表达，engine 记录完整选择事实，FileLearner 维护有界个人表达索引。较长表达使用独立存储与本地候选身份，短表达向现有 UserLexicon 提供派生视图；Swift 只提供输出回执、时间、字段边界与现有模型适配。所有路线最终汇入生产候选选择与提交链路。

**Tech Stack:** Rust workspace、Swift 6.4 / macOS 26、Swift Testing、现有 C FFI、版本化 TSV；不增加运行时依赖。

**Spec:** `docs/superpowers/specs/2026-11-01-general-expression-learning-design.md`（用户已于 2026-11-01 批准）。

## Global Constraints

- 仅在 `.worktrees/candidate-learning` / `candidate-learning` 工作；基线 `6cb2a094204f19e362afc662872d8ef980ca691d`。不改其他 worktree，不安装、不切换用户输入法，不推送或合并。
- 泛化规则按输入覆盖、读音、用户确认和上下文证据定义；现场两个例子仅回归，不能出现在产品分支、提示词答案列表或特例词库中。
- 长期表达 2–16 个汉字、最多 64 UTF-8 字节、4096 条；同音键返回最多 4 条。短期最多 4 个 commit / 16 个 span / 300000 ms。默认 `max_keys=48`、静态 `.lx` / UserLexicon 八音节格式不变。
- 沿用最多 4 个 AI 提案、1–2 个 L2 槽位、统一旧星号；不增加联想区域、按键语义、首位置换权限或自动上屏。
- Rust 不读系统时钟、不联网、不起线程；普通按键不写文件、不扫描全表/历史，不新增后台任务。学习持久化沿用现有边界。
- 新完整表达唯一持久源为 `learn/expressions-v1.tsv`；短词索引为派生视图。旧 `words.tsv` 的加载、容量与清理所有权保留。唯一逻辑键是规范读音＋文本。
- 学习暂停/应用禁学不得新增表达；个人召回独立于 AI 开关和云端授权。安全输入、字段变化、用户选择与候选冻结契约保留。
- 每个任务先红后绿，提交前检查 diff；每个实现任务由 fresh reviewer 检查其契约与测试。主 Agent 集成验收；同一 cwd 同时只有一个写者。
- 所有 Cargo 命令从 `core/` 经 `/tmp/lingxi-cargo-dual-wrap.sh` 执行，使用既有双锁与 4 GiB guard；wrapper 缺失或拒绝时停止，不绕过。Swift UI 测试显式 headless/offscreen。
- 真实模型只发送原创/公版固定件，经现有合法发送门；不打印凭据、真实历史或整表。不可用时准确标记质量门未验收，不能把 replay 当作真实识别成绩。

## Review Focus

1. 多音字与合法多切分：同文不同读音不互相覆盖，不能只查当前显示的一条拼音路径。Task 5 的 `personal_expression_preserves_alternate_readings_and_paths` 固定此行为。
2. 失败/陈旧/重复回执：不跨字段拼接、不重复累加短期证据，不因迟到回执复活旧目标。Task 6 的 `short_term_receipts_are_scoped_and_idempotent` 固定此行为。
3. 部分清理失败后重启：旧表达正文保留，已清统计不复活，失败不能显示成功。Task 4、8 的 `expression_statistics_clear_survives_restart` / `clear_personal_expressions_reports_failure` 固定此行为。
4. 499–650 ms 内仍未退出的 Local 调用：follow-up 不能使合法 exact 与后续请求同时丢失，修改输入后的旧结果仍必须失效。Task 7 的 `slowLocalExactSurvivesFollowUp` 固定此行为。
5. 导航冻结后学习 epoch 或 AI 更新：当前选择保持稳定，旧帧个人表达 token 不得提交。Task 5 的 `personal_expression_selection_rejects_stale_frame` 固定此行为。

---

## 文件与数据所有权

以下路径均相对工作树根；新增模块和方法名是本计划决定，已有大型模块不顺便重构。

| 文件/目录 | 职责与任务 |
| --- | --- |
| `core/tools/experiments/general_expression/`（新） | 原创/公版开发集、独立留出集、负样本、冻结 manifest、分阶段评分；Task 1、9 |
| `apple/macos/Sources/CloudAI/CloudCodec.swift` | 通用 prompt、可选字段解析隔离；Task 2 |
| `core/crates/engine/src/commit.rs`、`learner.rs`、`engine/learning.rs` | 完整表达事实与 Learner 接口；Task 3 |
| `core/crates/learning/src/expressions.rs`（新）、`tsv/expressions.rs`（新）、`learner.rs`、`tables/mod.rs` | 个人表达源表、派生短词视图、持久化与统计；Task 4 |
| `core/crates/engine/src/engine/personal_expressions.rs`（新）及候选构造/选择模块 | 有界查找、本地选择身份、排序与提交；Task 5 |
| `core/crates/engine/src/expression_memory.rs`（新）、FFI 与宿主回执/边界路线 | 最近已成功输出的短期 span；Task 6 |
| `core/crates/ai/src/l2_contract.rs`、`runtime/track_bc.rs`、Swift Local Provider/dispatcher | 通用上下文句子、字段转交和在途请求协调；Task 7 |
| learning / engine 清理接口、FFI、Swift bridge、`PreferencesWindowController.swift` | 分离“清统计”与“清个人表达”；Task 8 |
| 现有 Swift TrackB / FrameGate / NavigationPerformance 测试目标 | 生产路线回放、真实模型评估与性能；Task 9 |

## 共同验证约定

本文 `RUST <args>` 的精确执行方式为：工作目录 `core/`，运行 `/tmp/lingxi-cargo-dual-wrap.sh cargo <args>`；不通过 shell 拼接文件内容。`SWIFT <filter>` 表示工作目录 `apple/macos/`，运行 `swift test --filter <filter>`，需要 FFI 时先执行 `RUST build -p ffi --release --locked --offline`，确认本 worktree 的 `core/target/release/libffi.a` 被链接。

单测创建临时学习目录，绝不使用用户的 `learn/`。测试数据生成调用现有 testkit，不在测试里另写候选排序/读音验证算法。每个任务提交仅包含本任务指定文件和必要同模块注册，提交消息使用 conventional commits。

## Task 1: 先冻结独立验收集与评分契约

**Files:** Create `core/tools/experiments/general_expression/{dev.json,heldout.json,negative.json,manifest.json,evaluate.py,test_evaluate.py,README.md}`；Create `apple/macos/Tests/TrackBTests/GeneralExpressionFixtureTests.swift`。

**Interfaces:** JSON case 固定字段 `id/category/family/split/raw_input/scheme/selected_prefix/context/accepted_texts/accepted_readings/forbidden_behavior/source`。`accepted_readings` 为每个可接受文本明确列出规范拼音，读音由固定件明确提供，不能从预期答案在运行时猜读音。结果 JSONL 固定字段 `case_id/repetition/provider/model/prompt_hash/stage/candidate_texts/reject_reason/elapsed_us`；`stage` 枚举 `proposal/decoded/proved/published/learned/reloaded`。`evaluate(records: list[dict], manifest: dict) -> dict` 只消费公开固定件，不调用模型。

- [ ] **Step 1: 写失败测试。** 独立于 prompt 编写者的子 Agent 编制 8 类各至少 20 条、至少 80 条 family 独立留出、另 40 条负样本；现场两例另列。先测试类别覆盖、family 不交叉、来源、允许答案集合与 SHA 冻结，避免根据模型结果改答案。

```python
import unittest

class EvaluationTests(unittest.TestCase):
    def test_frozen_coverage_and_stage_scoring(self):
        assert min(category_counts.values()) >= 20
        assert len(heldout) >= 80 and len(negative) >= 40
        assert not (dev_families & heldout_families)
        assert evaluate(proposed_only, manifest)["published_recall"] == 0
        assert evaluate(published_accepted, manifest)["published_recall"] == 1
```

- [ ] **Step 2: 跑红。** `python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'`；应因缺固定件/评分入口失败，不以格式错误冒充业务失败。
- [ ] **Step 3: 实现固定件校验与离线评分。** `GeneralExpressionFixtureTests` 从仓库固定路径读取同一 manifest，拒绝样本泄漏、缺类别、重复 id 与篡改 SHA；不把答案注入生产 prompt。保存本基线 revision/prompt hash/模型生成参数；若发送门允许，在改 prompt 前采集三次基线，否则记录 blocker，后续从同一基线单独重建测量。
- [ ] **Step 4: 跑绿。** 同 Python 命令（必须报告实际执行测试数且大于零）及 `SWIFT GeneralExpressionFixtureTests`；全部通过。冻结后任何数据更改需要重新报告，不能在看到最终留出结果后继续把它当未见测试。
- [ ] **Step 5: 提交。** `test(ai): freeze general expression evaluation cases`；包含固定件来源及 manifest，不包含凭据或模型产生的真实用户文本。

## Task 2: 统一完整表达 prompt，隔离可选字段失败

**Files:** Modify `apple/macos/Sources/CloudAI/CloudCodec.swift`；Test `apple/macos/Tests/CloudAITests/{CloudCodecTests.swift,CloudCodecValidationTests.swift,CloudDecisionCodecTests.swift}`；Create `apple/macos/Tests/CloudAITests/GeneralExpressionCodecTests.swift`。

**Interfaces:** 保持 `CloudCodec.decodeL2(_ data: Data, request: AIL2Request) throws -> L2RawResponse` 和现有 request/response 布局。`words` 仍按原有严格结构验证；只有可选 `decision`、`sentence_candidate` 的无关错误按对象隔离，拒绝原因使用有界枚举，不包含正文。未知词不新增“必须查到本地整词”的准入条件。

- [ ] **Step 1: 写失败测试。** `completeExpressionsAreNotRestrictedToDictionaryItems` 检查共享 prompt 不再包含五音节句子拒绝与互相冲突的总禁令；`malformedOptionalPayloadPreservesValidWords` 参数化缺失/错误 decision、sentence；反例证明错误 `words` 与错误完整输入跨度仍被拒绝。

```swift
let decoded = try CloudCodec.decodeL2(validWordsWithMalformedOptional, request: request)
#expect(decoded.words.count == 1)
#expect(decoded.sentence_candidate == nil)
#expect(throws: (any Error).self) {
    try CloudCodec.decodeL2(malformedWords, request: request)
}
```

沿用现有 decoder 的具体错误类型，不为满足示例断言新建错误体系。

- [ ] **Step 2: 跑红。** `SWIFT GeneralExpressionCodecTests`；合法 words 被坏附加对象抹去的回放失败。
- [ ] **Step 3: 实现共享规则。** 用完整当前输入覆盖区分 exact、correction、后文；允许通用表达类别，不列目标答案或固定句式。不改变 16 字/64 字节及四提案上限，不通过降低身份/证明要求换召回。可选对象局部 decode 后分别丢弃，保留现有错误观察通道。
- [ ] **Step 4: 跑绿。** 新 suite 以及 `SWIFT CloudCodec`、`SWIFT CloudDecisionCodec`；结构、错误读音声明、UTF-8 边界负样本保留原预期。此步只证明契约，真实识别率到 Task 9 测量。
- [ ] **Step 5: 提交。** `fix(ai): decode complete expressions consistently`。

## Task 3: 独立表达“整条已确认”的提交事实

**Files:** Modify `core/crates/engine/src/{commit.rs,learner.rs,types.rs,lib.rs,engine.rs,engine/learning.rs,engine/l2.rs}`；`engine.rs::select_candidate` 与 `commit.rs::candidate_segments` 是已有 L1 Word/Sentence/partial 提交入口；Create `core/crates/engine/tests/confirmed_expression.rs`。

**Interfaces:** 新增 `ConfirmedExpression { text: String, syllables: Vec<u16>, sources: Vec<SegmentSource> }`，`Commit` 新增 `confirmed: Option<ConfirmedExpression>`，Rust `Frame` 新增 `confirmed_expression: Option<ConfirmedExpression>`（只伴随实际 `commit`，不加入 C 帧正文）。它只表达最终候选选择事实，不更改 `CommittedSegment.selected` 含义；`Learner::on_commit(&mut self, commit: &Commit)` 签名不变。FFI 可在把 Rust 帧转为 C 帧时保留该事实，供 Task 6 关联输出回执。最终 raw keys 不得用作纠正后文字的标准音节。

- [ ] **Step 1: 写失败测试。** `whole_selection_has_one_confirmed_expression` 参数化 L1 Word、L1 Sentence、partial→full、单个 L2 exact/correction/已证明有界补充。`unconfirmed_or_unreadable_input_has_no_expression` 覆盖 preview/cancel/Raw/English/voice/禁学；2、8、9、16、17 字边界与同文不同读音均走真实 engine。

```rust
assert_eq!(commit.confirmed.as_ref().map(|x| x.text.as_str()), Some(expected));
assert_eq!(commit.confirmed.as_ref().unwrap().syllables, canonical);
assert!(sentence_segments.iter().all(|x| !x.selected));
assert!(raw_commit.confirmed.is_none());
```

- [ ] **Step 2: 跑红。** `RUST test -p engine --test confirmed_expression`；当前没有独立确认事实，应编译失败或断言缺失。
- [ ] **Step 3: 实现完整确认边界。** 在最终选择入口将已确认 partial 与最后候选的真实文本/规范读音组成事实；中途 raw/英文或读音不完整则无整条事实。单 segment 也可以是完整表达。保持 `joined_word` 及原 segment/ngram 统计兼容，不通过设全段 selected=true 修补。
- [ ] **Step 4: 跑绿。** 新测试与现有 engine 选词/commit 测试；检查每次真实选择只有一次 learner 提交，超容量只跳过整条表达，不丢逐词统计。
- [ ] **Step 5: 提交。** `feat(engine): record confirmed complete expressions`。

## Task 4: 实现有界源表、短词派生视图与安全持久化

**Files:** Create `core/crates/learning/src/{expressions.rs,tsv/expressions.rs}`；Modify `core/crates/learning/src/{lib.rs,config.rs,constants.rs,learner.rs,tables/mod.rs,tsv/mod.rs,tsv/read.rs,tsv/write.rs}`、engine 的 `learner.rs`；Create `core/crates/learning/tests/personal_expressions.rs`；Extend `tests/data_safety.rs`。

**Interfaces:** engine 导出 `PersonalExpression { text: String, syllables: Vec<u16>, uses: u32, last_tick: u32 }`；Learner 增加默认空实现 `personal_expressions(&self, syllables: &[u16]) -> Vec<PersonalExpression>`（最多 4 条）。新增 `Learner::clear_personal_expressions(&mut self) -> Result<bool, LearnError>`，空实现返回 `Ok(false)`。FileLearner 消费 Task 3 的 `Commit.confirmed`；持久行保存 text、规范 syllables、uses、last_tick，沿用逻辑 tick，不保存系统时间。

- [ ] **Step 1: 写失败测试。** `confirmed_expression_roundtrip` 覆盖即时查到、persist→reopen、2/8/9/16/17 字、4096 容量及每键四条；`same_text_different_reading_is_preserved`；`expression_statistics_clear_survives_restart`；`unknown_expression_version_never_overwrites_source`；`legacy_words_and_derived_words_have_one_display_identity`。

```rust
assert_eq!(learner.personal_expressions(&reading).len(), 1);
assert_eq!(reopened.personal_expressions(&reading)[0].text, text);
assert_eq!(uses_after_repeat, uses_before + 1);
assert!(records.len() <= 4096 && bucket.len() <= 4);
assert_eq!(legacy_words_before, legacy_words_after_clear);
```

- [ ] **Step 2: 跑红。** `RUST test -p learning --test personal_expressions`；当前接口/存储不存在。
- [ ] **Step 3: 实现表与索引。** 按规范音节键分桶，正文＋读音去重，桶内稳定排序；`Tables::apply` 保持一次 segment/ngram 统计，消费 `Commit.confirmed` 时把整条表达写入新表，不再经 `learn_joined` 独立创建同一条 `words.tsv` 记录。八音节内的同一表向 UserLexicon 提供派生只读视图，epoch 一致更新；旧词仍保留独立所有权。满容量时在既有维护边界淘汰，前台只进行有界准入，不全表排序。初次确认必须可立即查到，不得被旧用户词 hide-heat 阈值意外隐藏。
- [ ] **Step 4: 实现 TSV 与清理恢复。** 复用现有原子写入、坏行隔离、版本/读取失败禁写和 LoadReport；文件缺失视为空。把表达统计纳入既有 `statistics.clear` 恢复语义；清统计保留正文/读音并重置 uses/热度，重启不复活。清个人表达写入空的版本化源表并清派生视图；写失败返回错误，不伪造落盘成功，不影响旧词/配置。
- [ ] **Step 5: 跑绿。** 新 suite、`RUST test -p learning --test data_safety`、`RUST test -p learning --test engine_roundtrip`；所有真实文件往返和失败恢复通过，无用户目录访问。
- [ ] **Step 6: 提交。** `feat(learning): persist bounded personal expressions`。

## Task 5: 把本地表达接入真实候选与选择身份

**Files:** Create `core/crates/engine/src/engine/personal_expressions.rs`；Modify `core/crates/engine/src/{engine.rs,types.rs,commit.rs,candidates/assemble.rs}`、`core/crates/ffi/src/{abi.rs,frame.rs,slice.rs,ai_host/wake.rs,host/selection.rs}`、`apple/macos/Sources/RustHostBridge/FrameSnapshot.swift`；Test `core/crates/ffi/tests/{frame.rs,slice.rs,host.rs}`；Create `core/crates/learning/tests/personal_expression_candidates.rs`、`apple/macos/Tests/FFIBridgeTests/PersonalExpressionCandidateTests.swift`；Extend `apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift`。

**Interfaces:** 消费 Task 4 的 `Learner::personal_expressions`。新增 `CandidateKind::PersonalExpression { token_id: u64 }`，文字使用 `TextRef::Owned`；新增 engine 私有 `select_personal_expression(&mut self, token_id: u64) -> Option<String>`，由已有 `select_candidate` 分派。opaque token 由 engine 注册表维护，绑定 composition / scheme / learner epoch / 当前剩余 key span；不伪造 WordId，不复用 L2 token。C 和 Swift 增加 candidate kind `personalExpression=6`，C source 仍为 Owned，不修改 `LxCandidate` 布局或候选 ABI v2；token 不出 Rust。外部沿用 L1/v2 的 generation＋绝对索引选择路线，`Host::selection` 校验旧帧后再进入 engine token 校验。AI preview 将其映射为普通完整中文表达；frame/slice 两条映射必须一致。头文件沿用现有生成方式同步，旧版本无法识别的新 kind 必须按现有 unknown-kind 路径拒绝，不能误作静态 Word。

- [ ] **Step 1: 写失败测试。** `learned_expression_is_selectable_without_ai` 通过 FileLearner＋engine 真实选词；`personal_expression_preserves_alternate_readings_and_paths` 用全拼、双拼、多切分、多音字；`personal_expression_selection_rejects_stale_frame` 覆盖按键/scheme/epoch/字段变化；`frozen_navigation_does_not_move_selected_expression`；同文 L1/L2 只展示一次，候选绑定当前实际匹配读音，不覆盖另一个读音的持久记录。

```rust
assert!(frame.candidates.iter().any(|x| x.text == expected));
assert_eq!(selected_frame.commit.as_deref(), Some(expected));
assert!(select_from_old_frame.is_err());
assert_eq!(same_text_candidates, 1);
assert_eq!(frozen_selected_identity_before, frozen_selected_identity_after);
```

- [ ] **Step 2: 跑红。** `RUST test -p learning --test personal_expression_candidates`；应缺失可选本地完整表达。
- [ ] **Step 3: 实现查询/排序/选择。** 遍历现有有界解析路径并访问匹配桶，不只取展示拼音路径；重新证明完整剩余输入覆盖。把确认表达放进“全跨度完整精确中文”层，按既有有效上下文、选择热度、最近 tick、稳定平局排序；优先于机械拼句/raw-key 英文但不永久钉首位。L1 其他候选和已选前缀保留，选择进入 Task 3 同一路径且不双计统计。
- [ ] **Step 4: 验证 C/Swift/UI 往返。** `RUST test -p ffi`、新 Rust suite、`SWIFT PersonalExpressionCandidateTests`、`SWIFT L2SelectionPanelTests`。显式 offscreen；确认普通本地表达没有 AI 星号，未确认 AI 仍为统一星号，1–2 槽不变。新增候选类型的 C/Swift 映射、原 C 布局、Swift enum exhaustiveness 和陈旧 token 拒绝均通过。
- [ ] **Step 5: 提交。** `feat(engine): recall confirmed expressions as local candidates`。

## Task 6: 接入有回执的短期连续表达与完整边界

**Files:** Create `core/crates/engine/src/expression_memory.rs`；Modify `core/crates/engine/src/{engine.rs,lib.rs}`、`core/crates/ffi/src/{host.rs,ai_abi.rs}`、`apple/macos/Sources/RustHostBridge/{RustHostBridge.swift,FrameSnapshot.swift}`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`、`apple/macos/Sources/InputController/{InputController.swift,PredictionCoordinator.swift,UserHistoryContext.swift}`；Create `core/crates/engine/tests/expression_memory.rs`、`apple/macos/Tests/FrameGateTests/ExpressionBoundaryTests.swift`。

**Interfaces:** `ExpressionMemory` 消费 Task 3 的完整规范读音事实，使用 `observe_expression_output(&mut self, receipt_id: u64, field_scope: u64, now_ms: u64)` 与 `clear_expression_memory(&mut self)` 内部入口。FFI host 仅保留最近一次待回执提交的 fact＋frame generation；新增 `lx_host_observe_expression_output(host: *mut LxHost, receipt_id: u64, expected_generation: u64, field_scope: u64, now_ms: u64, verified: u32) -> LxStatus` 与 `lx_host_clear_expression_memory(host: *mut LxHost) -> LxStatus`，沿用现有 panic/null/status 契约。Swift 从 `OwnCommitReceipt.capture` 成功事实、既有字段身份及注入单调时钟传参，不发送额外正文/读音；Rust 复用提交事实内的来源和规范读音，不能从旧 raw keys 回猜。失败 verified=0 清待回执事实。入口接在通用输出路线，不能只在 AI enabled 的 coordinator 内调用。Task 5 查询合并短期精确命中，按同一排序去重后每个规范读音最多提供 4 条个人表达，选择后才长期化；回执去重与清边界同时失效待确认 fact，避免迟到复活。

- [ ] **Step 1: 写失败测试。** `separate_commits_recall_short_span_without_persisting_join`、`selected_short_span_promotes_once`、`short_term_receipts_are_scoped_and_idempotent`；参数化标点、空格、换行、英文/raw、光标/焦点、reset、编辑中断、secure、300000 ms 过期；验证已有长期单条不会被短期清理删除。

```rust
assert!(short_term_match.is_some());
assert!(!persisted_expressions.contains(&unselected_join));
assert_eq!(after_select_joined_uses, 1);
assert!(after_boundary_match.is_none());
assert!(memory.commit_count() <= 4 && memory.span_count() <= 16);
```

- [ ] **Step 2: 跑红。** `RUST test -p engine --test expression_memory` 与 `SWIFT ExpressionBoundaryTests`；当前缺跨提交读音召回或宿主边界漏传。
- [ ] **Step 3: 实现 Rust 有界记忆。** 保存最近连续成功输出的中文片段，最多 4 commits / 16 spans / 5 分钟，只为完整读音匹配提供候选；无读音、超限、字段不一致不拼接。明确纠正/撤销回执只影响已证实的短期条目及本轮排序，Backspace 不作为全局删词证据。
- [ ] **Step 4: 接齐 Swift 边界。** 普通标点、空组合空格/Enter 也更新近期语义上下文和短期链路。输出失败/重复/迟到回执不能新增 span；避免同一次 output 通过两条回调重复学习。沿用当前回执 ledger，不新增跨应用编辑跟踪器。
- [ ] **Step 5: 跑绿。** 新 suite 加 `SWIFT UserHistoryContextTests`、`SWIFT UserHistoryPersistenceTests`、`SWIFT ControllerInputV2Tests`。测试固定虚拟时间，窗口 offscreen，不用真实宿主文本或 UI 焦点。
- [ ] **Step 6: 提交。** `feat(input): recall bounded confirmed commit spans`。

## Task 7: 贯通 Local 结果与通用上下文句子，修复 follow-up 丢结果

**Files:** Modify `apple/macos/Sources/AIProvider/{LocalAILanguageModelProvider.swift,ProviderDispatcher.swift}`、`apple/macos/Sources/InputController/PredictionCoordinator.swift`；Modify `core/crates/ai/src/{l2_contract.rs,runtime/track_bc.rs}`；Extend `core/crates/ai/tests/{l2_sentence_candidates.rs,track_bc_scheduler.rs}`；Create `apple/macos/Tests/AIProviderTests/LocalExpressionRoutingTests.swift`。

**Interfaces:** 保持 `AIL2LanguageModelProvider.run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult`；Local 转交 `sentenceCandidate` 与现有 words/decision 一致。scheduler / dispatcher 的协调只允许复用同一输入身份仍有效的在途 exact；不增加 Provider 单槽并发，不把旧 stamp 改成新 stamp。

- [ ] **Step 1: 写失败测试。** `localProviderForwardsSentenceCandidate`；`slowLocalExactSurvivesFollowUp` 用可控未返回 backend，在 499/500/650 ms 驱动真实 scheduler/dispatcher；修改输入后同一迟到结果必须失效。Rust `context_sentence_uses_generic_evidence_not_literal_templates` 使用独立未见表达，另测缺锚点、typed prefix 不连续、UTF-8 span 错误、terminal=false、时机不足被拒绝，exact 无上下文仍有效。

```swift
#expect(result.sentenceCandidate != nil)
#expect(await backend.maximumConcurrentCalls == 1)
#expect(publishedExactTexts.contains(expected))
#expect(stalePublishedTexts.isEmpty)
```

- [ ] **Step 2: 跑红。** `SWIFT LocalExpressionRoutingTests`、`RUST test -p ai --test l2_sentence_candidates`；证明字段丢失与慢调用 follow-up 失败路径，而非仅验证私有布尔值。
- [ ] **Step 3: 实现最小协调。** 去除人称/动宾/上文结尾文字白名单，保留 anchor/digest/revision、typed 前缀、规范音节、UTF-8 spans、本地读音、terminal、有界后文与时机资格。Local 完整转交 decoder 输出；仍有效初次识别在途时不启动会使两边失效的 follow-up，结果返回后按已有资格决定是否延续，不能绕过取消与 generation 校验。
- [ ] **Step 4: 跑绿。** 新 suite、`RUST test -p ai --test track_bc_scheduler`、`RUST test -p ai --test track_bc_contract`、`SWIFT CloudLanguageModelProviderBehaviorTests`；Cloud debounce/超时不扩大，AI 关闭/secure 路线仍回退 L1。
- [ ] **Step 5: 提交。** `fix(ai): preserve complete expression results across follow-ups`。

## Task 8: 提供范围准确的个人表达清理操作

**Files:** Modify `core/crates/engine/src/engine/learning.rs`、`core/crates/ffi/src/host.rs`、`apple/macos/Sources/RustHostBridge/RustHostBridge.swift`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`、`apple/macos/Sources/InputController/{PreferencesWindowController.swift,InputController.swift}`；Extend `apple/macos/Tests/TrackBTests/PreferencesBindingTests.swift`；Create `apple/macos/Tests/FrameGateTests/PersonalExpressionCleanupTests.swift`。

**Interfaces:** 消费 Task 4 的 `Learner::clear_personal_expressions(&mut self) -> Result<bool, LearnError>`。engine `clear_personal_expressions(&mut self) -> Result<MaintainOutcome, Error>` 与已有维护接口一致；C 新增 `lx_host_clear_personal_expressions(host: *mut LxHost, out_frame: *mut *const LxFrame) -> LxStatus`。HostBackend、RustHostBridge、活动 controller 均暴露 `clearPersonalExpressions() throws -> FrameSnapshot`；宿主沿用现有清统计规则：非空组合返回 INVALID_ARGUMENT 且零副作用，不承诺稍后自动执行。新 UI 文案“清空个人表达”，明确不删除旧用户词、配置或其他历史。

- [ ] **Step 1: 写失败测试。** `clearPersonalExpressionsKeepsLegacyWordsAndSettings`、`clear_personal_expressions_reports_failure`、`clearStatisticsKeepsExpressionReadings`；非空组合拒绝且零副作用、成功后 epoch/旧帧 token 失效、持久化后重启为空。确认对话使用可注入响应，测试显式 offscreen，不真的执行模态窗口。

```swift
#expect(personalExpressions.isEmpty)
#expect(legacyWords == originalLegacyWords)
#expect(settings == originalSettings)
#expect(failedWrite.successMessage == nil)
```

- [ ] **Step 2: 跑红。** `SWIFT PersonalExpressionCleanupTests`；目前无独立清理入口。
- [ ] **Step 3: 实现清理。** 按现有破坏性操作确认方式连接活动 controller；成功提示准确、失败可见。现“清除学习统计与近期上下文”清空短期 span、重置表达统计但保留正文和读音；不复用为删新表。清理只发生在用户主动操作，不加按键 I/O。
- [ ] **Step 4: 跑绿。** 新 suite、`SWIFT PreferencesBindingTests`、Task 4 清理恢复测试与 `RUST test -p ffi`；分别验证取消、成功、组合中拒绝、写失败，不以 stub FFI 声称真实持久化通过。
- [ ] **Step 5: 提交。** `feat(macos): add scoped personal expression cleanup`。

## Task 9: 端到端、真实质量与性能验收

**Files:** Create `apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift`、`apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift`；Extend Task 1 评分器/README；Create `docs/research/2026-11-01-general-expression-validation.md`；必要的原有 ABI/资源门禁更新随所属任务完成，不能在本步放宽门禁。

**Interfaces:** 消费冻结 manifest 与生产 provider/codec/FFI/engine/learner；离线 suite `GeneralExpressionQualityTests.testFrozenReplay`；真实模型 suite `GeneralExpressionQualityTests.testConfiguredProviderQuality` 显式运行、经现有配置与发送门，用同一 provider/model/参数对基线和最终 revision 各三次；评分输出 Task 1 的分阶段 JSONL。性能 suite 输出场景名、样本数、P50/P95/P99、峰值内存和每键分配，不记真实用户正文。

- [ ] **Step 1: 写失败测试。** 真实生产回放覆盖提议→decoder→proof→槽位→选择→立即召回→persist/reopen→全拼/双拼；覆盖单个 OOV exact 在既有校验通过时发布、明确选择后按所绑定规范读音学习和重启召回，不额外加本地整词存在门；短期 span 复用普通 L1 选择且无 AI 星号。按类别/阶段统计缺失原因。未选择的 AI、错误声明读音、局部冒充全跨度、已选前缀改写、过期/secure、跨句历史/恶意上下文均验证禁止行为。

```swift
#expect(published.contains(where: { accepted.contains($0.text) }))
#expect(immediateOffline.contains(expected))
#expect(reopenedOffline.contains(expected))
#expect(negativeBoundaryViolations == 0)
```

- [ ] **Step 2: 跑红并补集成缺口。** `SWIFT GeneralExpressionQualityTests.testFrozenReplay`；只定向修复真实链路失败，不降低断言或重建测试替身算法。所有修复回到所属任务加回归，保存原因。
- [ ] **Step 3: 跑离线绿及全量门禁。** 从 core 依次 `RUST fmt --all --check`、`RUST clippy --all-targets --all-features -- -D warnings`、`RUST test --workspace`、`RUST llvm-cov --workspace --fail-under-lines 80`、`RUST audit`、`RUST check -p engine --target aarch64-apple-ios`；语料工具在仓库根依次执行 `uv sync --locked --directory core/tools/corpus`、`uv run --directory core/tools/corpus pytest -q`、`uv run --directory core/tools/corpus python -m corpus.cli check-policy`。在 `core/` 使用 CI 固定的 cbindgen 0.29.4 经同一 wrapper 运行 `/tmp/lingxi-cargo-dual-wrap.sh cbindgen --config crates/ffi/cbindgen.toml --crate ffi --output crates/ffi/include/lingxi_track_a.h`，随后回到仓库根运行 `git diff --exit-code -- core/crates/ffi/include/lingxi_track_a.h` 确认生成头已随所属任务提交。重建 FFI archive 后从 macOS 包 `swift test`，并运行 `bash apple/macos/Scripts/test-build-install-gates.sh`（仓库根）。记录环境阻塞与测试失败，不将未跑项目写成通过。
- [ ] **Step 4: 真实模型质量测量。** 运行显式 suite，不绕过配置/授权。总体两槽内有效召回率 ≥85%，各类 ≥70%，总体高于基线；正常 L1 对照集错误干预不高于基线。报告三次波动、四提案召回/两槽召回、错误候选/错误读音/错误学习率。结构/身份/隐私负样本全部通过；模型语义或未知字读音失败诚实单列，不能将按键覆盖证明冒充文字读音证明。达不到门槛保持任务未完成并报告失败类，不删样本调分。
- [ ] **Step 5: 性能测量。** `SWIFT PersonalExpressionPerformanceTests`：空库/4096 条/同音满桶/连续提交/维护五场景，固定预热与样本量，测 host 按键处理、offscreen 首帧候选、L2 校验应用；报告 P50/P95/P99 与 CPU/峰值内存/每键分配。目标 P95 分别 ≤5/20/2 ms；引擎局部计时和 headless 回放的覆盖范围分别注明，不能冒充真实前台应用体验。检查普通按键零新增文件 I/O、无全表扫描与新线程。
- [ ] **Step 6: 整分支独立审查、最终构建与交付记录。** fresh reviewer 对相对基线完整 diff 检查泛化、层次、学习闭环、旧词兼容与资源；修复阻塞项后只复测受影响范围。干净提交后仓库根运行 `bash apple/macos/Scripts/build-input-method.sh --app-only`，核对签名/manifest/本 worktree Rust archive；不带 `--install`。记录最终 SHA、实际测试、质量/性能门与残余限制。提交 `test(input): validate general expression learning end to end`。

## 顺序、验收与停止条件

Task 1 冻结后才能调 prompt；Task 3→4→5 是单一路径，候选身份确定后接 Task 6；Task 2 与 Task 7 的契约一致后进入 Task 9。Task 8 依赖 Task 4、5、6 的清理和失效语义。可做只读并行审查，但不在同一 worktree 同时让两个子 Agent 写文件。

独立 builder check 的问题若已被代码事实或本文合同解答，直接补文档；合理内部实现选择由主 Agent 决定。只有会改变用户已批准目标/行为的真实取舍才回到用户。测试、构建、模型发送门或性能门存在阻塞时明确记录，不把部分实现当完成。

## 主 Agent 自审记录

计划覆盖：设计 §5 → Task 2、7；§6 → Task 3、6；§7 → Task 4、5、8；§8 ABI/宿主 → Task 5、6、8；§9 → Task 1、9；§10 → Task 4、5、9。检查新接口名称在消费任务一致，五项 Review Focus 均有具名测试。执行前读取本文与 spec；每任务回传关键 diff、红/绿证据和未解决风险，最后由主 Agent 根据真实证据验收。
