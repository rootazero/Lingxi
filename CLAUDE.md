# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# lingxi-core

灵犀（Lingxi）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼按键 → 候选。本仓库公开（MIT OR Apache-2.0）。项目级宪法（定位、Open Core 边界、许可与隐私红线、子项目顺序）在父目录的 `../CLAUDE.md`（私有仓库，不在本仓库内）。

- 设计（唯一真相）：`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`，状态行记录已合入的计划，修订处逐一标日期
- 计划：`docs/superpowers/plans/`（计划 1–4 与 3.5 = 分期 0–4 与 3.5 已合入 main；分期 5 性能收口未做）
- 子项目顺序（2026-09-23 修订）：分期 4 → lingxi-ffi + macOS 薄宿主 → lingxi-ai → 分期 5 → 语音 → iOS；细节在父目录 `../CLAUDE.md` §9
- 数据配方与构建报告：`docs/data/`；评测基线与剪枝对比：`docs/eval/`

## 硬约束（spec §5.2，CI 检查）
- 库 crate（lingxi-format / pinyin / dict / lm / engine / learning，以及规划中的 lingxi-ai / lingxi-ffi）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。lingxi-cli 与 tools/ 是离线开发工具：同样不联网、不调系统 API，文件 I/O 不受此限。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改（2026-09-23 修订：原只限引擎 crate；细则见 spec §5.2）。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进任何 crate；rayon 只准在 tools/。
- unsafe 只允许在 lingxi-format 与（规划中的）lingxi-ffi，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 unwrap/expect（workspace clippy deny）；测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]`，集成测试文件与 `testkit.rs` 顶部 `#![allow(...)]`。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；按键处理永不 panic、永不返回错误（切片一律 `get(..)`，来自磁盘或计算的索引不信任）。
- Rust 层不读时钟、不起线程；时间一律由宿主注入，v1 是逻辑 tick（每次正向上屏加一）；落盘由宿主看 `Frame.persist_hint`（reset 后查 `Engine::persist_hint()`）调 `Engine::persist()` 驱动（spec §5.2、§8.3；2026-09-24 修订（分期 4））。
- 覆盖率 ≥ 80%（计划 3 合入时 96.95%）。
- 不引入 GPL 代码。rime-ice（GPL）数据只经 `lx-build import-rime` 运行时读取进可下载的 base.lx；测试固定件、样例、注释、`--report` 输出不得含 rime-ice 词条；`assets/eval/hand-200.tsv` 的句子必须原创。
- `data/` 与 `*.lx` 不入库（`assets/**/*.lx` 例外，目前为空）；不提交二进制 `.lx` 固定件，整句用例用 `assets/sample/sample-bigram.tsv`。
- 每个 crate 的可调常数集中在该 crate 的 `constants.rs`（spec 附录 B），魔数不散落别处；`--tune` 只覆盖引擎常数（附录 B 位置为 engine 的行），由 `EngineConfig::set(名, 值)` 承接；学习常数经 `LearnerConfig` 在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`（2026-09-24 修订（分期 4）：原写「所有可调常数在 `crates/lingxi-engine/src/constants.rs`」）。

## 架构概览
crate 依赖单向无环；`tools/lx-build` 依赖 format / pinyin / dict / lm。

```
lingxi-format   .lx 容器：32 字节 header、分节表、零拷贝 Table<T>/Text（Owned 与 Mapped 共用查询代码）、写入器
  ← lingxi-pinyin   音节表（字母序编号 = 音节 id）、全拼音节 DAG 边、SyllableSpec{lo,hi,full}、小鹤双拼解码
  ← lingxi-dict     KIDX/SLOT/TEXT 视图，按位置二分收窄；槽下标即词 id
  ← lingxi-lm       BOFF/BSUC/SSUC bigram CSR 视图（只依赖 format，不认识词文本）
  ← lingxi-engine   Engine 门面（见下）
  ← lingxi-learning 用户词、选择计数、个人 n-gram 内存表与 TSV 加载 / 落盘；`FileLearner` 实现 `Learner`；依赖 engine
  ← lingxi-cli      `lingxi query` / `lingxi eval` / `lingxi synth-learning`（`bench` 在分期 5）
  ← lingxi-ai       （规划中）编排运行时：Scheduler、Generation、Intent 与 Context 状态、Edit Transaction、脱敏策略、Provider trait；不含模型实现与网络；另立 spec；依赖 engine
  ← lingxi-ffi      （规划中）唯一 C ABI 边界（cbindgen）：粗粒度 process(event) → Frame，deliver(generation, bytes) 推回；另立 spec；依赖 engine、ai 与 learning（宿主经 ffi 构造 `FileLearner`；2026-09-24 修订（分期 4））
```

跨文件才看得懂的几件事：
- **词库与语言模型在同一个 `.lx`**，词 id 就是 SLOT 下标，二者绑定版本；`seed.lx` 与 `base.lx` 的 id 空间不同，所以学习数据一律以文本为键。打开时校验 header 的音节表哈希与 lingxi-pinyin 静态表一致。
- **学习数据以文本为键**，用户词 id 高位 0x8000_0000 标记（`lexicon::USER_WORD_TAG`，`WordId` 仍是 u32 别名），只在两次用户词典重建之间有效（重建只在合成为空时发生），`Lexicon` 统一查 base 与 user 两本词典（spec §7.5、§8；2026-09-24 修订（分期 4））。
- **按键流水线**（lingxi-engine）：`KeyEvent` → `composition`（已上屏段 + 剩余键，纯数据）→ `dag`（音节 DAG；无法解释的键成 1 键占位边；边带 `SpellingKind`，路径带 `SpellingStats`；拼写惩罚进 `scorer.rs` 的转移分；模糊音与邻键纠错默认关（`--tune` 开），纠错两遍枚举、每路径至多 1 条）→ `lattice/arcs`（每格取词按拼写类型：全精确或只含模糊/纠错 6，含简拼/半音节 20）→ `lattice/beam`（束宽 8、按末词合并、同分按精确键数）→ `candidates`（整句 K=3 条按「含简拼/半音节」分层全进候选（R1）→ 前缀词与补全统一归并：覆盖键数、完整匹配、全 Exact、用户词（is_user && all_exact）、分数（R2/R3）；按文本去重）→ `preedit` → `Frame`；全覆盖上屏经 `commit.rs` 展开成 `Commit` 回调 `Learner::on_commit`（`engine/learning.rs`）。`engine.rs` 只做事件分发；转移分只在 `scorer.rs` 一处定义。
- **增量**：节点 j 只依赖前 j 个键与首词上下文；追加键只算新节点，退格弹节点，部分上屏 / 上下文变化 / `reset` 整体重放。`tests/lattice_prop.rs` 保证逐键结果等于整体重算。
- **首词上下文**：本次已上屏段末词 > 引擎记住的上次上屏末词 > `<s>`（静态查 SSUC，个人 n-gram 查前文 `<s>`；学习层把 `Commit.context == None` 记成 `<s>` 起链）。`Escape` 不清记忆，`reset()` 清。
- **无语言模型的 Base**（`assets/sample/sample.tsv`）退化为一元，只测状态机与排序规则，不测准确率；`eval` 对它只告警不报错。
- **trait 接缝**（spec §5.3 / §8.1；`Learner` 由 lingxi-learning 的 `FileLearner` 实现，`SentenceScorer` 的签名在 lingxi-ai spec 定，不在按键同步路径上调用）：`Learner`（用户词、个人 n-gram、上屏回调；`on_commit` 在 `engine/learning.rs` 的 `finish_commit`）与 `SentenceScorer`（前 K=3 条整句重打分，AI 重排的落点）。
- `testkit` feature 把固定件构造暴露给 lingxi-cli 的测试，不是引擎 API。
- **数据生产**：`tools/corpus`（Python/uv，只产纯文本，版本钉在 `sources.toml`）→ `lx-build import-rime / import-seed → count → pack → keys`，串在根 `Makefile`；中间格式 `vocab.tsv` 五列（文本、音节、权重、读音先验、flags）；`--primary` 做主读音平局修正；`--max-successors 256` 是评测定下的剪枝（`docs/eval/2026-09-20-pruning.md`）。

## 常用命令
```bash
# 门禁（与 CI 一致）
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q

# 单个测试
cargo test -p lingxi-engine --test golden                    # 一个集成测试文件
cargo test -p lingxi-engine --test golden -- quanpin_xian     # 按名字过滤
cargo test -p lingxi-dict lookup::                            # 某模块的单元测试
cargo test -p lx-build --test keys

# 查询与评测（后两条需先 make all 生成 data/out/base.lx）
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
cargo run --release -p lingxi-cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
cargo run --release -p lingxi-cli -- query woaiveijing --dict data/out/base.lx --tune correction_enabled=1   # 纠错 b→v 后首位「我爱北京」；R1 后 nigao 的「你好」在第 1 位（分期 3.5 在第 3 位）
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --learn /tmp/learn-hand   # 学习回归（目录须为空）
cargo run --release -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --dict data/out/base.lx --learner /tmp/learn-hand   # 只读挂载
cargo run --release -p lingxi-cli -- synth-learning /tmp/synth --dict data/out/base.lx --seed 20260924   # 满容量合成学习表

# 数据生产（产物全在 data/，gitignore；全量约 12–15 分钟，见 docs/data/reports/）
make all LIMIT=3000                                          # 开发迭代只取前 N 篇
make all                                                     # 全量：seed base keys check
make base BASE_NAME=base-b4 PACK_FLAGS="--min-bigram 4"      # 剪枝变体
make eval                                                    # 六份基线报告到 docs/eval/<日期>-<集合>-<方案>.md
make hand-keys                                               # 严格读音复编码后比较，原文件只读
make hand-typo NEIGHBOR_SCHEME=xiaohe                         # 新邻键产物到 data/experiments；需本地配置和构建记录
make hand-fuzzy                                              # 新模糊产物到 data/experiments；历史产物只读
cargo run --release -p lx-build -- report data/out/base.lx --word 我 --top 10
```

在 `.claude/worktrees/` 下的工作树里跑 `make` 要加 `DATA=../../../data`（相对路径；绝对路径会让 Python 步骤出错）；真实数据只在主检出。

## 提交
`<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci。不加署名行。交流用中文，标识符用英文。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。

## 学习数据安全（2026-09-26 修订，2026-09-27 已实施）

加载受阻时仍可输入，但该 FileLearner 整个生命周期禁写；`load_report().blocked_files` 给出 Read/UnsupportedVersion/Quarantine 原因，`Engine::persist` 返回 `Error::Learning(LearnError::LoadBlocked { files })`，不触碰任何学习文件。只有成功隔离才加入 corrupt_files。权限恢复需宿主重新加载，旧实例未保存增量不自动迁移。`<s>` 唯一生产定义来自 lingxi-format，经 engine 重导出，lx-build 和学习读写入口拒绝把它当词文本。细则见 `docs/superpowers/specs/2026-09-26-learning-data-safety-design.md`。

## 实验工具（2026-09-30）

`tools/experiments/README.md` 说明严格清单、固定外部分区、构建记录、隔离运行、冻结网格与失败恢复。完整构建源必须干净；每次 run 重新验证当前 HEAD，文档新提交也要求新建记录。D 批数据/控制链报告见 `docs/eval/2026-09-30-evaluation-reproducibility.md`；E 真实扫描和双方案验收见 `docs/eval/2026-09-30-final-evaluation.md`。E 保留默认参数，历史字符不降和开发跨域约束仍未达标；历史产物清理归 F。

F 的 D/E 逐组配置、完整命令和原/公开 SHA 索引位于 `docs/eval/indexes/`；问题→规范→修复→回归→测量追溯见 `2026-10-01-backlog-trace.md`。历史索引入口只读旧归档，public 与 full 核验分开，复跑须 materialize 到新配置/清单并创建新 build 和输出。必要输入与唯一历史证据保留；索引完成不表示两项质量失败或远端交付关闭。
