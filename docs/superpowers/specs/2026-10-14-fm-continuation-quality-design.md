# Apple Foundation Models Continuation 质量补充设计

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：独立 Continuation/续写质量路径不再作为候选区行为依据；27/30 等旧验收阈值不得直接用于新的联想区。任何复用必须按 1018 spec §6.4、§9 重审：联想显示在候选区上方、最多 3 条、只有 Tab 接受第一条、无上下文不发送 Association 任务。
> - **继续有效**：Provider 输出清洁、严格解析、质量指标与失败回退经验中与 1018 spec 一致的部分。
> - 本文历史身份与修订记录保留；不得按旧 Continuation 产品目标继续实施。

- 日期：2026-10-14。
- 状态：用户已批准完整设计与实施计划；进入隔离 worktree 实施。范围和合成评测原始回答暂存例外已获同意；native 测量尚未授权。
- 关联设计：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`、`docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`。
- 设计与计划批准不等于 native 调用或合入 main 已获批准；先完成 mock/静态验证，再单独申请 native 测量授权。

## 1. 意图、证据与假设

目标是诊断并改善 macOS native Apple Foundation Models Continuation 子门，使冻结 30 例达到至少 27/30，同时保持 Continuation 独立于 L1 候选列表；不把一次失败误写成根因结论。

目前找到的历史 native 证据是临时日志 `lingxi-native-fm-quality.log`（原始文件未跟踪，不保证长期可用）：2026-10-14 08:08:18–08:08:30，`XCTAssertGreaterThanOrEqual failed: ("1") is less than ("27")`。日志没有 argv、构建 OS 身份或逐例回答，只能证明历史一次运行有 1 个 pass，不能证明 29 例共享某一根因。案例文件当前 30 例、阈值 27、全部单字 `expected_top1` anchor；字节 SHA 为 `3d323704d60c08e74b8f25c7768926d1aa94cb3f1d097db1a5b80df85cd0eeea`，canonical SHA 为 `2a8786530a2fc1081fe133ec766c069197ffab2535e157d1327e54e5730b91e9`。假设是先排除身份、输入契约、解析、可用性和 prompt/SDK 配置问题，再讨论模型行为；不据案例表面特征推断因果。

## 2. 目标、非目标与 anti-goals

**目标**：建立可重复的 native 质量诊断身份；用一个通用、短而明确的 Continuation prompt 做受控对照；仅在有证据时验证 SDK 能力并调整生成设置；保留逐例可审计的本地诊断，但让 tracked 报告不含用户文本或 native 原始回答。冻结案例到 Provider 请求的映射也是验收契约的一部分：不得通过替换 anchor、补充上下文或改变请求构造来变相换题；若发现映射与既有契约不一致，先报告阻塞并另立修订，不得继续声称原门通过。

**非目标**：后续修复不做 TIS 切换、四应用 IMK、完整 Track B/cohort 验收、L1 候选生成或排序重定义，不新增依赖或改变生产公共 API。本设计阶段仅撰写文档；完整设计批准后才写实施计划，计划批准后才在隔离 worktree 按 TDD 修改诊断测试及 Swift prompt/backend。

**反目标**：禁止云端或其他模型后备、自动 retry/多次择优、按冻结题硬编码、向模型传 `topic_any` 或 case 答案、截断/猜测剥离以制造通过。生成文本永不进入 L1 候选列表。现有 §9 的结构预算仍是每 cohort 一个 rank、一个 continuation、一个本地 FM task；本 Provider-only 隔离 runner 每例一次串行调用，只测 Provider 质量，不替代 cohort 预算验证。

## 3. 约束与判定

沿用 `apple/macos/Sources/AIProvider/AIProviderPrompt.swift` 的 UTF-8 ≤4096 suffix 与严格非空解析；沿用 `apple/macos/Sources/AIProvider/AppleFoundationModelsProvider.swift` 的本地-only、single-flight、失败即 fallback 语义。Swift native 门保持 `fallbacks == 0` 且 pass ≥27/30；Python 续写子门允许 3 个 fallback 的既有标准不改。本专项采用 Swift 更严格的 fallback 门，是专项验收，不重定义完整 Track B 门。

诊断谓词独立记录并可 multi-label，不改变原有 pass/fail 逻辑：空输出、解析拒绝、重复已提交前缀、超长/非法内容、主题判定失败、backend failure、unavailable、busy、cancelled、timeout 分开统计；同一例可有多个诊断标签。测试可用 backend 装饰器或测试隔离捕获，不把观察字段扩进生产 API，也不把原始回答写入 tracked 报告。

## 4. 证据、身份与隐私

首测前固定：案例文件两种 SHA、代码 commit、测试 target/命令、完整 OS/build 身份、SDK/FoundationModels 可用性、prompt/schema revision、生成设置、语言/区域与模型 availability。Apple 未公开精确模型 ID 时记录 `unknown`，不得造值。每轮标明配置版本、时间窗、设备身份的去机器化引用及 runner 模式；无法获得的字段显式 `unknown`。

**原始回答暂存例外（用户已批准）**：原创固定件与非敏感 prompt/config 可 tracked；本次隔离 native 评测允许仅保存 FM 原始回答到本地未跟踪 artifact，用于失败归因，验收后清理。该例外不允许保存输入文本：输入只以固定件 ID、案例文件 SHA 和请求身份引用；不扩展到真实用户输入、生产日志或其他评测。tracked 报告只能汇总 cases/pass/fail/fallback、版本、摘要、独立诊断统计、SHA 与去机器化引用，严格不含用户文本、案例答案回显、native 原始回答、临时机器路径或真实用户输入。2026-10-14 修订：本条补充 `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md` §11 G4 的“不保存输入内容”，不解除该禁令；只为本专项合成固定件的模型回答暂存提供上述限定例外。若回答重复输入，不增加独立输入字段或 prompt 回显，仍作为回答受同一例外约束。真实平台 G4、真实用户输入和生产日志的原约束完全不变。该策略服从既有契约 spec §10 的“计数、版本和路径”边界，并把“路径”收窄为去机器化引用。

## 5. 数据集与诊断契约

冻结集 `core/tools/experiments/track_b_cases.json` 仅用于一次原配置基线诊断和最终锁定后的验收，不作为候选配置的调参集；请求映射固定为 `apple/macos/Tests/TrackBTests/ContinuationQualityTests.swift` 中的 `ContinuationQuality.request`。另建与冻结集来源独立的原创开发集：不携带冻结 case 答案，不向 prompt 传 `topic_any`；覆盖不同上下文、单字 anchor、词中补全、可合理续写与应拒答/空结果边界。开发集长度、覆盖矩阵、选择指标和通过线由 builder 在首测前锁定并写入配置，这是主 agent 提出的设计裁量，已随完整设计获批。

诊断 runner 每例恰一次 native Provider 调用、serial、无 retry、无择优；输入通过固定件 ID/SHA 和请求身份引用，不落盘输入文本；仅按上述例外保存 FM 原始回答与结构化诊断到本地未跟踪 artifact，供本机复核，tracked 只输出聚合。验收完成后清理原始回答 artifact。单例失败保留，不修补该例、不改变 frame/deadline/scheduler/request budget。历史已读冻结案例造成的污染风险须披露；结果只代表固定集与本机版本，不声称泛化。

## 6. Prompt 与 SDK 受控实验

**基线流程（随完整设计获批）**：在冻结集原请求映射上跑一轮 current baseline（30 次），只恢复身份和多标签诊断，报告其失败类别但不据逐例答案定向修补。再在独立开发集对同一原配置跑一轮 baseline，后续候选选择只使用开发集反馈。历史和新基线的差异如实记录，不覆写 1/30。

候选配置最多三个通用 prompt/backend 配置版本（包括 SDK 设置变体），每个版本在开发集全量运行一轮、每例一次。预先冻结选择指标、停止线和并列处理；不依据冻结集输出进行词表定向修改。当前实现将上文与 anchor 分栏展示，只说“简短”，没有数值长度目标；单字 anchor 的词中补全和超长输出是待证实假设。

推荐首先把同一请求已有的 context 与 `expected_commit` 连续呈现为已输入前缀，明确 anchor 可停在词中，输出从最后一个已输入字符之后开始；不增加上下文、不替换 anchor。与保留分栏但强化边界说明的通用方案在开发集对照。可提出统一短输出目标及少量原创开发示例，目标值与确切措辞在计划中预登记，不能将每例 `max_chars`、`topic_any`、case ID 或答案喂给生产 prompt。保留严格解析，不靠回答修补达标。连续前缀更容易表达补词位置，但弱化 context/anchor 的显式区分；通用短输出限制可能牺牲长续写，因此必须在开发集验证而非宣称必然改善。

若诊断显示接口/能力差异，再做受控 SDK 核验：记录可观察的 SDK/API 能力、配置合法性与行为差异；只调整通用生成设置，并以同一开发集和同一单次调用约束复测。不得以 SDK 猜测替代证据，不把未公开模型版本写成事实。prompt 与设置改动必须形成 revision，配置锁定后才进入冻结验收。

## 7. 最终验收、停止条件与权限

**稳定性验收（随完整设计获批）**：最终配置锁定后，冻结集连续运行 3 轮；每轮 30 例、每例一次，必须同时满足 pass ≥27/30 与 fallback=0。不得挑最佳轮、取平均或按 case 合并；任一轮失败即本次 final 验收失败，不据此反复调冻结题。验收结果仍不承诺必达标：保留聚合报告（成功或失败均在本次验收结束后清理原始回答），保持生产 AI 默认关闭，并记录已排除与未排除的假设。授权不足、模型不可用或关键构建身份无法核实则停止并报告 blocker；模型能力不足时不无限追加候选/重跑。三轮要求是本专项额外稳定性检查，不改既有单轮 27/30 门。mock/普通单测必须做相关诊断分类、共享判定向量、请求映射冻结、prompt/严格解析及 Provider slot/取消行为回归，但不纳入本专项的完整 host/rank/IMK 或实时 deadline 证明。

**执行授权边界（随完整设计获批）**：native 测量须后续单独授权，并以显式 `LINGXI_NATIVE_FM_QUALITY=1` opt-in；未授权时只能运行 mock/静态契约检查。实施前须审批本补充设计及其计划；之后任何契约变更先修 spec。

## 8. 待 builder 处理的细节

builder 需在实施计划中、首测前冻结：开发集来源与规模、覆盖矩阵和指标；诊断字段 schema、backend 装饰器/隔离捕获方式；OS/build/SDK 能力采集格式；原始 artifact 的本地访问权限和清理机制（成功或失败后均清理）；prompt/backend 配置版本命名；聚合报告脱敏与去机器化规则。最多三候选配置及一次最终验收的边界不由 builder 放宽；停止后要继续实验须另行说明证据和新增范围。上述细节不是用户已批准的最终实施契约。

## 9. 交付与不得声称

交付补充设计、后续审批的实施计划、相关 Swift 诊断/prompt/backend 改动及回归测试、非文本聚合基线和三轮最终报告，报告分别给出 pass/fail/fallback 与各失败标签，不把诊断多标签数误算成案例总数。隔离 Provider 测试绕过真实 L1/rank/Scheduler/IMK，因此即使达到三轮 27/30，也只可声称该设备/OS/配置的冻结 Continuation 子门通过；不证明实时 deadline、候选重排、内存/host p99、端到端 Track B、输入源切换或四应用手工验收。未实际运行的测试不得写为通过。
