# E 批：真实扫参与最终双方案验收实施计划

> 2026-10-06 修订（单仓库迁移）：当前路径与 crate 名统一为 `core/` workspace 和短名；Rust 命令默认先从仓库根 `cd core`。算法 / API、原始提交与测量身份不变，历史文档文件名保留。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Native 执行：主代理逐项实施，结束时一次独立终审。Steps use checkbox syntax for tracking.

**Goal:** 在当前 s256 词库与最终代码下完成真实扫参、全拼和小鹤全部门槛、140 条错例归类及工程门禁，留下可追溯的结果和未达标项。

**Architecture:** 使用 D 批现有 validate/build/generate/run/scan/summarize 工具。先冻结数据和开发协议，再选择参数；冻结候选配置后才运行最终验收。原始外部数据、学习表、配置和日志位于忽略的 data/e-batch/，公开仓库保存必要复现工具与报告。

**Tech Stack:** Rust workspace、Python 标准库离线实验工具、macOS 独立性能与内存 harness。

**Spec:** [引擎设计](../specs/2026-09-19-core-engine-design.md) §4、§7.3、§8、§11、§13；[D 批实验协议](../specs/2026-09-30-evaluation-reproducibility-design.md) §3–9、§11。总路线位于单仓库根 docs/decisions/2026-09-26-engine-backlog-audit.md。

## Global Constraints

- 起点 b04a108；分支 e-final-acceptance，隔离目录为主检出 data/worktrees/e-final-acceptance，已由现有 data/ 规则忽略。
- Native 方法已选定；每项裁决写本计划 ledger，记录理由和判断有误的代价。
- spec 是唯一真相。新增排序规则、放宽门槛或改变网格协议前先修订设计并取得所需裁决。
- 不新增 Rust 库层系统 API、线程、网络、时钟；离线 Python 工具只使用标准库。遵守现有依赖白名单、单文件 ≤800 行、单函数 ≤50 行等仓库约束。
- 保持历史 hand-200、人工读音、历史产物及收据；不重写历史、不 push、不创建 PR。
- 词库固定 SHA256 e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b。
- 验收集及其派生集不能扫参。历史全量已观察过，分区后的验收集也不能声称从未观察；只证明冻结后未用于本轮选参。
- 开发分区按 SHA256("20260930\n" + 原句) 首8字节大端整数 mod5 == 0；同文本同区，不能换种子。
- 原始行号、完整按键、原句和读音身份必须保留。超长输入按默认48键排除，96键只作独立诊断，不能缩短真实长输入来提升主表。
- 不从旧邻键的小鹤列推断纠错收益；小鹤使用 D 的编码级邻键配方单独生成。
- 每个参数点从空学习目录教学；跨域只读挂载该点表副本。延迟、内存实验串行，测量期间无构建、测试或扫描。
- 新提交须新构建收据；不得用重定位、重写旧 provenance 的办法复用 D 构建。
- F 负责历史清理、公开报告逐组命令索引和远端交付。本轮只补 E 验收必需的记录。

## Review Focus

1. 数据泄漏：历史集、验收派生集、重复文本或跨域重叠不能偷偷进入调参；行数、角色、父链和哈希一致。
2. 读音恢复：外部历史全拼/小鹤按键必须同时往返匹配；不能按原句重新选常用读音掩盖不一致。
3. 选择与验收：所有外扩、无差异、零有效样本和边界未收敛都披露；冻结后不能按验收结果回调参数。
4. 双方案开关：小鹤确实扰动、学习目录确实隔离、冷评没有 learner，百分比差必须有整数分子分母支撑。
5. 性能：最终参数确实传入、容量确实独立满表、计时确实触发建词；内存峰值与 live heap 不混用。

## 已核对的输入

| 输入 | SHA256 | 全量 | 开发 | 验收 |
|---|---|---:|---:|---:|
| 主检出 data/corpus/heldout-wiki.tsv | 1a008fd35aa04d09f5748618e073562f3e36e3e668c2af2270884e222cec1c24 | 19925 | 3912 | 16013 |
| 主检出 data/corpus/heldout-lccc.tsv | df6783be25e3e5126086022d476e7d3e592858b9f62334d9e1665ec96562604b | 19986 | 3993 | 15993 |

维基重复文本105行，LCCC重复文本84行；跨域全量重叠6种文本，固定开发区文本交集为空。默认48键全量排除：维基全拼3464、小鹤638；LCCC全拼1031、小鹤218。任何差异先调查输入身份。

## Task 1：冻结真实开发输入和复现入口

**Files:** 新增 tools/experiments/experiments/evaluation_inputs.py、tools/experiments/tests/test_evaluation_inputs.py；必要时扩展 tools/lx-build/src/keys.rs 及其现有辅助模块/测试；必要的离线入口说明加 tools/experiments/README.md；本地输出 data/e-batch/inputs/。

- [ ] 创建本计划 SDD workspace/ledger，记录主检出输入引用、起点、授权边界和基线检查结果。
- [ ] TDD：测试同文本重复分区、源行映射、读音键对无法唯一恢复时拒绝、人工长读音原样保留；先观察失败再实现。
- [ ] 外部读音仅从旧全拼和小鹤键对恢复音节，使用 Rust 拼音编码验证两列往返；source=legacy-keys。无法恢复的行不猜读音，输出具名阻断清单并解决或按设计变更处理。
- [ ] 将外部全量登记 historical，按固定配方生成完整 development/acceptance 父链和读音文件。学习训练唯一用 LCCC 固定开发3993行，跨域用维基固定开发3912行，不增删开发行。
- [ ] 在执行扫描前补充并冻结真实拼写开发协议：完整 LCCC/wiki 开发句子，abbrev 将每个音节换为其首字母；partial 仅将末音节去掉最后一个字母（单字母音节保持不变并记 unchanged）；fuzzy 使用D已定义的 z/zh、in/ing、n/l；correction 使用D编码级neighbor、seed20260930。均保留完整原句和canonical读音，不按评测结果缩短或挑选句子。
- [ ] 简拼/半音节配方目前没有D生成入口，先将上述协议写入E设计补充，审查其与现有识别语义一致；TDD保证配方、unchanged记录和父角色，再扩展生成能力。小鹤只在适用的fuzzy/correction轴测真实扰动，全拼四轴均测；其他小鹤轴标不适用。
- [ ] D冻结的24条spelling-dev继续作诊断和工具回归，不能作为完整真实扫参的唯一选值依据。新真实目标使用changed子集，unchanged另报；零有效目标拒绝。
- [ ] 在真实开发父集合及最终 hand-200 父集合上分别生成 fuzzy 与 quanpin/xiaohe neighbor；生成记录包含完整行和 canonical 对照。开发派生与验收派生保持父角色。
- [ ] Expected：固定分区行数与上表相同；开发文本交集0；hand人工第181/190行键不变；输出所有输入哈希和暴露情况。运行新模块测试与现有34项实验测试。
- [ ] Commit: feat: prepare real evaluation inputs with frozen lineage。

## Task 2：完成开发集真实扫参与参数冻结

**Files:** 必要扩展 tools/experiments/experiments/scan.py、scan_config.py 和专用模块/测试；本地输出 data/e-batch/scans/、frozen-config.json。

- [ ] 如现有扫描只支持目标集自身 canonical 约束，TDD 增加独立真实 canonical 开发集约束；测试真实干净集下降否决目标收益、两个方案与训练/跨域身份。扩展前按 D §9 明确记录实现契约。
- [ ] 干净约束使用完整 LCCC/wiki 开发集；目标轴用Task1冻结的真实开发派生、目标标签及适用方案。目标按实际整数计数合并开发域，两域单独数字另报，不能将验收扰动拿来选参。
- [ ] 运行 build，专用空目录 data/e-batch/build-scan/；记录提交、锁文件、工具链、环境、词库与二进制SHA。
- [ ] 初始网格：abbrev [-0.69,-1.4,-2.5,-3.5,-4.6,-6.9]；partial [-0.69,-1.5,-3,-4.6,-6.9]；fuzzy [-0.35,-0.69,-1,-1.4,-2,-3,-4.6]；correction [-1.4,-2.3,-3,-4.6,-6.9]。
- [ ] K×μ联合网格：K [8,32,64,200,512]，μ [0.1,0.2,0.3,0.4,0.5]，LCCC开发教学，两方案重开，并挂载该点表评独立维基开发区。
- [ ] 依 D §9 执行有限外扩：负端最多补-9.2/-11.5，近零最优补0诊断；K上端最优补1024/2048；μ不外扩。零有效输入失败，无差异保留默认，边界未收敛如实记。
- [ ] 整数选择顺序：干净字符匹配不降→目标匹配数→整句数→默认距离→数值；跨域下降≤0.4pp。逐点保留日志、收据和学习表哈希。
- [ ] 在开发集复核四轴组合和学习参数组合；不合约束保留默认，不进行额外交互搜索。
- [ ] 写冻结收据：选值、默认值、矩阵SHA、全部约束和理由、冻结时间。此后不再读验收结果选参。
- [ ] Expected：所有初始点与按规则必需的外扩点有成功记录或明确失败；选值可由矩阵整数重新算出。工具测试通过。
- [ ] Commit: feat: record constrained real parameter selection。

## Task 3：最终参数接线与源代码冻结

**Files:** 如果选值变化，按当前设计调整对应默认参数及 spec附录B；性能 CLI 的 crates/cli/src/commands/bench_learning.rs 和独立 memory harness 只补必要参数接线；相关 meaningful regression tests。

- [ ] 默认值不变时记录 no_difference/约束结果，跳过无意义代码修改。选值变化时先按现有设计流程回写spec，TDD证明 CLI评测与Engine/learner使用相同值。
- [ ] bench-learning目前硬编码默认EngineConfig/LearnerConfig。若选值改变，增加与eval一致的配置入口并测试参数解析及实际传播；memory harness亦使用同一冻结参数。
- [ ] Commit最终实现；在干净HEAD以新收据构建 data/e-batch/build-final/。冻结最终配置、实现提交和二进制哈希。
- [ ] Expected：最终评测/性能/harness参数一致；两类构建收据分别对应真实源提交。

## Task 4：六份基线、学习与双方案门槛

**Files:** data/e-batch/acceptance/、data/e-batch/historical/；必要通用汇总辅助及测试；草拟 docs/eval/2026-09-30-final-evaluation.md。

- [ ] 先运行wiki/lccc固定验收分区、hand-200两方案；随后串行运行三个全量×两方案的历史兼容对照。学习关闭且不挂载任何learner。
- [ ] 全拼wiki与新hand-long-60另跑max_keys96诊断；小鹤对应附表也记录。每项分别报告评测/排除分母、完整错例和长度桶。
- [ ] 两方案hand-200各自从空目录教学→重开第二遍；hand表副本只读评各自wiki。记录教学回退、冷/热整数差、跨域≤0.4pp。
- [ ] 两方案分别测fuzzy/neighbor开关×学习开关，含canonical干净输入。学习模式独立目录；模糊规则子集与11规则全开分别记。
- [ ] 老typo/fuzzy历史配方另测作兼容对照，明确小鹤typo旧列无扰动。新配方不能冒充与旧配方同一实验。
- [ ] 门槛1仍列字面「不降」及已知R1一次性例外的核对结果；泛化容差未获授权。与data/plan35/pre/和历史phase4报告逐行比较；出现额外回归如实失败。
- [ ] 门槛2：全拼hand热评至少+3pp，小鹤同样报告；门槛3：≤0.4pp；门槛5旧协议阈值fuzzy+22.79pp、typo+40.25pp；新小鹤扰动额外提供完整收益，不能套用没有历史同配方基线的相对结论。
- [ ] Expected：每个设计门槛均有pass/fail/不适用依据；不以学过句子的高分声称泛化，不因验收失败回调参数。
- [ ] Commit: docs: report frozen dual-scheme quality gates。

## Task 5：当前s256下140条错例与分桶归类

**Files:** docs/eval/2026-09-30-error-analysis.md；完整本地逐条表 data/e-batch/errors/。

- [ ] 从当前六份全量报告各取前20错例，加wiki全拼96键报告前20，共140；按数据行顺序确定，保留集合/方案/键长/行ID及reference/hypothesis。
- [ ] 另对历史原140行做身份可恢复范围的复测，区分「原样本已修复」与「当前前20抽样」。找不到旧身份不得用新样本伪称逐例复测。
- [ ] 逐条检查读音、词库覆盖和候选切分，沿历史七分类：词边界、多音字、同音、长句累积、专名/数字/年代、简拼/半音节、其他。无法证明成因时注明观察/不确定性，不能单靠句长判长句成因。
- [ ] 单列hand181–200多音字块、hand-long60的11–15/16–20字桶、默认48排除及96诊断；保留第190行教学回退，不宣称完全对齐。
- [ ] Expected：140行ID完整、类别合计140，与JSON报告逐行核对；原多音字统计独立，不能由抽样0错误推出专块正确。
- [ ] Commit: docs: reclassify s256 errors and long-input exclusions。

## Task 6：最终代码和配置的性能、内存与补全

**Files:** data/e-batch/performance/；复制并记录来源的C内存harness；报告性能章节。

- [ ] 所有构建先完成：CLI、memory harness、高水位具名test二进制。四组固定件按C定义（纯二元/混合、独立计数满/转移满）准备并验证容量与哈希。
- [ ] 串行执行四组×两方案×3轮×30独立满表起点；普通键、普通Space、新词、首次越限、隐藏复活每组独立列p50/p99/max，nearest-rank，门槛≤5000μs。maintain单列。
- [ ] 纯满表两方案各40000次真实Engine逐段选择建词；每1000次验证容量和最新用户词可见，不能以普通Space替代建词。
- [ ] 沿C协议至少18个独立内存进程及9轮内部高水位：混合seed0–7、纯seed0；live heap增量≤20MiB、物理峰值增量≤40MiB。参数来源、过程采样、峰值和平台限制分别记。
- [ ] 满容量wiki两方案逐键/上屏eval p99另跑并报告；真实query「中华人民共和国」补全及句首保存词双方案可达性复测。
- [ ] Expected：每格完整样本及正确触发证明；内存与容量检查全部具名，任何超限直接报告，不用C旧数字顶替。
- [ ] Commit: docs: verify final capacity latency memory and completion。

## Task 7：最终工程门禁与报告核对

**Files:** docs/eval/2026-09-30-final-evaluation.md；必要README指针；data/e-batch/gates/。

- [ ] cargo fmt --all -- --check；cargo clippy --workspace --all-targets --all-features -- -D warnings；cargo test --workspace。
- [ ] cargo llvm-cov --workspace --lcov --output-path data/e-batch/gates/lcov.info；独立解析行覆盖率≥80%。
- [ ] cargo check -p engine -p learning --target aarch64-apple-ios；cargo audit；uv run --directory tools/corpus pytest -q；实验工具unittest全量。
- [ ] git diff --check；按仓库现有检查审视800行/50行、依赖与禁用模式。新失败调查来源并修复真实问题。
- [ ] 汇总每个质量/性能/工程门槛及暴露数据、排除、回退、无差异、未收敛、macOS限定。报告区分历史兼容和冻结后的验收证据。
- [ ] Expected：实际命令、退出码、配置和二进制身份可核对；有未达标门槛就不能写「全部通过」。
- [ ] Commit: docs: finalize E evaluation evidence and limitations。

## Task 8：一次独立终审、归档与本地合入

- [ ] 所有任务循环完成后生成whole-branch review package，独立新上下文reviewer审查五条Review Focus及全部裁决。Native只一次终审。
- [ ] 按实际用户影响重判：Critical/Important做一次RED→GREEN修复并重跑相关完整门禁；若改变已测产品行为，重建并重测受影响矩阵。Minor写ledger递延，不扩大修补范围。
- [ ] 收集每项Ruling/Declined to judge/递延Minor和误判代价，不能在删除worktree后丢失记录。
- [ ] 将原始日志、配置、收据、ledger和完整输入引用校验后归档到主检出data/e-sdd/；保留原始绝对路径，说明迁移，不伪造旧收据。
- [ ] 报告与实现完成后本地ff-only合入main，更新私有总账E状态。质量失败如实保持相应欠账开放；不做远端交付。
- [ ] Expected：主检出tracked clean，原base和用户三个未跟踪文件不变，E证据校验通过；F仍开放。

## 实施前审查

本计划沿用D网格和选择规则，Task1先具体化真实目标生成配方并回写设计。未授权一般门槛容差、未知小鹤历史收益阈值、新排序策略或超出固定网格的交互搜索。外部读音、独立干净约束和性能参数传入是实施时优先验证的接口；不能在扫参过程中凭结果选择配方。
