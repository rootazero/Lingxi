# Productive Short Phrase L2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 L2 在 L1 缺失自然短表达时优先补对，而非凑同音词或无依据扩写；L1 已有目标时正确去重，不抢重复展示。

**Architecture:** 仅修改现有 L2 prompt 的自然度／置信与固定表达边界，不改 Provider schema、本地读音证明、排序、槽位或发送门。复用既有 general_expression 固定件、生产解码与最终投影评测，新增独立短表达 revision；离线合同测试与经另外授权的真实模型对照分开验收。

**Tech Stack:** 现有 Swift CloudAI / TrackB 测试与 Python general_expression evaluator；Swift Testing 用于新增 codec 单测；不新增依赖。

**Spec:** `docs/superpowers/specs/2026-11-08-productive-short-phrase-candidates-design.md`（2026-11-08 用户已批准）。L1 见同目录 `2026-11-08-productive-short-phrase-l1.md`；两份计划共用其隔离 worktree、Cargo wrapper、提交与真实资源授权约定。

## Global Constraints

- “exact 可以是自然常用的组词短语，不限于完整词典条目”；“拿不准时允许少给或返回空”。不为凑满槽位输出稀少同音词或机械拼接。
- 不把六个现场答案或“已／未／正”规则列表放进产品 prompt；错误 L1 不是正确汉字的事实证据。
- `l1_preview` 已有目标不重复提议；L1 命中后的合法去重不算 L2 召回失败。
- 保留 exact／correction／expression_completion 类型、顺序、读音／跨度证明、时机门、现有音节阈值和真正固定表达补全。
- 不改变 `decision`、L2.B、Provider 协议、generation、槽位、隐私／授权／endpoint、缓存策略或发送字段；不增加“未知 bigram 拒绝”等假语义门禁。
- 继承 11-01／11-02 原冻结集和负例，不用旧 heldout 调参；新增短表达单独 revision，不能用新 manifest 覆盖历史基线身份。
- 自然 exact 缺失子集两槽召回高于基线；生硬同音拼接／无证据扩写率不高于基线；不能靠全空响应换取低噪声。
- 沿用总体两槽有效召回 ≥85%、各既有类别 ≥70%、表达补全两槽召回 ≥70%、代码可检测边界负例零违规。
- 同一模型、参数、发送门下每输入重复三次；每轮新进程或明确隔离缓存，记录请求身份；合成响应不等于真实模型质量证据。
- 真实请求只用合成／公版固定件，必须另行确认费用和发送行为并具备合法 consent；不读取、输出或搬运凭据，不读真实学习历史。
- 不修改 L3／L4、用户配置、已安装 IME，不自动提交、合并、安装或请求云端；代码覆盖率至少 80%。

## Review Focus

1. 目标已在 L1，模型“不再输出它”被误记为失败：Task 1／3 分开记录 target-present 与 target-missing 分母及最终去重。
2. 允许空响应导致“噪声下降”掩盖召回流失：Task 1／4 以同一冻结输入同时核对自然 exact 召回、噪声、空返回率。
3. 旧缓存回答或旧 prompt hash 被当成新模型结果：Task 1／4 记录完整 prompt 源 hash、数据集身份、请求身份与隔离运行，不修改生产缓存。
4. 修短语时撤销真固定表达或越过读音／generation 门：Task 2／3 保留既有补全、partial prefix、stale、导航和负例回归。
5. dataset override 改变历史评估分母或把合成响应当模型准确率：Task 1／4 保持历史默认、严格 matrix／hash，并拒绝 synthetic 结果充当 release quality。

---

## 文件结构与顺序

- 新固定件：`core/tools/experiments/general_expression/productive_short_20261108/{manifest,dev,heldout,negative}.json`，既有 schema；不修改旧三份数据或旧 manifest。
- 复用评估入口：`core/tools/experiments/general_expression/{evaluate.py,test_evaluate.py}` 和 `apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift`，只增加数据集选择／短表达指标所需连接；不另造质量框架。
- prompt：只改 `apple/macos/Sources/CloudAI/CloudCodec.swift` 中 encodeL2 的指令文本；新增或扩展 `Tests/CloudAITests/GeneralExpressionCodecTests.swift`／`CloudCodecTests.swift`。
- 离线集成：`apple/macos/Tests/TrackBTests/GeneralExpressionProductivePhraseTests.swift`；需要共享 runner 时提取已有数据集选择及回放入口到测试侧 `GeneralExpressionFixtureSelection.swift`，不重构整套 Provider。
- 报告：`docs/eval/2026-11-08-productive-short-phrase-l2.md`；合成／公版模型响应与语义标注存隔离实验目录，不放用户输入或凭据。

Task 1 可在 L1 正式数据阻塞时独立完成；真正缺失目标的端到端回放使用固定旧 L1 快照。整体验收按 L1 计划的当前基线→搜索→数据→组合→本计划 prompt 顺序归因，不把 L2 命中计为 L1 通过。

**测试命令约定：** 从 worktree 根运行 Python；Swift 使用 `swift test --package-path apple/macos --scratch-path /tmp/lingxi-productive-swift-<run-id> ...`。执行前用独立 `/tmp/lingxi-task9/<run-id>/home` 作为 `CFFIXED_USER_HOME`，明确 unset 所有配置 Provider／recorder 的 live opt-in，保留 replay 选项；不用真实 HOME 的 config／consent。`<run-id>` 在执行记录中替换为本次唯一值，不复用他人目录。Swift 链接前需要 Rust 时走 L1 计划 Cargo wrapper；无法满足平台／依赖条件则 BLOCKED，不安装依赖或绕过 gate。

### Task 1: 独立短表达固定件与质量分母

**Files:** Create `core/tools/experiments/general_expression/productive_short_20261108/*.json`、`apple/macos/Tests/TrackBTests/GeneralExpressionFixtureSelection.swift`；Modify `core/tools/experiments/general_expression/{evaluate.py,test_evaluate.py}`、`apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift`、`GeneralExpressionFixtureTests.swift`。

**Interfaces:** 测试侧 `enum GeneralExpressionDataset` 仅允许 `.legacy`、`.productiveShort20261108`；`static func load(environment: [String: String]) throws -> GeneralExpressionDataset` 读取 `LINGXI_EXPRESSION_DATASET`，缺失默认 legacy，未知值报错，不接受任意文件路径；`var fixtureRoot: URL` 与 `var repositoryRoot: URL` 独立，避免新增子目录破坏 prompt 源路径。Python `evaluate(records: list[dict], manifest: dict, record_schema: str = "current-v2", *, fixture_root: Path | None = None) -> dict` 与 CLI `--fixtures PATH` 使用同一冻结根，默认行为不变。新增纯函数 `evaluate_short_semantics(records: list[dict], cases: list[dict], labels: list[dict], snapshots: dict[str, bool]) -> dict`；CLI 增加 `--semantic-labels`、`--baseline-semantic-labels`、`--l1-snapshots`，分别读取两个 prompt 变体的盲评标签和冻结的 case→L1目标是否存在映射。映射放实验 sidecar／metadata，不给严格的 `RECORD_FIELDS` 或 `CASE_FIELDS` 添加字段。

- [ ] **Step 1 — 写 RED：** `test_explicit_fixture_root_preserves_legacy_default`、`test_productive_split_and_hash_are_frozen` 断言旧默认统计／hash 不变、新 dev／heldout 各≥20、主要动词和表达族隔离、negative≥20，六个现场词不计泛化。`test_duplicate_in_l1_is_not_missing_target_failure` 使用相同真实记录分别断言 target-present 与 target-missing 分母，不靠删除样本造绿。Swift `testUnknownDatasetFailsClosed` 断言未知名字报错，prompt 源始终来自 repositoryRoot。
- [ ] **Step 2 — 跑 RED：** `python3 -m pytest core/tools/experiments/general_expression/test_evaluate.py -q` 和隔离 Swift `--filter GeneralExpressionFixtureTests`；预期新增数据集／参数尚不存在导致 FAIL。pytest 不可用则记录阻塞，不自动安装。
- [ ] **Step 3 — 最小连接：** 使用已有 schema、case 验证、阶段记录和 `load_fixtures`，补充根目录参数而非复制 evaluator。新 revision 按 Task 1 Interfaces 的枚举选择，历史默认及 manifest 不变；新清单记录自己的 fixture hashes／当前 baseline prompt hash、与六探针的分离和 baseline L1 snapshot 身份。metadata 添加 dataset identity／快照 sidecar 身份，case→target-presence 从 sidecar 读取；`expected_runs` 仍严格约束输入×阶段×三次重复矩阵，漏结果不能 PASS。修正旧 `testFrozenManifestAndPromptBaselineIdentity` 的锚点：保留原 manifest 与 `32b5932bd21d8e8c3765de34cd2f7692bad288f5` 历史断言，但用本次冻结基线 `c97073fab3fad2fe3e60239accb8441ba5bc3b37` 的 git bytes 验证 manifest 的 `prompt_sources`，不再要求后续工作树 prompt 等于旧 hash；当前工作树 prompt 的身份由实际 run metadata 单独记录并测试。必须先写“合法新 prompt 不篡改旧基线”的失败测试，不能删掉基线可追溯断言。
- [ ] **Step 4 — 冻结语义口径并 GREEN：** 新集逐项 accepted_texts 是自然 exact 目标；扩写仅在独立固定表达对照中算合法。预先冻结人工盲评 rubric：“生硬同音拼接／无证据扩写／自然合法／不确定”，不要把所有非 accepted_texts 自动判为不自然。后续每个 prompt 变体分别隔离输出 `semantic-labels.json`，记录 case_id、repetition、stage、candidate_text、label，标注界面不显示 prompt 变体；至少标注 proposal 与 published 两阶段。不确定项单列，不能强算噪声改善。噪声率按同一冻结输入的每次请求是否出现噪声计算，另报候选级比例，不能用少返回改变分母。evaluator 分别读取 `--semantic-labels PATH` 和 `--baseline-semantic-labels PATH`，`test_short_metrics_cannot_pass_by_returning_empty` 同时断言召回严格改善和噪声不增，缺任一侧标注则真实短表达语义门 NOT EVALUATED。上述测试应 PASS。
- [ ] **Step 5 — 检查点：** 冻结新数据集和 rubric 后才改 prompt；额外授权后提交 `test: freeze independent short phrase L2 quality cases`。

### Task 2: 自然 exact 优先的泛化 prompt

**Files:** Modify `apple/macos/Sources/CloudAI/CloudCodec.swift:219-295`、`apple/macos/Tests/CloudAITests/CloudCodecTests.swift`、`GeneralExpressionCodecTests.swift`。

**Interfaces:** 保持 `CloudL2Codec.encodeL2(_ request: AIL2Request, configuration: CloudL2Configuration) throws -> Data`、`decodeL2(_ data: Data, request: AIL2Request) throws -> L2RawResponse` 原签名和 JSON 字段；只改 system 指令及相关文本断言。

- [ ] **Step 1 — 写 RED：** 新增 Swift Testing `@Test func promptPrioritizesNaturalPhrasesWithoutForcedFilling()`，从真实 encodeL2 body 提取 system prompt，断言包含“自然短语”“没有足够把握时可以少给或返回空”，不再包含“尽量多给，常用词、同音词、少见词都可以”；不含六个现场答案。保留原 `l2PromptKeepsFixedCompletionGenericAndAnswerFree`，断言仍描述真正固定表达，不含具体补全答案；请求 key 集合与阈值字段输出保持原值。
- [ ] **Step 2 — 跑 RED：** 隔离 `swift test ... --filter CloudAITests`；预期新 prompt 内容断言失败，现有 codec／proof 测试仍通过。
- [ ] **Step 3 — 改指令，不改协议：** exact 明确“可以是未作为整词收录的自然短语，按语境支持与自然度排序，不为凑数给生硬同音拼接；没有足够把握时可以少给或返回空；`l1_preview` 已有的不重复”。说明 L1 可能有同音错误，不能把其字面汉字作为事实。固定表达部分保持满足条件且有明确固定表达依据时应补全；普通短表达不强行扩写。维持 exact→correction→expression_completion、max 8、selected_prefix 范围、`decision` 固定 none 和现有阈值／timing 规则。
- [ ] **Step 4 — 跑 GREEN：** CloudAITests、GeneralExpressionCodecTests、CloudCodecValidationTests、CloudDecisionCodecTests 全通过；将完整 CloudCodec.swift SHA-256 和实际请求 system hash 写入新报告，不更新历史 manifest hash。现有“3 音节代码／旧文档或 evaluator 4 音节”的差异只记录，不在本任务改阈值。
- [ ] **Step 5 — 检查点：** 无真实请求，仅验证指令／协议合同；额外授权后提交 `fix: prioritize natural short expressions in L2 proposals`。

### Task 3: 生产解码到最终槽位的离线回放

**Files:** Create `apple/macos/Tests/TrackBTests/GeneralExpressionProductivePhraseTests.swift`；Modify 测试侧 `GeneralExpressionFixtureSelection.swift` 与现有回放入口的最小可见性；必要 Rust 回归落在 `core/crates/engine/tests/correction_selection.rs`，不修改生产 gate。

**Interfaces:** 复用现有 synthetic closed URLProtocol／生产 CloudL2Codec／Engine 读音证明／CandidatePresentation 最终投影；提取的测试入口 `runProductiveReplay(dataset: GeneralExpressionDataset, l1ContainsTarget: Bool, replacementSlots: Int) async throws` 只用于测试，输出已有 proposal／decoded／proved／published／learned／reloaded 阶段。正式语义质量仍只属于 Task 4。

- [ ] **Step 1 — 写 RED：** `testMissingNaturalExactSurvivesToTwoSlots`、`testPresentL1TargetIsDeduplicatedWithoutL1Mutation`、`testEmptyResponseDoesNotFabricateCandidate`、`testFixedCompletionAndStaleResultKeepTheirBoundaries`。给定固定合成响应，在 1／2 替换槽、无上下文／获准上下文、已选前缀、过期 generation／导航冻结下断言最终可选文本和 L1 原顺序；合法 exact 可未作为整词收录，错音／超跨度不可通过。
- [ ] **Step 2 — 跑 RED：** 隔离 Swift `--filter GeneralExpressionProductivePhraseTests`；预期新回放入口未接入导致 FAIL。不通过向 live Provider 取答案来准备离线固定件。
- [ ] **Step 3 — 连接测试：** 从旧 L1 快照构造缺失场景，从 L1 修复输出或合成同等快照构造已存在场景，模型得到的 request 不包含期望答案注入。保持现有本地语音／key proof，只有真正 fixed-expression 走 expression_completion，exact 不假冒 correction。主动选择后正常 commit／learn／reload，保留静态 owner；没有有效响应时正常 L1，不强填空槽。
- [ ] **Step 4 — 跑 GREEN 与旧门：** 新回放、既有 `GeneralExpressionFixtureTests`、`GeneralExpressionL1ControlTests` 的离线契约、codec／TrackB 相关冻结 replay 均通过；显式 `LINGXI_EXPRESSION_REPLAY=1`，仍不设置任何 live opt-in。Python evaluator 测试保持历史分类／negative 零违规；记录“synthetic fixture proposals=true”，不能写模型准确率改善。某些 configured control 需要真实 Provider 时只记录 SKIP，留给 Task 4，不误标为离线通过。
- [ ] **Step 5 — 检查点：** 记录每阶段损失而非只看 Provider 返回；额外授权后提交 `test: verify short phrase L2 publication and dedup boundaries`。

### Task 4: 经授权的真实质量对照、完整回归与审查

**Files:** Create `docs/eval/2026-11-08-productive-short-phrase-l2.md`；Modify `docs/superpowers/specs/2026-11-01-general-expression-learning-design.md`、`2026-11-02-expression-completion-design.md` 的质量条款；必要审查修复仅限 Task 1–3 文件。

**Interfaces:** 消费 Task 1 冻结集／rubric、Task 2 两个 prompt 身份、Task 3 同一最终投影；真实运行使用已有 `GeneralExpressionQualityTests.testConfiguredProviderQuality`／生产 gate。只通过原 consent／endpoint／safe-input 路径运行，不引入读取用户 key 的脚本。

- [ ] **Step 1 — 发送前明确授权：** 列出目的 origin、用途、现有 fieldScope、公开固定件范围、模型／temperature／max_tokens、实际输入数×3×两版 prompt 的请求上限及估算费用，请用户明确允许。配置由用户在原 UI／既有授权流程准备；助手不打印、不转存凭据。未获授权则 Task 4 真实模型部分 BLOCKED，其余离线交付可完成，不能声称真实准确率提高。
- [ ] **Step 2 — 旧／新真实运行：** clean 源及构建身份门同 L1 计划。使用原 prompt 与新 prompt、同一模型参数／发送门、同一旧 L1 缺失快照分别三次，新进程隔离缓存，保存安全请求身份与 prompt hash。先 dev 验证，再跑新 heldout；历史冻结全类别与固定表达集仅回归，不用于调整。若回看 heldout 后改 prompt，原结果作废为开发证据，必须另建未见 revision，不覆盖历史集。
- [ ] **Step 3 — 检验真实语义门：** 用 `python3 core/tools/experiments/general_expression/evaluate.py <records.jsonl> --fixtures <dataset-root> --baseline <baseline.jsonl> --semantic-labels <labels.json> --baseline-semantic-labels <baseline-labels.json> --l1-snapshots <snapshots.json> --output <report.json>` 对照（执行时替换为隔离输出实际路径）。对新缺失子集断言自然 exact 两槽召回严格高于基线、噪声率不增；同时列空返回率、target-present 合法去重、Provider→解码→证明→去重→最终一／二槽损失。label 盲评有不确定项且无法判定门时写 INCONCLUSIVE，不猜。历史全类别另跑原默认 evaluator，核对 ≥85%／各类≥70%／补全≥70%、L1 controls 不增加错误介入、所有确定性负例零违规；两套分母不混合。
- [ ] **Step 4 — 全量与性能：** Python tests、隔离 Swift 相关 CloudAI／TrackB／presentation／学习测试及 `swift test ... --enable-code-coverage`；修改逻辑覆盖率≥80%。用既有 TrackB／导航性能 runner 重测 L2 校验应用 P50／P95／P99，P95≤2 ms；L1 计划四格与最终加 prompt 的结果分别列出，不把网络耗时当按键耗时。工具／模型不可用或 baseline 既有失败单列，不删样本放宽阈值。
- [ ] **Step 5 — 独立审查与规范：** 按选择的执行方式独立 review，发送／外部数据边界由 security-reviewer 核对；重点看字段未扩大、generation／consent／privacy 未松动、测试不读真实 HOME、synthetic 与 real 标记不混淆。按“2026-11-08 修订”更新 11-01／11-02 的自然短语与固定表达边界，不改阈值、类型政策或授权条款；修复 CRITICAL／HIGH 后重跑对应测试。
- [ ] **Step 6 — 交付检查点：** 报告 PASS／FAIL／BLOCKED／INCONCLUSIVE、模型／prompt／fixture／构建身份、指标分母、原始隔离结果位置和未做事项；额外授权后提交 `fix: validate natural short phrase L2 quality`。不默认提交、合并、安装或修改生产配置。

## 计划自审覆盖

设计 §7 → Task 1／2／3；§8.1 的 prompt 身份／分阶段 → Task 1／4；§8.3 所有真实质量门 → Task 4；§8.4 与 §9 的测试／隐私／审批 → Global Constraints 与 Task 3／4。L1 语义和正式资源首屏门由独立 L1 计划拥有；L2 不代替它达标。真实模型语义门被单独标为需后续授权，没有用离线合同偷换。

**执行批准前不开始 Task 1。** 两份计划可分阶段批准，但任何真实模型发送都仍需 Task 4 的明确授权。
