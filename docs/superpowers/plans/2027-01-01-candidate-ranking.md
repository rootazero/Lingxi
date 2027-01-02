# 候选全序与成功上屏学习 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 同一输入的全部可选项位置可复现，只有符合契约的成功上屏能改变下次顺序。

**Architecture:** 共享内核以本次组合和静态词源生成基础序列，叠加精确个人表达和按读音记录的置首顺序。宿主核实文档写入后才能结算学习，L2 投影沿用原编号。所有页面从同一逻辑序列取值。

**Tech Stack:** Rust workspace、C ABI、Swift、Kotlin、TSF、fcitx5、TypeScript、Bash，沿用现有工具链。

**Spec:** [已批准设计 a5dbfa4d](../specs/2027-01-01-candidate-ranking-design.md)

## Global Constraints

- 仅在 `.worktrees/candidate-ranking` 分支 `fix/candidate-ranking` 执行，起点 `9aa43055`。按文件提交，每阶段复核实际 diff 和运行记录，不合并、推送或发布。
- Cargo 命令前一律加 `bash apple/Scripts/cargo-guarded.sh`，串行执行。以下 `test …` 均表示该脚本后接 `cargo test --locked --offline …`。从任务树根运行，按交接环境隔离 `target/ranking/{cargo,tmp,home,cache}`，用 `cargo build --locked --offline -p lx-build` 生成 `$LXB`。词库只读 `$LINGXI_ACCURACY_DICT` 对应 `2026.12.27.1`，先核对两项 SHA-256。
- 禁止接触个人输入法、私人学习、Windows11、系统证书、未获准的远端及付费服务。Rust 不调系统或网络，按键不落盘。安全输入不学习、不回读、不进入 AI。Scheduler 异步派发，旧代丢弃，L1 独立可用。
- 默认 2，0 暂停调频，1–4 逐个覆盖。组合一次置首，AI 首次只入列。偏好最多 4096 桶，各 4 个竞争者、4 个历史，另 4 个溢出候补读音。个人表达 4096 项，2–16 音节，最多 64 字节。
- 保留原测试的非冲突保护，每项新行为先记录可解释的失败再复跑。每步只提交所列职责相关文件，记录取舍和回退方法。通过条件要求测试执行数大于零，基准、原生实测和替身结果分别记录。

## Review Focus

1. 连续两次同文写入，第二次客户端静默拒绝时不能重复计票（任务 5、6）。
2. 跨切分 `xian` 与 `xi'an` 竞争后重启，不能按加载顺序恢复错误首选（任务 2）。
3. 初始全页恰好装满，迟到 AI 结果不能替换原末项（任务 4）。
4. 用户撤销前段再选，不能把已撤销文字带进新词（任务 3）。
5. 第 4097 个读音投一票时不能撤销任何有效首选（任务 2）。

---

以下 Rust 路径相对 `core/crates/`，其余相对任务树根。各测试中的变量由相应文件现有夹具或指定输入产生，保留真实汉字和音节校验。

### Task 1  固定搜索、排序和分页

**Files**  修改 `engine/src/engine.rs`、`engine/src/engine/selection.rs`、`engine/src/scorer.rs`、`engine/src/lattice/beam.rs`、`engine/src/candidates/{evidence,sentence}.rs`、`engine/src/engine/personal_expressions.rs`。测试 `ffi/tests/dictionary_accuracy.rs` 和 `learning/tests/stable_preference_ranking.rs`。

**Interfaces**  沿用 `Engine::context_word(&self) -> Option<WordId>`、`sort_evidence(entries: &mut [CandidateEvidence])` 和 `compare_evidence(a: &CandidateEvidence, b: &CandidateEvidence) -> Ordering`。复用 `Archive::open`、`prime`、`join_pages` 回放。

- [ ] 先在 `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`、`docs/superpowers/specs/2026-11-05-l1-ranking-learning-stability-design.md`、`docs/superpowers/specs/2026-11-03-keyboard-ai-recognition-ranking-design.md` 和 `docs/architecture/system-contract.md` 写日期修订，标清默认值、到期、个人热度与自动置换冲突的优先级。
- [ ] 加 `stable_archive_order`，对照无学习、空学习和先提交「你」「通知」、仅学「起手」的逐页语义序列。对 `daoshiwotongzhini` 断言 `assert_eq!(after, cold); assert_eq!(cold[0].text, "到时我通知你");`。另测退格、翻页返回和未达标整列。
- [ ] 执行 `test --release -p ffi --test dictionary_accuracy stable_archive_order -- --ignored --exact`，记录第一处分歧及搜索剪枝前后的目标状态。
- [ ] 隔离前次提交、学习权重与局部个人表达，保留组合内静态转移。并列按稳定身份裁决，截断前裁决，清除仅恢复首项的冗余逻辑。保留资源和精确中文优先。
- [ ] 重跑同一命令与 `test -p learning --test stable_preference_ranking`，检查所有页差异为 0，保留旧测试中的锁定前缀和分词保护。
- [ ] 按路径提交 `fix: 固定基础候选召回与分页顺序` 并独立复核。

### Task 2  记录主动票与换首顺序

**Files**  修改 `learning/src/preferences.rs`、`learning/src/tsv/{preferences,generation,mod}.rs`、`learning/src/tables/mod.rs`、`engine/src/{selection,engine/selection}.rs`、`engine/src/candidates/evidence.rs`。测试 `learning/tests/{stable_preference_ranking,calendar_persistence,selection_intent_roundtrip}.rs`、`learning/src/learner/tests.rs`。

`learning/src/expressions.rs` 的个人表达存储变更全部移交任务 3。

**Interfaces**  `SelectionPreferences::observe(&mut self, selection: &ActiveSelection, tick: u32)` 记录主动成功，`query(&self, readings: &[Vec<u16>]) -> Vec<SelectionPreference>` 向任务 1 返回有效历史，`Engine::current_selection_preference(&self) -> Option<crate::SelectionPreference>` 仅报告当前有效首项。

- [ ] 加 `ordered_promotions_survive_reload`、`overflow_vote_preserves_heads`、`legacy_day_migration`。连续将索引 2、3 达标，断言 `assert_eq!(indices, [3,2,0,1]); assert_eq!(reopened, indices); assert_eq!(heads_after_one_overflow_vote, heads_before);`。覆盖交替投票、0、1–4、降门槛、清理、五次以上换首、29/30/31 天和回拨、`xian` 与 `xi'an`。
- [ ] 运行 `test -p learning --test stable_preference_ranking --test selection_intent_roundtrip --test calendar_persistence`，确认原实现丢失历史或到期。
- [ ] 复用偏好桶与保存世代，按有效提交顺序去重移动目标，竞争胜出才重置本轮。按设计限制容量，仅迁移旧世代时排除可证明过期的 P，保留 V 和无日期 P。删除运行时到期与被动刷新排序的路径，保留热度统计衰减。处理损坏行和回退备份。
- [ ] 重跑并执行 `test -p learning --lib`，确认快照重开、清除和旧文件降级无误。
- [ ] 按路径提交 `fix: 持久化有界的主动置首顺序` 并独立复核。

### Task 3  分段造词与 AI 收录

**Files**  修改 `engine/src/composition.rs`、`engine/src/engine/{learning,preview,personal_expressions,selection}.rs`、`learning/src/{expressions,tables/mod}.rs`。测试 `learning/tests/personal_expression_candidates.rs`、`engine/tests/learning.rs`、`ffi/src/host/l2/tests/selection_intent_tests.rs`。

**仅核验（2027-01-01 修订）** `engine/src/commit.rs` 已逐字核验汉字、规范音节和长度，个人表达收录另设两音节下限。`learning/src/tsv/generation.rs` 已按传入行序读写 v3，首次收录顺序由上游表维护。两处复用现有实现，以选择及重开回归核验。

**Interfaces**  使用任务 2 的 `observe` 与 `query`。现有 `Engine::confirm_commit_with_intent(&mut self, prepared: PreparedCommit, receipt: AtomicCommitReceipt, intent: crate::SelectionIntent) -> Result<CommitOutcome, CommitError>` 与直接提交共用 `finish_commit_gated` 的最终结算。

- [ ] 加 `segmented_selection_promotes_only_whole` 和 `new_ai_entry_needs_later_votes`，用真实读音构造合成词。阈值 4 分段末段空格断言 `assert_eq!(next[0], whole); assert!(part_votes.is_empty());`。AI 首次、再选一次、两次断言 `assert_eq!(ranks, [1,1,0]);`。覆盖 0、1、撤销前段、自动切词、跨字段、已存在同文、关闭学习、关 AI 重开、超界和表满。
- [ ] 执行 `test -p learning --test personal_expression_candidates` 和 `test -p ffi --lib selection_intent_tests`，记录错误局部票或缺少收录。
- [ ] 从仍有效的手选边界构造唯一完整目标。真实分段优先，普通目标原位，AI 新词只入列。按验证通过的规范读音保存首次次序，按需取后页，删除与首次顺序冲突的动态重排。无可靠读音不建立绑定。
- [ ] 复跑并执行 `test -p engine --test learning`，核对首选、局部票、保存和重开。
- [ ] 按路径提交 `fix: 区分整组造词与首次 AI 收录` 并独立复核。

### Task 4  固定 AI 投影和选择身份

**Files**  修改 `ffi/src/host/l2.rs`、`ffi/src/host/l2/tests/{selection_preference,selection_intent_tests}.rs` 和引用同一投影的宿主显示代码。修订 `docs/superpowers/specs/2026-12-29-dictionary-accuracy-design.md` 的补查展示条款。

**Interfaces**  `publish_l2_result(&mut self, result: L2Result) -> Result<(), LxStatus>` 消费已校验结果，`promoted_l2(&self, expected_generation: u64) -> Result<PromotedL2View, LxStatus>` 保持已发布身份顺序，使用任务 3 的提交路径。

- [ ] 加 `late_ai_preserves_numbered_targets`，满页、空槽、同文、无 L1、已导航、主动补查、乱序与过期逐一断言 `assert_eq!(numbered_after, numbered_before); assert_eq!(space_after, space_before);`。核对新词可显式点选且原位星标不重复。
- [ ] 运行 `test -p ffi --lib selection_preference`，先确认旧投影能换首。
- [ ] 收敛投影到原位星标和不挤占编号的补充槽，满页经显式补查访问。保留本地两次校验、调度、时限和身份防陈旧保护，删除自动换首分支和过时文案。
- [ ] 重跑并执行 `test -p ffi --lib l2`，核对选择目标、超时回退、同代重试和安全输入。
- [ ] 按路径提交 `fix: 保持异步建议到达前后的选择身份` 并独立复核。

### Task 5  写入核验与共享调用边界

**Files**（2027-01-01 修订）修改 `engine/src/engine.rs`、`engine/src/engine/{deferred,learning,wubi}.rs`、`ffi/src/{lib,host,ai_abi,ai_host/exports}.rs`、`ffi/src/host/{selection_intent,l2_promotion}.rs`、`ffi/cbindgen.toml`、`ffi/include/{lingxi_track_a,lingxi_track_b_ai}.h`、`ffi/tests/{selection_intent.rs,headers.c}` 和 `ffi/src/host/{l2,selection}/tests/selection_intent_tests.rs`。沿用 `engine/src/engine/preview.rs` 的原子回执与 `ffi/src/host/l2.rs` 的候选身份核验，新增导出时同步头文件生成源与 ABI 检查。

**Interfaces**  沿用 `lx_host_process_with_selection_intent` 的签名和旧同步语义。为宿主提供显式延后学习的调用与一次结算，若现有接口无法覆盖，补 `lx_host_finish_selection(host: *mut LxHost, token: u64, accepted: u32) -> LxStatus`，token 非零、结果仅限 0/1，按主机及代次核验。

- [ ] 加 `only_verified_write_learns_once`，核对生成文本后、拒绝后、重试成功后、再确认后的 `assert_eq!(vote_counts, [0,0,1,1]);`，另测过期、换焦点、同文两次第二次被拒、隐私、清除和旧 ABI。
- [ ] 执行 `test -p ffi --test selection_intent`，确认写入前已学习的差异或缺失接口。
- [ ] 合并普通、分段和 L2 的待确认结果。失败丢弃全部可学习变更，成功按任务 3 结算一次。保留直接调用兼容性，不能把旧返回文本作为宿主证明。
- [ ] 重跑并执行 `test -p ffi --lib`，检查代次、令牌、无效枚举和 ABI。
- [ ] 按路径提交 `fix: 在宿主确认后结算学习` 并独立复核。

### Task 6  宿主落字与配置

**Files**  `apple/macos/Sources/InputController/{CommitPipeline,OwnCommitReceipt,InputController}.swift`、`apple/macos/Sources/HostSupport/LingxiConfiguration.swift`、`apple/ios/LingxiKeyboard/KeyboardSession.swift`、`apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`、`platform-only/windows/{src/ffi_host,src/types,tsf/src/runtime}.rs`、`platform-only/android/app/src/main/java/dev/lingxi/android/AndroidInputConnectionAdapter.kt`、`platform-only/linux/fcitx5/src/engine.cpp`、`nsh/desktop/Preferences.tsx` 及其现有桥接和测试。

**Interfaces**  任务 5 的同一提交身份与确认结果。复用 `OwnCommitReceipt.verify(text:postInsertSelection:readback:)`，绑定预期位置。沿用 `lx_host_set_selection_threshold`。

- [ ] 在 `apple/macos/Tests/TrackBTests/CommitPipelineTests.swift`、`apple/ios/Tests/LingxiKeyboardTests/KeyboardSessionTests.swift` 加 `testRepeatedTextRejectedAtUnchangedCursor`，断言 `XCTAssertNil(secondReceipt)`。在各端配置测试及 `nsh/desktop/Preferences.test.tsx` 核对缺失、非法、重置为 2，合法 0–4 重启不变。
- [ ] 在隔离目录设置 Swift 缓存后分别运行 `swift test --package-path apple/macos --scratch-path "$PWD/target/ranking/mac" --filter CommitPipelineTests`、`swift test --package-path apple/ios --scratch-path "$PWD/target/ranking/ios" --filter KeyboardSessionTests` 和 `test -p ffi --test selection_intent`，保留执行数与受环境限制的项目，禁止把未运行计入通过。
- [ ] 逐端迁移确认，回读关联目标、选区与格式化文本。TSF 看实际编辑结果，Android 校验连接，fcitx5 无证据不学习。核对预编辑、点击、空格、翻页与同一编号。未提供设置的端沿用共享默认。
- [ ] 在获准的隔离客户端真实输入、选词、翻页、重复上屏并回读，保存无个人内容证据。重跑平台套件和配置测试，分端列出能力和限制。
- [ ] 分平台按路径提交 `fix: 对齐宿主写入与调频设置` 并独立复核。

### Task 7  正式回放与交付

**Files**  新建 `apple/Scripts/check-candidate-ranking.sh`、`docs/eval/2027-01-01-candidate-ranking.md`。扩展 `ffi/tests/dictionary_accuracy.rs`，校对 `FEATURE_LOCATOR.md`、`docs/reference/FEATURE_LOCATOR.md` 和所链接参考文档。

**Interfaces**  脚本从任务树根读取 `LINGXI_ACCURACY_DICT`，调用上述专项、`archived_dictionary_replay`、`explicit_full_reading_survives_reopen_across_schemes` 和 `installed_dictionary_latency`。失败或零执行返回非零。

- [ ] 加 `replay_all_schemes_stable`，核对基础与基础加扩展、全拼与七双拼、100 次同进程和三进程，断言 `assert_eq!(unexpected_changes, 0); assert_eq!(wrong_commits, 0);`。覆盖混输、纠错、表情、英文、辅助码、五笔和多切分。
- [ ] 在合成异常结果中验证脚本拒绝零执行与遗漏页。
- [ ] 运行 `bash apple/Scripts/check-candidate-ranking.sh`，用相同预热和采样复测按键 P95 ≤ 5 ms、引擎 P99 ≤ 5 ms、可见 P95 ≤ 20 ms。记录冷暖启动、内存、存储和行数差异，分别标识未测和未通过。
- [ ] 经守护脚本运行 `cargo fmt --all -- --check`、`cargo clippy --locked --offline --workspace --all-targets --all-features -- -D warnings`、`cargo test --workspace --locked --offline` 及仓库策略、头文件、平台检查。对照旧测试保护、原始 104 组和 93 项基线，离线刷新图谱并核实符号。
- [ ] 更新两个索引、规范、reference 与评测，记录决策、备选、回退、证据及缺口，清理本轮临时文件。按路径提交 `test: 固化候选稳定性回放与证据`，复核整个分支。
