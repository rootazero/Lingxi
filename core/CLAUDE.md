# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# Lingxi Rust core

灵犀（Lingxi）中文输入法的 Rust 子系统：平台无关 workspace，全拼 / 小鹤双拼按键 → 候选，以及 AI 编排领域状态机。它是单仓库的 `core/` 子目录，不是独立 Git 仓库；当前整体私有，未来整体公开，Rust 代码许可仍为 MIT OR Apache-2.0。

2026-10-06 修订（单仓库迁移与命名收口）：本文件自包含 Rust 工程规则，目录、Cargo / Rust crate、Python 模块与当前 spec / plan 文件名统一短名。以下路径与命令除特别标注外均相对 `core/`；当前文件名与链接同步更新，旧提交中的路径和历史记录身份不重写。

2026-10-18 修订（L1/L2/L3 行为修订）：按已批准的 `../docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（「1018 spec」）替换本文件中「L2 重排」与 `CorrectionCandidate` / `Continuation` 的旧 UI 语义；`SentenceScorer` 不得再作为 L2 同步/异步重排入口。下文所有「Candidates/Continuation 双通道」「rank/reorder」描述均为历史条款，被 1018 spec 覆盖。

- 设计（唯一真相）：`../docs/superpowers/specs/2026-09-19-core-engine-design.md`，状态行记录已合入的计划，修订处逐一标日期
- 计划：`../docs/superpowers/plans/`（计划 1–4 与 3.5 = 分期 0–4 与 3.5 已合入 main；分期 5 性能收口未做）
- Rust 库位于 `crates/{engine,ai,format,pinyin,dict,lm,learning}/`，离线 CLI 在 `crates/cli/`；未来唯一 C ABI 边界落在 `crates/ffi/`。平台宿主不成为 Cargo workspace member。
- 数据配方与构建报告：`../docs/data/`；评测基线与剪枝对比：`../docs/eval/`

## 系统边界与隐私红线

- Lingxi 是意图感知输入系统：L1 确定性输入永不依赖 AI；**L2 不重排 L1**，只把经当前输入拼音一致性证明登记的 1–2 个词汇放入首行末尾替换槽位，并在候选区上方提供独立联想区，失败即弃；L3 包含**句界后对 Lingxi 自产句的自动错别字纠正**（`correction_kind = "typo_only"`，1–2 处单字替换），改写、翻译、回复、语音精炼和 Action 仍必须用户显式触发。（2026-10-18 修订：原写「L2 异步重排、受当前键入错误证据约束的纠错候选与独立续写……L3 改写、已提交文本纠错……必须用户显式触发」；rank/reorder、独立 Continuation 与「L3 仅手动」均被 1018 spec 覆盖。）
- Track A 完全本地同步，单键 p99 ≤ 5ms，AI 永不进入其同步路径；Track B 异步预测，Track C 显式生成。断网、关闭 Full Access 或 Provider 失败仍保留完整 L1。
- L1 每次合法键入先立即返回候选；AI 只能在其后异步工作，不得阻塞按键或候选窗。Generation 随输入状态变化递增；所有 AI 结果带 generation，过期结果永不渲染。Scheduler 是唯一 AI 调度点，禁止每击键启动 AI 请求。
- L1 Candidate 按引擎顺序独占基础序列；经 Rust 校验、绑定当前键入 key proof 的 L2 词汇只能占首行末尾 1–2 个槽位，不得改变 L1 顺序；联想（原 Continuation）在候选区上方独立区域且空格永不接受；只有 Tab 接受第一条联想，且不调 `Learner::on_commit`、不增加候选选择计数。用户选择 L2 尾槽候选按正常 Engine Select/commit 上屏，学习层可记录该词与有界上下文。Edit Transaction 只回退本输入法产生的文本段，并校验 generation 与光标；不读整篇文档做 diff 重写。（2026-10-18 修订：原写「L1 Candidate 与……`CorrectionCandidate` 属于候选通道；Continuation 独立……学习层可记录纠错后的词」；`CorrectionCandidate` 身份与整屏重排语义已废止，候选证据改为 1018 spec §7 的 key proof + 本地拼音/跨度校验。）
- 键盘、语音听写文本、显式读取的剪贴板统一经 Intent；Rust 不采音、不识别音频、不实现模型。Provider 由宿主实现，不绑定 Apple 类型或模型版本。
- 密码 / 安全输入场景禁止数据出设备；L2 云端模式仅在用户设置选择并通过本地脱敏、授权与 endpoint 门禁后可用，Track C 云端仍只允许显式意图。历史、画像、事务日志只在设备；剪贴板内容只由用户主动读取。Rust 不传输网络数据，不保存 token 或用户身份主键。

## 2026-10-15 修订：L2 Provider 模式〔2026-10-18 已覆盖部分条款〕

L2 Provider 为用户可切换的 `Local` / `Cloud`，历史实现曾把 `Cloud` 作为默认；当前按 1018 spec §15 fail-closed：provider 缺失/未知/读取失败取 `Local`，`l2_enabled` 缺失取 false，只有用户显式开启 L2 后才按设置发送。模式通过 `ConfigChanged` / config revision 进入 `ai::Scheduler`。该设置不改变 Track A 同步本地性，Cloud 失败只回退 L1，不自动切换 Local。2026-10-18 修订：原有 Cloud Rank/Continuation 网络接线和对应产品语义已被 1018 spec 覆盖；L2 只做尾槽候选与联想区，无 rank 响应、无独立续写通道。Swift 网络接线、临时 session token、服务端无日志策略这些运维/隐私约束继续有效，但请求体按 1018 spec §8 新 schema。

完整设计见 `../docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md`（完整设计已确认；实施计划见 `../docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md`）：新增纠错候选须扩展 Engine 的受控身份/选择入口，复用正常 commit/Learner 收尾；现有 L1 index/完整排列协议不能直接承载新增文本。学习仅使用纠正后的文本、经本地核验的规范读音与实际上下文，不能把原始错键作为该词读音。上述设计不等于已实施。

〔2026-10-18 覆盖〕上方整段中「纠错候选」「完整排列」与「rank/reorder」语义已废止：`docs/superpowers/plans/2026-10-15-cloud-l2-correction-candidates.md` **整体失效、不得执行**。**继续有效**：受控 Engine 身份/选择入口与复用正常 commit/Learner 收尾、现有 L1 index 协议不能直接承载新增文本、学习只用纠正后文本与本地核验读音、失败只回 L1。新接口以 1018 spec §7（key proof、`register_l2_candidates` / `discard_l2_candidates`、尾槽上限 2）为准。

## 硬约束（spec §5.2，CI 检查）
- 库 crate（format / pinyin / dict / lm / engine / learning，以及规划中的 ai / ffi）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。cli 与 tools/ 是离线开发工具：同样不联网、不调系统 API，文件 I/O 不受此限。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改（2026-09-23 修订：原只限引擎 crate；细则见 spec §5.2）。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 cli；tokio 不进任何 crate；rayon 只准在 tools/。
- unsafe 只允许在 format 与（规划中的）ffi，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 unwrap/expect（workspace clippy deny）；测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]`，集成测试文件与 `testkit.rs` 顶部 `#![allow(...)]`。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；按键处理永不 panic、永不返回错误（切片一律 `get(..)`，来自磁盘或计算的索引不信任）。
- Rust 层不读时钟、不起线程；时间一律由宿主注入，v1 是逻辑 tick（每次正向上屏加一）；落盘由宿主看 `Frame.persist_hint`（reset 后查 `Engine::persist_hint()`）调 `Engine::persist()` 驱动（spec §5.2、§8.3；2026-09-24 修订（分期 4））。
- 覆盖率 ≥ 80%（计划 3 合入时 96.95%）。
- 不引入 GPL 代码。大而全词源是 rime-wanxiang（CC-BY-4.0），因语料含维基（share-alike），整产物按 `CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0` 传播；rime-ice 已于 2026-10-22 P4 移除，不再引用；测试固定件、样例、注释、`--report` 输出不得含受许可限制的词条（含 rime-wanxiang 原文）；`assets/eval/hand-200.tsv` 的句子必须原创。
- 历史 [2026-10-21 许可调查](../docs/data/reports/2026-10-21-data-licensing-survey.md) 记录了万象替换前的来源决策。当前版本与处理办法见 [corpus 词源注册表](tools/corpus/sources.toml)。
- `data/` 与 `*.lx` 不入库（`assets/**/*.lx` 例外，目前为空）；不提交二进制 `.lx` 固定件，整句用例用 `assets/sample/sample-bigram.tsv`。
- 每个 crate 的可调常数集中在该 crate 的 `constants.rs`（spec 附录 B），魔数不散落别处；`--tune` 只覆盖引擎常数（附录 B 位置为 engine 的行），由 `EngineConfig::set(名, 值)` 承接；学习常数经 `LearnerConfig` 在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`（2026-09-24 修订（分期 4）：原写「所有可调常数在 `crates/engine/src/constants.rs`」）。

## 架构概览
crate 依赖单向无环；`tools/lx-build` 依赖 format / pinyin / dict / lm。

```
format   .lx 容器：32 字节 header、分节表、零拷贝 Table<T>/Text（Owned 与 Mapped 共用查询代码）、写入器
  ← pinyin   音节表（字母序编号 = 音节 id）、全拼音节 DAG 边、SyllableSpec{lo,hi,full}、小鹤双拼解码
  ← dict     KIDX/SLOT/TEXT 视图，按位置二分收窄；槽下标即词 id
  ← lm       BOFF/BSUC/SSUC bigram CSR 视图（只依赖 format，不认识词文本）
  ← engine   Engine 门面（见下）
  ← learning 用户词、选择计数、个人 n-gram 内存表与 TSV 加载 / 落盘；`FileLearner` 实现 `Learner`；依赖 engine
  ← cli      `lingxi query` / `lingxi eval` / `lingxi synth-learning`（`bench` 在分期 5）
  ← ai       编排运行时领域类型与纯状态机：Scheduler、Generation、Intent 与 Context、Edit Transaction、脱敏策略、Provider trait；不含模型实现与网络；见 `../docs/superpowers/specs/2026-10-04-ai-design.md`（2026-10-18：本文的键盘 L2/L3 产品语义由 1018 spec 覆盖，Scheduler/Generation/Provider/脱敏边界继续有效）
  ← ffi      （规划中）唯一 C ABI 边界（cbindgen）：粗粒度 process(event) → Frame，deliver(generation, bytes) 推回；另立 spec；依赖 engine、ai 与 learning（宿主经 ffi 构造 `FileLearner`；2026-09-24 修订（分期 4））
```

跨文件才看得懂的几件事：
- **词库与语言模型在同一个 `.lx`**，词 id 就是 SLOT 下标，二者绑定版本；`seed.lx` 与 `base.lx` 的 id 空间不同，所以学习数据一律以文本为键。打开时校验 header 的音节表哈希与 pinyin 静态表一致。
- **学习数据以文本为键**，用户词 id 高位 0x8000_0000 标记（`lexicon::USER_WORD_TAG`，`WordId` 仍是 u32 别名），只在两次用户词典重建之间有效（重建只在合成为空时发生），`Lexicon` 统一查 base 与 user 两本词典（spec §7.5、§8；2026-09-24 修订（分期 4））。
- **按键流水线**（engine）：`KeyEvent` → `composition`（已上屏段 + 剩余键，纯数据）→ `dag`（音节 DAG；无法解释的键成 1 键占位边；边带 `SpellingKind`，路径带 `SpellingStats`；拼写惩罚进 `scorer.rs` 的转移分；模糊音与邻键纠错默认关（`--tune` 开），纠错两遍枚举、每路径至多 1 条）→ `lattice/arcs`（每格取词按拼写类型：全精确或只含模糊/纠错 6，含简拼/半音节 20）→ `lattice/beam`（束宽 8、按末词合并、同分按精确键数）→ `candidates`（整句 K=3 条按「含简拼/半音节」分层全进候选（R1）→ 前缀词与补全统一归并：覆盖键数、完整匹配、全 Exact、用户词（is_user && all_exact）、分数（R2/R3）；按文本去重）→ `preedit` → `Frame`；全覆盖上屏经 `commit.rs` 展开成 `Commit` 回调 `Learner::on_commit`（`engine/learning.rs`）。`engine.rs` 只做事件分发；转移分只在 `scorer.rs` 一处定义。
- **增量**：节点 j 只依赖前 j 个键与首词上下文；追加键只算新节点，退格弹节点，部分上屏 / 上下文变化 / `reset` 整体重放。`tests/lattice_prop.rs` 保证逐键结果等于整体重算。
- **首词上下文**：本次已上屏段末词 > 引擎记住的上次上屏末词 > `<s>`（静态查 SSUC，个人 n-gram 查前文 `<s>`；学习层把 `Commit.context == None` 记成 `<s>` 起链）。`Escape` 不清记忆，`reset()` 清。
- **无语言模型的 Base**（`assets/sample/sample.tsv`）退化为一元，只测状态机与排序规则，不测准确率；`eval` 对它只告警不报错。
- **trait 接缝**（spec §5.3 / §8.1；`Learner` 由 learning 的 `FileLearner` 实现，不在按键同步路径上调用）：`Learner`（用户词、个人 n-gram、上屏回调；`on_commit` 在 `engine/learning.rs` 的 `finish_commit`）与 `SentenceScorer`（引擎内部排序扩展点）。`SentenceScorer` 仍是引擎接缝，但**不得再作为 L2 同步/异步重排入口**（2026-10-18 修订：原写「`SentenceScorer`（前 K=3 条整句重打分，AI 重排的落点）」；L2 现在只经 `register_l2_candidates` 登记尾槽）。
- `testkit` feature 把固定件构造暴露给 cli 的测试，不是引擎 API。
- **数据生产**：`tools/corpus`（Python/uv，只产纯文本，版本钉在 `sources.toml`）→ `lx-build import-rime / import-seed → count → pack → keys`，串在根 `Makefile`；中间格式 `vocab.tsv` 五列（文本、音节、权重、读音先验、flags）；`--primary` 做主读音平局修正；`--max-successors 256` 是评测定下的剪枝（`../docs/eval/2026-09-20-pruning.md`）。

## 常用命令
每条本地 Cargo 命令（包括 fmt）均经 `apple/Scripts/cargo-guarded.sh` 串行执行，按顺序取得共同排他锁 `/tmp/lingxi-cargo.lock` 与 `/tmp/lingxi-cargo-build.lock`，再运行相邻 `cargo-memory-guard.sh`。macOS 在锁内逐条以 `(free + inactive + speculative) × page_size` 估算内存，≥ 4 GiB 才运行；这不是 Linux MemAvailable 或立即可回收保证。内存不足或无法读取时记录并停止／等待，禁止 `purge`、`sudo`、删除项目 / 词库 / 构建文件或关闭应用；不收密码。

```bash
# Cargo workspace manifest 位于单仓库根；以下带 core-relative 数据路径的命令从 core 执行
cd core

# 门禁（与 CI 一致；下文 Cargo 示例均须加上述锁和 guard）
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p engine --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q

# 单个测试
cargo test -p engine --test golden                    # 一个集成测试文件
cargo test -p engine --test golden -- quanpin_xian     # 按名字过滤
cargo test -p dict lookup::                            # 某模块的单元测试
cargo test -p lx-build --test keys

# 查询与评测（后两条需先 make all 生成 data/out/base.lx）
cargo run -p cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
cargo run --release -p cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
cargo run --release -p cli -- query woaiveijing --dict data/out/base.lx --tune correction_enabled=1   # 纠错 b→v 后首位「我爱北京」；R1 后 nigao 的「你好」在第 1 位（分期 3.5 在第 3 位）
cargo run --release -p cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
cargo run --release -p cli -- eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --learn /tmp/learn-hand   # 学习回归（目录须为空）
cargo run --release -p cli -- eval --set data/corpus/heldout-wiki.tsv --dict data/out/base.lx --learner /tmp/learn-hand   # 只读挂载
cargo run --release -p cli -- synth-learning /tmp/synth --dict data/out/base.lx --seed 20260924   # 满容量合成学习表

# 数据生产（产物全在 data/，gitignore；全量约 12–15 分钟，见 ../docs/data/reports/）
make all LIMIT=3000                                          # 开发迭代只取前 N 篇
make all                                                     # 全量：seed base keys check
make base BASE_NAME=base-b4 PACK_FLAGS="--min-bigram 4"      # 剪枝变体
make eval                                                    # 六份基线报告到 `../docs/eval/<日期>-<集合>-<方案>.md`
make hand-keys                                               # 严格读音复编码后比较，原文件只读
make hand-typo NEIGHBOR_SCHEME=xiaohe                         # 新邻键产物到 data/experiments；需本地配置和构建记录
make hand-fuzzy                                              # 新模糊产物到 data/experiments；历史产物只读
cargo run --release -p lx-build -- report data/out/base.lx --word 我 --top 10
```

在独立 worktree 的 `core/` 中跑 `make`；外部真实数据不随 worktree 导入，需要显式设置相对该 `core/` 的 `DATA`。不要复用旧独立仓库布局的固定 `../../../data`；绝对路径会让部分 Python 流水线步骤出错。

## 提交
`<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci。不加署名行。交流用中文，标识符用英文。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。

## 学习数据安全（2026-09-26 修订，2026-09-27 已实施）

加载受阻时仍可输入，但该 FileLearner 整个生命周期禁写；`load_report().blocked_files` 给出 Read/UnsupportedVersion/Quarantine 原因，`Engine::persist` 返回 `Error::Learning(LearnError::LoadBlocked { files })`，不触碰任何学习文件。只有成功隔离才加入 corrupt_files。权限恢复需宿主重新加载，旧实例未保存增量不自动迁移。`<s>` 唯一生产定义来自 format，经 engine 重导出，lx-build 和学习读写入口拒绝把它当词文本。细则见 `../docs/eval/2026-09-26-learning-data-safety-design.md`。

## 实验工具（2026-09-30）

`tools/experiments/README.md` 说明严格清单、固定外部分区、构建记录、隔离运行、冻结网格与失败恢复。完整构建源必须干净；每次 run 重新验证当前 HEAD，文档新提交也要求新建记录。D 批数据/控制链报告见 `../docs/eval/2026-09-30-evaluation-reproducibility.md`；E 真实扫描和双方案验收见 `../docs/eval/2026-09-30-final-evaluation.md`。E 保留默认参数，历史字符不降和开发跨域约束仍未达标；历史产物清理归 F。

F 的 D/E 逐组配置、完整命令和原/公开 SHA 索引位于 `../docs/eval/indexes/`；问题→规范→修复→回归→测量追溯见 `2026-10-01-backlog-trace.md`。历史索引入口只读旧归档，public 与 full 核验分开，复跑须 materialize 到新配置/清单并创建新 build 和输出。必要输入与唯一历史证据保留；索引完成不表示两项质量失败或远端交付关闭。
