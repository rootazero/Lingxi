# 灵犀核心引擎 v1 设计（lingxi-core）

- 日期：2026-09-19
- 状态：设计已逐节确认；计划 1（分期 0–1）已实施合入 main；2026-09-20 按计划 2 的 brainstorm 修订 §5.3、§6.1、§6.2、§7.2、§7.3、§9、§12、附录 B，修订处标「2026-09-20 修订」；同日按计划 3 的 brainstorm 修订 §7.1–7.5、§9.2、§10、§11、§12、附录 B，修订处标「2026-09-20 修订（计划 3）」；计划 3（分期 3）已实施合入 main（2026-09-20，fast-forward 至 eda9cfc）；2026-09-21 修订 §1、§3「子项目顺序」与宿主称谓（定位改为 AI 输入法，AI + 语音移入 Rust 层为第一优先，macOS 成为第一个宿主），修订处标「2026-09-21 修订」；2026-09-23 按分期 3.5（拼写可信度）brainstorm 修订 §2、§4、§5.3、§6.3、§7.1–7.5、§9.2、§11、§12、§13、§14、附录 B，修订处标「2026-09-23 修订（分期 3.5）」；计划 3.5（分期 3.5）已实施合入 main（2026-09-23，fast-forward 至 3f30927），评测见 docs/eval/2026-09-23-phase-3-5.md；2026-09-23 按方向修订 spec（私有仓库 `docs/superpowers/specs/2026-09-23-lingxi-direction-revision-design.md`）修订 §1、§2、§3、§5.3、§13，修订处标「2026-09-23 修订（方向）」；同日终审修补 §1 首段第 6 行、§5.2、§5.3、§7.2；2026-09-24 修订（分期 4）：学习与落盘设计定案（R1–R8），待实施；修订 §2、§3、§4、§5.2、§5.3、§6.1、§6.3、§7.2–7.5、§8、§10、§11、§12、§13、附录 B，修订处标「2026-09-24 修订（分期 4）」；同日按独立审查修补 §4、§5.3、§7.2–7.5、§8、§11–§13、附录 B；复审修补 §4、§8.1–8.2、§11、§12；计划 4（分期 4）已实施合入 main（2026-09-24，fast-forward 至 cc26811；双线：引擎接线与排序 / 学习 crate 与落盘），评测见 docs/eval/2026-09-24-phase-4.md；2026-09-24 修订（分期 4，句首上下文）：分期 4 整分支评审发现句首的个人学习永不生效（`reset()` 后连选 50 次首选不变），裁决为句首以保留前文 `<s>` 进个人 n-gram；修订 §7.2、§7.4、§8.1–8.3、§11.1、§11.2、§13，修订处标「2026-09-24 修订（分期 4，句首上下文）」；已在分支实施并重测门槛，评测见 docs/eval/2026-09-24-phase-4-sentence-start.md（已合入 main，dac05ba）
- 2026-09-26 修订（学习数据安全）：[设计](2026-09-26-learning-data-safety-design.md) 已在 2026-09-27 实施并通过独立审查修补与最终门禁，代码 `976f127`；见 [验收报告](../../eval/2026-09-26-learning-data-safety.md)。
- 2026-10-02 修订（多双拼方案）：[多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) 的对话设计已批准，书面 spec 待用户审核，未实施；修订 §2、§5.3、§7.1、§7.5、附录 A 的双拼与 `InputScheme` 表述，修订处标「2026-10-02 修订（多双拼方案）」，细则以该 spec 为准。
- 上游文档：`/Volumes/TBU/Workspace/Lingxi/Lingxi_Architecture_Notes.md`（整体架构笔记）与 `/Volumes/TBU/Workspace/Lingxi/CLAUDE.md`（项目宪法）
- 本文只覆盖第一个子项目：平台无关的 Rust 中文转换引擎。lingxi-ai（编排运行时）、lingxi-ffi（C ABI）、macOS 宿主、语音、iOS 键盘扩展各自另立 spec（2026-09-23 修订（方向）：原写「AI 与语音（Rust 层）、macOS 输入法（IMKit + FFI 桥接）、iOS 键盘扩展」；2026-09-21 修订：原列「iOS 键盘 UI、FFI 桥接、AI 云端、语音、macOS 输入法」）。

## 1. 背景与目标

灵犀（Lingxi）是面向现代苹果生态（macOS 与 iOS 16+）的意图感知输入系统——本引擎是 L1 确定性层，离线毫秒级、永不依赖 AI；AI 编排引擎而不取代引擎（2026-09-23 修订（方向）：原写「AI 中文输入法——键盘与语音都以 AI 为基底」；2026-09-21 修订：原写「面向 iOS 16+ 的中文输入法」）。Open Core 模式：Rust 核心开源，Swift UI 闭源上 App Store。核心引擎是最大的技术未知，因此第一个子项目先把它打穿。

v1 目标：给定按键序列（全拼或小鹤双拼），在毫秒级内返回与苹果原生输入法（macOS 简体拼音 / iOS 键盘）同构的候选列表（整句在前、前缀词在后；2026-09-21 修订：原写「与 iOS 原生键盘同构」），支持部分上屏续打、上屏后联想、越用越准的用户学习；在命令行里可复现地评测准确率、延迟与内存。

## 2. 范围

**v1 包含**
- 全拼与小鹤双拼；简拼与末尾半音节。
- 模糊音（11 条规则，默认全关）、敲错纠错（同排邻键，全拼与双拼默认都关）、词补全（前缀词，只作候选）；三者与简拼、末尾半音节统一按拼写可信度打分，细则见 §7.1–7.4（2026-09-23 修订（分期 3.5）：模糊音与敲错纠错原列 v2 候选，词补全新增；均在分期 3.5 交付）。
- 整句转换（词级 bigram 加束搜索 Viterbi）加逐词候选。
- 用户学习：选择计数、手动拼词建词、个人二元三元 n-gram，宿主驱动落盘（2026-09-24 修订（分期 4）：原写「防抖落盘」；细则见 §8）。
- 上屏后联想（bigram 后继）。
- `.lx` 只读 mmap 数据容器；两份基础数据 `seed.lx`（随包）与 `base.lx`（下载）。
- 数据生产工具：Rime `dict.yaml` 导入器、TSV 导入器、语料统计、打包。
- 命令行：查询、解释、评测、基准。

**v1 不包含**（记入 v2 候选）
- 英文模式、emoji、快捷候选（日期等）（2026-09-23 修订（分期 3.5）：模糊音、敲错纠错移入 v1）。
- 补全词进整句、多路径补全、非线性拼写惩罚（2026-09-23 修订（分期 3.5））。
- 合成中间的光标编辑与插入。
- 按键级下一字概率（AI 动态热区的数据源）。
- 神经重排；只留 `SentenceScorer` 接缝。
- `Continuation`（AI 续写）对象、AI 调度与 generation 属 `lingxi-ai`，不属引擎；引擎只暴露 `SentenceScorer` 接缝（2026-09-23 修订（方向））。
- 词库下载、校验、更新逻辑（宿主子项目负责）。
- 其他双拼方案（自然码、微软、搜狗）；结构上只是加表（2026-10-02 修订（多双拼方案）：此条被 [多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) 替代——小鹤、自然码、微软、搜狗四个内置方案与自定义映射共用同一编译表与解码器，不再列为 v2 候选）。
- 学习数据的多设备合并；上屏后撤销窗口（librime 3 秒退格、qingjian 最近 4 次）；`predictions()` 联想里混入个人 bigram（2026-09-27 修订（C 批）：用户词统一视图已承载快照与增量）。

## 3. 关键决策与理由

| 决策 | 选择 | 理由 |
|---|---|---|
| 子项目顺序 | 引擎分期 4 → lingxi-ffi + macOS 薄宿主 → lingxi-ai 编排运行时 → 引擎分期 5 → macOS 语音 → iOS（2026-09-23 修订（方向）：原为「引擎 → AI + 语音（Rust 层）→ macOS 宿主 → iOS」；2026-09-21 修订：原为「引擎 → iOS UI → FFI 集成 → AI → 语音 → macOS」） | 引擎是最大未知，且不依赖 UI 即可测；模型与识别提供方在宿主侧，AI 层离不开宿主验证，且引擎需要真实宿主来定 C ABI 形状；macOS 无扩展沙盒，先做第一个宿主 |
| 参考项目 qingjian（GPL-3.0-or-later） | 只学设计，不依赖不复制代码 | 依赖或复制会把闭源 UI 拖成 GPL，Open Core 失效 |
| 参考项目 rime-ice（GPL-3.0 only） | 数据通过导入器使用，`base.lx` 以 GPL 分发且不进 App Store 包 | 数据是运行时读取的独立作品，不传染代码；不进安装包绕开 App Store 与 GPL 的灰区 |
| 参考项目 squirrel / librime | 只学设计 | 引擎走 Rust 自研（方案 A），不封装 librime |
| 引擎算法 | 词级 bigram 加束搜索 Viterbi，音节 DAG 处理切分歧义 | 成熟、毫秒级、mmap 友好；先测基线再决定是否上 trigram 或神经重排 |
| 词 id | 词库槽下标即语言模型词 id，同一文件 | 省一次哈希与一份词文本；代价是词库与语言模型绑定版本 |
| 音节 id | 按拼音字母序编号 | 声母与前缀天然对应连续 id 区间，简拼查询变成区间收窄 |
| 插值 | Jelinek-Mercer，λ 在构建期固定 | 运行时只查一次表；调 λ 需重建，几分钟 |
| 学习数据的键 | 文本，不用词 id | `seed.lx`、`base.lx` 词 id 空间不同，重建也不迁移 |
| 建用户词的条件 | 只在用户手动分段拼出时 | 引擎自己的整句输出不当作用户意图学，避免自我强化 |
| 并发 | 引擎单线程；Rust 层不起线程，落盘由宿主调 `Engine::persist()` 驱动（2026-09-24 修订（分期 4）：原写「落盘线程收不可变快照」） | 宿主是单线程调用；不引入 DashMap；何时落盘由宿主决定，Rust 层不需要时钟与线程（§8.3） |
| 落盘格式 | TSV，原子写 | 肉眼可查可手改；体积小 |
| 代码许可 | MIT OR Apache-2.0 | Rust 惯例，Apache 带专利授权 |

## 4. 验收指标

2026-09-27 修订（C 批）：满容量 2 万用户词、5 万热度、10 万 n-gram 时，真实 `Engine::handle` 的新建词、首次越限、隐藏词复活上屏各在全拼和小鹤达到 p99 ≤ 5 ms；学习层相对无学习层的存活堆增量 ≤ 20 MiB、峰值 `phys_footprint` 增量 ≤ 40 MiB。旧 §4 的 15 MB 只针对无 learner 引擎；iOS 扩展总预算由宿主另测。

| 指标 | v1 目标 | 度量方法 |
|---|---|---|
| 整句字准确率 | ≥ 85%，top-1 | 留出维基 1% 与手写 200 句各自达标；留出 LCCC 只报数字 |
| 整句首选率 | 报告，不设底线 | 同上三个集合 |
| 单键查询延迟 | p99 ≤ 5ms | `lingxi-cli bench`，Apple Silicon Mac，Release；真机数字留给宿主子项目（2026-09-21 修订：原「第三子项目」） |
| 无 learner 的引擎匿名内存 | ≤ 15MB | `phys_footprint` 分开匿名与映射页；2026-09-27 修订（C 批）限定适用范围 |
| `base.lx` 体积 | ≤ 40MB | 构建报告 |
| `seed.lx` 体积 | ≤ 8MB | 构建报告 |
| 测试覆盖率 | ≥ 80% | `cargo llvm-cov`，CI 卡线 |

85% 是对 bigram 方案的经验估计，未在本项目语料上验证；评测工具是 v1 第一个必须交付的东西，基线出来后再决定是否调整目标或算法。

**分期 3.5 验收门槛**（2026-09-23 修订（分期 3.5））。评测集定义见 §11.2，常数见附录 B；「分期 3 基线」指 `docs/eval/2026-09-20-baseline.md`。
1. 默认配置下三个集合 × 两种方案共六份基线重跑：维基全拼字准确率 ≥ 85.0%（分期 3 基线 82.62%）；其余五项不低于分期 3 基线（维基小鹤 87.56%；LCCC 全拼 84.84%、小鹤 89.83%；hand-200 全拼 89.35%、小鹤 92.09%）。
2. typo 集（`hand-200-typo.tsv`，全拼列）：`correction_enabled=1` 相对 `correction_enabled=0`，字准确率提升 ≥ 10 个百分点；干净集（`hand-200.tsv` 全拼）开纠错后的下降幅度只记录，不作门槛。
3. fuzzy 集（`hand-200-fuzzy.tsv`，全拼列）：开 `fuzzy_z_zh`、`fuzzy_in_ing`、`fuzzy_n_l` 相对 11 条规则全关，字准确率提升 ≥ 10 个百分点；干净集（`hand-200.tsv` 全拼）开全部 11 条规则后下降 ≤ 1 个百分点——此项只记录，模糊音默认仍全关。
4. 延迟：默认配置下全拼单键 p99 ≤ 5ms；另报告 `correction_enabled=1` 时的 p50 / p99 作参考。
5. 词补全不设评测集，只靠黄金用例：全拼 `zhonghuarenmin` 时「中华人民共和国」出现在补全位（§11.1）。
6. 扫参：`abbrev_penalty` 扫 {−0.69, −1.4, −2.5, −3.5} 四个取值，`fuzzy_penalty`、`partial_penalty`、`correction_penalty` 各扫 3 个取值，结果表进 `docs/eval/`，终值回写 `constants.rs` 与附录 B。

分期 3.5 不度量：没有独立的简拼剪枝评测集；hand-200 的多音字块仍未单独度量。

**分期 4 验收门槛**（2026-09-24 修订（分期 4））。`eval --learn` 定义见 §11.2，常数见附录 B；「分期 3.5 记录值」指 `docs/eval/2026-09-23-phase-3-5.md`。
1. 无 learner 时六份基线（三个集合 × 两种方案）的假设文本与字准确率逐字节与分期 3.5 相同，或只因 R1 / R2（§7.3）改变且默认配置下不降（初稿写「六份基线逐字节相同」，延迟数字本就不可逐字节复现）。判定方法（2026-09-24 修订（分期 4））：比较评测报告里的字准确率、首选率、按长度分桶的字准确率与前 20 条错例表，逐行相同即视为相同（代理判据），不做二进制比较。
2. `eval --learn`：hand-200 全拼第二遍字准确率 ≥ 第一遍 + 3 个百分点。
3. 用 hand-200 学完的学习表（`eval --learner <dir>` 只读挂载）评维基全拼，字准确率下降不超过 0.4 个百分点（2026-09-24 修订（分期 4，句首上下文）：原为 0.2；句首学习生效后实测 −0.34pp，裁决放宽，理由见 §13）。
4. 延迟：`lingxi synth-learning` 生成的满容量合成学习表（2 万用户词、5 万计数、10 万转移）下，以 `eval --learner <dir> --learning on` 评维基全拼，打字键 p99 ≤ 5ms 且上屏键 p99 ≤ 5ms（初稿只写「全拼单键 p99 ≤ 5ms」；独立审查后写「含上屏键（`Select`）的 p99 另报并 ≤ 5ms」，复审定为本条，2026-09-24 修订（分期 4））。
5. 新分层（R1）下，fuzzy 集与 typo 集开关对比的提升不低于分期 3.5 记录值（fuzzy +22.79pp、typo +40.25pp）；干净集降幅只记录。
6. 覆盖率 ≥ 80%。

## 5. 仓库、许可与架构约束

### 5.1 仓库
- 路径 `/Volumes/TBU/Workspace/Lingxi/lingxi-core/`，独立 git 仓库，将来公开。`Lingxi/` 目录是私有仓库（架构笔记、截图与以后闭源的 Swift UI；`lingxi-core/` 在其 `.gitignore` 中，不嵌套、不做 submodule）。Open Core 的边界就是目录边界：`lingxi-core/` 内全部公开，其外全部私有；不要把私有笔记放进 `lingxi-core/docs/`。
- 技术名 `lingxi`，crate 前缀 `lingxi-`，数据容器后缀 `.lx`。
- 许可 `MIT OR Apache-2.0`。
- Rust stable，edition 2024，`rust-toolchain.toml` 钉版本。

### 5.2 架构硬约束（写入仓库 CLAUDE.md，CI 检查）
- 引擎及其依赖不调用任何系统 API、不联网；文件 I/O 只出现在明确的加载与落盘入口。判定标准：宿主从 iOS 键盘扩展换成 macOS IMK 或 CLI，引擎一行不改（2026-09-23 修订（方向）：范围扩到全部库 crate，含规划中的 lingxi-ai 与 lingxi-ffi；lingxi-cli 与 tools/ 是离线开发工具，文件 I/O 不受此限）。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`（门面）。`serde` 只准出现在 `tools/` 与 `lingxi-cli`；`tokio` 不进任何 crate（2026-09-23 修订（方向））。`rayon` 只准在 `tools/`。
- `unsafe` 只允许出现在 `lingxi-format` 的视图代码与规划中的 `lingxi-ffi`（2026-09-23 修订（方向）），每处注明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）。
- 每个源文件 200–400 行，上限 800；函数 50 行内；嵌套不超过 4 层。
- 引擎对外接口按值返回新对象，不暴露内部可变引用。
- Rust 层不读时钟、不起线程；时间一律由宿主注入，v1 是逻辑 tick（每次正向上屏加一，§8.3）；lingxi-ai 需要毫秒时再给事件加 `now_ms`（2026-09-24 修订（分期 4））。

### 5.3 crate 结构（依赖单向无环）

```
lingxi-format     .lx 容器：header、分节表、零拷贝 Table<T>/Text、写入器。无兄弟依赖
     ▲
lingxi-pinyin     音节表、音节 trie、SyllableSpec、双拼 Scheme 解码（小鹤表；2026-10-02 修订（多双拼方案）：改为四个内置方案与自定义映射的编译表，见多双拼 spec）
     ▲
lingxi-dict       词库视图：u16 音节键排序数组加词槽，按位置二分收窄（2026-09-24 修订（分期 4）：原写「；多词库聚合查询」，两本词典的聚合改由引擎侧 `Lexicon` 承担，§7.5）
     ▲
lingxi-lm         词级 bigram CSR 视图；查表与回退（只依赖 format，不依赖 dict）；读取端在分期 2 交付（2026-09-20 修订）
     ▲
lingxi-engine     Engine 门面：composing 状态机、音节 DAG、词图与束 Viterbi、候选组装、排序、上屏、联想、trait 接缝
     ▲
lingxi-learning   用户词、选择计数、个人 n-gram 的内存表与 TSV 加载 / 落盘；依赖 engine，实现 Learner（`FileLearner`）；文件 I/O 只在 `FileLearner::open(dir, config)` 与 `persist()`（2026-09-24 修订（分期 4）：原写「内存表与防抖落盘」）
     ▲
lingxi-cli        query / explain / eval / bench
lingxi-ai         （规划中，2026-09-23 修订（方向））编排运行时：Scheduler、Generation、Intent 与 Context 状态、Edit Transaction、脱敏策略、Provider trait；依赖 engine；不含模型实现与网络；另立 spec
lingxi-ffi        （规划中，2026-09-23 修订（方向））唯一 C ABI 边界（cbindgen）：粗粒度 process(event) → Frame、固定布局 struct、opaque handle、deliver(generation, bytes)；依赖 engine、ai 与 learning（宿主经 ffi 构造 `FileLearner`；2026-09-24 修订（分期 4）：原写「依赖 engine 与 ai」）；另立 spec
tools/lx-build    Rust：Rime 与 TSV 导入器、语料统计、剪枝、插值量化、打包 .lx、多音字报告
tools/corpus      Python：维基与 LCCC 下载、OpenCC 繁转简、清洗切句、留出集抽样
```

分期 3.5 新增文件（2026-09-23 修订（分期 3.5））：`lingxi-pinyin/src/fuzzy.rs`（模糊音规则表）、`lingxi-pinyin/src/keyboard.rs`（QWERTY 同排邻键表）、`lingxi-dict/src/lookup_prefix.rs`（前缀词查询，§6.3）、`lingxi-engine/src/candidates/completion.rs`（词补全候选，§7.3）、`tools/lx-build/src/commands/perturb.rs`（`keys --perturb` 扰动按键，§9.2）。

`lingxi-engine` 定义两个 trait 接缝：
- `Learner`：用户词视图、个人权重、个人 n-gram 概率、上屏回调，另含落盘提示与落盘委托；签名见 §8.1（2026-09-24 修订（分期 4））。v1 由 `lingxi-learning` 实现。
- `SentenceScorer`：对前 K 条整句重打分。v1 只有空实现；签名在 lingxi-ai spec 定，引擎不在按键同步路径上调用（2026-09-23 修订（方向））。

## 6. 数据模型

### 6.1 `.lx` 容器（`lingxi-format`）
- Header 32 字节：魔数 `LINGXI` 加两字节零、格式版本 u16、种类 u16（`Base`；2026-09-24 修订（分期 4）：原写「`Base`、`Learning` 预留」，学习数据落盘为 TSV（§8.3），预留未用的 `Kind::Learning` 删除）、分节数 u32、构建 id u64、音节表哈希 u64。哈希放 Header 而不放 META，是为了让引擎不用解析 TOML。
- 分节表：每节 tag `[u8; 4]`、4 字节保留、偏移 u64、长度 u64，共 24 字节；正文 8 字节对齐；未知 tag 忽略。
- 第一节固定 `META`：TOML 文本，字段：名称、SPDX 许可、署名、来源清单、条数、构建参数（λ、剪枝阈值、后继上限、量化范围）。引擎不解析 META，只有工具和人读。
- 打开：mmap 只读 `MAP_PRIVATE`，校验魔数、版本、分节边界与对齐，`Text` 节做一次 UTF-8 校验；之后所有访问零拷贝、无解析。
- 视图：`Table<T>` 解引用 `[T]`，`Text` 解引用 `str`；二者各有 `Owned` 与 `Mapped` 后端，查询代码不区分。`T` 用 `zerocopy` 的小端无对齐类型 `U16`/`U32`，结构体无填充。
- 写入器：从内存表序列化，供 `lx-build` 与测试使用。`META` 由 `lx-build pack` 写入并放第一节；测试用的 `Dictionary::save` 不写 `META`，引擎不依赖它（2026-09-20 修订）。
- 不做磁盘哈希索引；将来若需文本到 id 的索引，用排序数组加二分。

### 6.2 基础数据布局（一个文件，词库与语言模型同在）

| 节 | 内容 | 条目大小 |
|---|---|---|
| `SYLL` | 音节表，按拼音字母序，行号即音节 id | 文本，每行一个音节 |
| `KEYS` | 所有键的音节 id 序列拼接 | u16 / 音节 |
| `KIDX` | 键索引 `{ key_off: U32, key_len: u8, first_slot: U32, slot_count: U16 }`，按键的 id 序列字典序排序 | 11 字节 |
| `SLOT` | 词槽 `{ text_off: U32, text_len: u8, flags: u8, unigram_logp_q: U16 }`；同键内按概率降序；**槽下标即词 id** | 8 字节 |
| `TEXT` | 词文本 UTF-8 arena | 文本 |
| `BOFF` | 二元 CSR 偏移，长度 = 词数 + 1，下标即前词 id | U32 |
| `BSUC` | 二元后继 `{ next: U32, logp_q: U16 }`；同前词段内按 `next` 排序 | 6 字节 |
| `SSUC` | 句首 `<s>` 的后继，记录同 `BSUC`，按 `next` 排序（2026-09-20 修订） | 6 字节 |

`lingxi-pinyin` 的静态表定义音节 id；打开文件时把静态表哈希与 Header 的 `syllable_hash` 比对，不一致则加载失败。`SYLL` 节是给工具和人看的清单。

`SLOT.flags` 位定义（2026-09-20 修订）：bit0 `INFERRED`，读音由字表推得（如 tencent 无注音条目）；bit1 `AMBIGUOUS`，推音时含多音字且未被短语表覆盖。引擎 v1 不读这两位，只供工具与报告。

### 6.3 查询语义（`lingxi-dict`）
- 查询输入是位置序列，每个位置一个 `SyllableSpec { lo: u16, hi: u16, full: bool }`；完整音节 `lo == hi`。
- 在 `KIDX` 上按位置逐级二分收窄：前面位置全部完整时区间连续；某位置是区间时，在当前区间内按实际出现的音节分块跳查，每块二分出块尾。区间条数 ≤ 48 时改线性扫描。
- 返回槽范围的迭代器；调用方按 `unigram_logp_q` 取前 N。
- 多词库：`&[&Dictionary]` 逐个查询后合并，来源无关（2026-09-24 修订（分期 4）：未实现，由引擎侧 `Lexicon { base, user }` 取代，只有 base 与 user 两槽，§7.5）。
- 前缀查询（2026-09-23 修订（分期 3.5），`lookup_prefix.rs`）：`lookup_prefix(specs, limit) -> Vec<WordId>` 返回键长 > `specs.len()`、且前 `specs.len()` 个位置依次落在各自区间内的词，按 `unigram_logp_q` 降序（同分按词 id 升序）取前 `limit` 个。`KIDX` 按音节 id 序列字典序排序（§6.2），以某前缀开头的键（含与前缀等长的键本身，它排在最前）是一段连续区间，所以沿用 `lookup` 的逐级二分收窄，收窄完 `specs.len()` 个位置后在该段内跳过等长的键即得。本期只对全 `Exact` 路径调用（§7.3 词补全）；签名不限制区间 spec，含区间 spec 时会退化为多块扫描，函数注释写明。

### 6.4 语言模型语义（`lingxi-lm`）
- 构建期：`P(w|v) = λ·P_ML(w|v) + (1-λ)·P(w)`，λ 记在 `META`；对数概率量化到 u16，范围 [-20, 0] 奈特。
- 运行时：`bigram(v, w)` 在 `BOFF[v]..BOFF[v+1]` 段内二分 `next == w`；未命中返回 `None`，调用方退到 `SLOT` 的一元概率加回退惩罚。
- `successors(v, limit)`：扫描该段取概率最高的前 `limit` 条，供联想。

### 6.5 体积估算

| 数据 | 估算 |
|---|---|
| `base.lx` 词库五节 | rime-ice 190 万行去重后约 150 万条，全量约 33MB，超预算；先按权重与一元计数把三字以上低频词裁到约 60 万条，约 16MB |
| `base.lx` 二元两节，250 万对 | 约 15MB |
| `base.lx` 合计 | 约 31MB，预算 40MB |

`base.lx` 不进安装包，40MB 预算主要约束下载与磁盘。若裁到 60 万条让留出集字准确率下降超过 1 个点，允许把预算放宽到 60MB，以评测数字为准。
| `seed.lx` | 约 5MB |

词条裁剪阈值与二元剪枝参数都在 `lx-build` 可调，评测决定取值。

### 6.6 内存模型
- 只读映射按需换页，未访问页不进 RSS。匿名内存只有 DAG、词图、`SpanCache`、束、学习表。
- 未验证假设：iOS jetsam 的 `phys_footprint` 不计干净的文件映射页。iOS 宿主子项目用几十行 spike 实测（2026-09-21 修订：原「第三子项目」）；若不成立，退路是 `seed.lx` 级别的小词库常驻加热节映射，格式不变。

## 7. 转换流水线与引擎 API

### 7.1 输入前端（`lingxi-pinyin`）
- `InputScheme::QuanPin | ShuangPin(Scheme)`。`Scheme` 表驱动：声母键表、韵母键表（一键可对应多个韵母）、零声母规则。v1 只带小鹤表（附录 A）。
  - 2026-10-02 修订（多双拼方案）：本条与代码中的 `ShuangPin(&'static Scheme)` 被 [多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) 替代，改为 `InputScheme::QuanPin | DoublePinyin(DoublePinyinScheme)`：`DoublePinyinScheme` 是不可变句柄（内置 `Xiaohe` / `Ziranma` / `Microsoft` / `Sogou` 或 `Custom(Arc<CompiledDoublePinyinTable>)`），无全局 registry；`InputScheme` 失去 `Copy`、保留 `Clone`。解码结果仍是 canonical 音节 id 与 `SyllableSpec`，下文「下游不知道双拼存在」、模糊音与邻键纠错规则不变；无效键对与 unsupported 音节返回空边、不回退全拼。
- 双拼解码：两键一音节，`(声母键, 韵母键)` 展开为候选音节，按音节表过滤，方案设计保证过滤后唯一；结尾单键是半音节（声母区间）。解码结果与全拼同为 `SyllableSpec` 序列，下游不知道双拼存在。
- 全拼：不预先定死切分。在按键偏移上建**音节 DAG**：从每个偏移出发，trie 给出所有合法完整音节边与前缀边（声母简拼、半音节）；撇号强制边界。
- 无法解释的按键（如全拼开头的 `i`、双拼无效键对）产生占位边，两种方案统一长度 1，文本为原始字母；只在某个按键偏移没有任何真实入弧时才加（2026-09-20 修订（计划 3）：原写双拼一对；双拼的末尾半音节边随时能重新对齐，「一对」反而需要对齐状态，`placeholder_len` 随之删除）。
- 边的拼写类型（2026-09-23 修订（分期 3.5））：`Edge { len, spec }` 增加 `kind: SpellingKind`，五种：`Exact`（完整音节）；`Abbrev`（声母简拼，含双拼末尾单键）；`Partial`（末尾非声母的半音节，如 `xia` 作 `xiang` 的前缀，只走 tail 束，行为同分期 3）；`Fuzzy`（模糊音替换后的完整音节）；`Correction`（邻键纠错后的完整音节）。`SyllableSpec` 不变，查词逻辑不感知 kind。
- 路径拼写统计（2026-09-23 修订（分期 3.5））：`lingxi-engine::dag::SpanPath` 增加 `spelling: SpellingStats { abbrev, partial, fuzzy, correction: u8, exact_keys: u8 }`：前四项是路径上各类边的条数，`exact_keys` 是 `Exact` 边消耗的键数；边加入路径时累加。`spelling.is_exact()`（四项条数全为 0）取代 `Arc.exact: bool`，后者退役；弧带其所在格子的 `SpellingStats`。占位弧的 `SpellingStats` 全 0，不计精确键数，也不参与拼写惩罚（§7.2）。
- 模糊音（2026-09-23 修订（分期 3.5））：`lingxi-pinyin/src/fuzzy.rs` 静态表 11 条规则，规则名 `z_zh`、`c_ch`、`s_sh`、`n_l`、`f_h`、`r_l`、`an_ang`、`en_eng`、`in_ing`、`ian_iang`、`uan_uang`。每条按「音节文本改写 → 查音节 id」预展开为 `fuzzy_of(id, mask)`：返回该音节在掩码所开规则下的全部对应音节，关系双向，结果都是合法音节且不含自身。规则作用在音节 id 上，全拼与双拼共用：`edges_at` 与 `decode_pair` 产出 `Exact` 边后，按掩码为每条 `Exact` 边追加同长度的 `Fuzzy` 边（`Abbrev`、`Partial` 边不做模糊展开）。掩码来自 `EngineConfig` 的 11 个 0/1 可调项，名为 `fuzzy_` 加规则名（`fuzzy_z_zh` … `fuzzy_uan_uang`），默认全 0。
- 邻键纠错（2026-09-23 修订（分期 3.5））：`lingxi-pinyin/src/keyboard.rs` 是 QWERTY 同排邻键表（每键的同排左右相邻键，关系对称）。全拼：开启时 `edges_at` 对当前切片的每个键位逐一试邻键替换，每次只替换一个键，替换后的切片构成完整音节才产出 `Correction` 边（长度同切片）；每条音节路径最多含 1 条 `Correction` 边，由 `dag::paths_from` 计数截断。双拼：机制相同，对 `decode_pair` 的两键各试一次邻键替换。开关 `correction_enabled` 可调，全拼与双拼默认都为 0（2026-09-23 修订（分期 3.5）：写计划时的参考评测显示默认开在当前 bigram 模型下维基全拼净损约 0.6pp、干净集损 0.23pp、p99 约 3 倍，故默认关；机制与开关保留）。「全拼纠错收紧为只试声母位」作为可选后备列在 §13。
- 增量（2026-09-23 修订（分期 3.5））：`Fuzzy`、`Correction` 边和 kind 标注都只依赖本边覆盖的按键，节点 j 仍只依赖前 j 个键，`lattice_prop` 的不变量不变。
- 取舍（2026-09-23 修订（分期 3.5））：kind 挂在边上而非 `SyllableSpec` 上。代价是将来若要「按拼写类型查不同词库」，需在 arcs 层再判一次 kind；本期不为此预留。

### 7.2 词图与束搜索（`lingxi-engine::lattice`，2026-09-20 修订（计划 3）：原名 `sentence`）
- 拼写可信度的取舍（2026-09-23 修订（分期 3.5））：librime 的简拼处理有两层（只学设计）：软的一层给每条边带可信度惩罚、沿路径累加；硬的一层在整张图建完后，若存在覆盖整个输入的全拼路径，就删去简拼边。硬剪枝依赖未来按键，违反「节点 j 只依赖前 j 个键」的增量不变量（`lattice_prop`）。本引擎只做软惩罚 + 端点分层（方案 1）：拼写惩罚进转移分，全精确路径在束内同分时优先，整句与前缀候选在输出端分层（§7.3）。硬剪枝（方案 2）不做；「末节点过滤」（方案 3：frame 时若末节点束存在全精确路径，整句候选剔除含简拼的路径）不建，列为 §13 的第一后备。代价：束按末词合并，含简拼的路径理论上可能挤掉同末词的全拼路径，靠惩罚使其罕见，由 eval 验证。词补全与纠错在增量下都安全：补全只在末节点计算、只作候选；纠错在同一格子内替换按键。
- 节点是按键偏移 0..=n。格子 = (起点, 音节路径)，路径长度 ≤ 8 音节；每个起点最多枚举 64 条路径，长音节优先。
- 每格查词库的取词数按格子的拼写类型定：全 `Exact` 取 6；含 `Abbrev` 或 `Partial` 取 20（不论是否同时含 `Fuzzy`/`Correction`）；其余（含 `Fuzzy`/`Correction`，已是完整音节）取 6；常数名 `ABBREV_SPAN_CANDIDATES` 保留，`arcs.rs` 改表驱动（2026-09-23 修订（分期 3.5）：原写「每格取前 6 个词，简拼格子取前 20」）。结果进 `SpanCache`，键是 (起点, 音节路径)，一次合成内不失效，合成结束清空。经 `Lexicon::lookup` 查词时，base 部分按上述取词数（6 / 20）截断，user 部分全部追加、不参与截断；用户词在词图里的一元分 = `USER_UNIGRAM_FLOOR + weight(text)`（2026-09-24 修订（分期 4））。
- 每节点保留束宽 8 条部分路径 `{ score, back: (prev_node, prev_idx), arc }`，`arc` 含词 id、起点、拼写统计 `spelling: SpellingStats` 与音节边界（供 preedit 与 explain；2026-09-23 修订（分期 3.5）：`spelling` 取代原「是否全精确音节」）。同一节点按末词合并（Viterbi merge）：同一 `word_id` 只留最高分，再取前 8；排序全确定（2026-09-20 修订（计划 3）：bigram 下未来只看末词，不合并会让 8 个槽被同词不同历史占满）。
- 精确键数与束内排序（2026-09-23 修订（分期 3.5））：`PartialPath` 增加 `exact_keys: u16`（路径上 `Exact` 边覆盖的键数，对应 librime 的 `quality_len`），随弧累加。束内排序由原 `(score desc, word_id asc, prev_idx asc)` 改为 `(score desc, exact_keys desc, word_id asc, back asc)`，`back` 即 `(prev_node, prev_idx)` 按字典序比较；`exact_keys` 只在分数相等时起作用。合并键不变，仍是末词。
- 转移分：静态 bigram（首词查 `SSUC`），未命中用一元加回退惩罚 -4.0；无语言模型的 `Base`（如 `sample.tsv`）退化为一元对数概率，只用于测试状态机与排序规则，不测准确率（2026-09-20 修订（计划 3））；再与个人 n-gram 插值 `P = (1-μ)·P_static + μ·P_personal`，`μ = c/(c+K)`，K = 8，封顶 0.5。个人三元用绝对折扣 0.75 回退到二元，二元按 0.8 与一元插值。个人插值细则见 §8.2：c 取前词计数 c(v)，在概率域混合 `ln((1−μ)e^base + μ·P)`，前词从未见过时不插值；首词上下文为句首（`Context::Start`）时，个人 n-gram 的前词取保留记号 `<s>`（§8.2），与前词已知时同一套插值（2026-09-24 修订（分期 4，句首上下文）：原为句首只用静态分、不插值，句首的个人学习因此永不生效）；用户词 id 在 `lingxi-lm` 查不到，自然回退为「一元 + 回退惩罚」，其一元分为 `USER_UNIGRAM_FLOOR + weight(text)`；整句 Viterbi 里 base 词不加 weight；个人三元 v1 只记录与落盘、不接入打分（`Context` 只有一个前词），三元插值与前二词上下文停放分期 5（§13）（2026-09-24 修订（分期 4））。
- 拼写惩罚（2026-09-23 修订（分期 3.5））：转移分仍只在 `scorer.rs` 定义。`Scorer::spelling_penalty(&SpellingStats) -> f32` = `abbrev × ABBREV_PENALTY + partial × PARTIAL_PENALTY + fuzzy × FUZZY_PENALTY + correction × CORRECTION_PENALTY`；`transition(ctx, word)` 改为 `transition(ctx, &Arc)`，返回 `breakdown.score + spelling_penalty(&arc.spelling)`；`Transition` 增加 `spelling: f32`，`explain` 每弧多一行「拼写惩罚」。默认值（2026-09-23 修订（分期 3.5 终值））：`ABBREV_PENALTY` ≈ ln 0.03 = −3.5，`FUZZY_PENALTY` ≈ ln 0.25 = −1.4（2026-09-24 修订（分期 4）：R1 新分层下重扫，终值 −1.4，见 docs/eval/2026-09-24-phase-4.md；原为 ln 0.5 ≈ −0.69），`PARTIAL_PENALTY` ≈ ln 0.05 = −3.0，`CORRECTION_PENALTY` ≈ ln 0.05 = −3.0；四个常数进 `constants.rs` 与 `TUNABLES`，终值由分期 3.5 扫参定（§4、附录 B，`docs/eval/2026-09-23-phase-3-5.md`；brainstorm 初值为简拼 / 模糊 −0.69、半音节 −3.0、纠错 −4.6）。惩罚按音节条数线性累加；非线性惩罚需要位置信息，本期不留，AI 重排走 `SentenceScorer`。
- 三元上下文靠回指近似：取前驱的前驱作前二词，不扩状态。
- 增量：节点 j 的束只依赖前 j 个键与首词上下文。追加键只算新节点（对每个起点 i<j 枚举恰好落在 j 的音节路径，查词后从节点 i 的束转移）；退格丢最后节点；部分上屏、上下文变化或 `reset` 整体重放。分期 3 就按此结构实现，`SpanCache` 与 `bench` 留分期 5；性质测试保证逐键结果等于整体重算、且节点 j 在全序列上算再过滤等于在前缀上算（2026-09-20 修订（计划 3）：原计划增量在分期 5，先做全量再改增量是把核心循环写两遍）。
- 占位边分 -30.0，保证路径总能走通；占位弧不参与拼写惩罚（2026-09-23 修订（分期 3.5））。
- 首词上下文：本次合成已上屏段的末词，否则引擎记住的上一次上屏末词；两者都没有时用 `SSUC`（`<s>` 后继）；`reset()` 清空（2026-09-20 修订：补 `<s>`）。两者都没有时个人 n-gram 同样以 `<s>` 为前文：静态分查 `SSUC`，个人分查 `personal_log_prob(["<s>"], 词)`；句首占位弧不改前文，其后的首个词仍按句首打分（2026-09-24 修订（分期 4，句首上下文））。
- 输出前 K = 3 条全覆盖路径，按文本去重，全部进候选列表（§7.3 第 1 条），这 K 条也是（lingxi-ai 的）`SentenceScorer` 的输入集合（2026-09-23 修订（方向）：原写「分期 4 的」）；`explain` 另列落选路径（2026-09-23 修订（分期 3.5）：原写「只有第一条进候选列表，其余只供 `explain` 与 `SentenceScorer` 重打分」）。

### 7.3 候选组装
2026-09-27 修订（B 批，同文本用户词身份）：整句仍先评分、按文本取 K = 3 条并按 R1 分层；在组装时，对至少两条词弧组成、每条弧均为 `Exact`、无 `Raw` 且覆盖全部剩余键的整句，依次拼接各弧的规范音节键。若当前可见用户词典中存在同规范键、同文本的用户词，则在整句原位置输出该用户词 id 的 `Static/Word` 候选，键覆盖与预编辑边界仍取原整句。之后按文本去重，前缀层不再重复该文本。`Fuzzy`、`Correction`、`Abbrev`、`Partial` 或 `Raw` 路径不触发；同字异音不触发；单词弧仍按既有退化规则处理。本段收窄下文“每条为 `Sentence`/`Owned`”的旧描述，不改变整句评分、R1、R2/R3 或补全次序。详见 [B 批设计](2026-09-27-candidate-identity-design.md)。
总序（2026-09-23 修订（分期 3.5），`candidates/assemble.rs`）：整句 K 条 → 前缀与补全统一归并 → 按文本去重 → 截到 `MAX_CANDIDATES`（2026-09-24 修订（分期 4）：原写「整句 K 条 → 前缀词（覆盖键数降序，同覆盖内第一层先于第二层，与分期 3 相同）→ 补全词 → 按文本去重 → 截到 `MAX_CANDIDATES`」；补全段落式拼在全部前缀词之后，进不了首页，故并入归并，裁决 R2）。分期 3.5 前只取最优整句一条、无补全。
- 统一归并键（2026-09-24 修订（分期 4），裁决 R2、R3）：前缀候选与补全候选按 `(覆盖键数 desc, 完整匹配 desc, 全 Exact desc, 用户词 desc, 转移分 desc, 词 id asc)` 一次排序。「完整匹配」前缀词为是、补全词为否（补全词的音节键长于已输入部分）；「全 Exact」即 `spelling.is_exact()`；「用户词」项定义为 `is_user(id) && all_exact`（`lingxi-engine::lexicon::is_user`，§7.5），即用户词优先只在第一层。补全的覆盖键数是全部剩余键数，于是补全紧跟同覆盖键数的完整词之后、先于覆盖更短的词。
1. 整句 n-best：§7.2 输出的 `SENTENCE_ALTERNATIVES` = 3 条全覆盖路径按文本去重后全部进候选，先按「不含简拼与半音节」分层（`abbrev + partial == 0` 为第一层），层内按分数降序；模糊音与纠错句与全精确句同在第一层，只靠拼写惩罚（§7.2）比分（2026-09-24 修订（分期 4），裁决 R1：原写「按 `(exact_keys desc, score desc)` 排序，于是全精确整句先于含简拼、半音节、模糊音或纠错的整句」——`exact_keys` 只数 `Exact` 边，模糊音与纠错句因此排在同层任何全精确句之后，见 §13。实现：`lattice::Trace` 与 `Sentence` 增加 abbrev、partial 条数的累加字段，排序键换成分层字段；黄金用例按新规则翻转并改名为 `fuzzy_z_zh_sentence_ranks_by_score_against_an_exact_rival`、`one_neighbor_key_typo_sentence_ranks_by_score_against_an_exact_rival`（原名 `fuzzy_z_zh_sentence_stays_in_tier_behind_an_exact_rival`、`one_neighbor_key_typo_sentence_stays_in_tier_behind_an_exact_rival`，2026-09-24 修订（分期 4））；新分层下重扫 `fuzzy_penalty` 与 `correction_penalty`，终值回写 `constants.rs` 与附录 B）（2026-09-23 修订（分期 3.5）：原只取最优一条）。整句路径里的用户词不加结构优先，只靠个人插值分（§8.2）（2026-09-24 修订（分期 4），裁决 R3）。每条为 `Sentence`/`Owned`；若是单个词库词，退化为 `Static` 并与下面去重；若全是占位弧，为 `Raw`/`Owned`（原字母），让空格也能把无法解释的输入上屏（2026-09-20 修订（计划 3））。这 K 条就是 `SentenceScorer` 的输入集合，代码在接缝位置注释标明。
2. 前缀候选：从剩余按键起点出发的每条音节路径查词，逐级缩短至单字；分两层：第一层是路径上全部为 `Exact` 边的词，第二层是含 `Abbrev`/`Partial`/`Fuzzy`/`Correction` 边的词（2026-09-20 修订：全拼 `xian` 时「西安」「线」排在「想」前；分期 3 实现）。覆盖最长前缀的词优先，同覆盖键数内第一层先于第二层，层内按 `(转移分 desc, 词 id asc)` 排序，即排序键为 `(覆盖键数 desc, 是否全 Exact desc, 用户词 desc, 转移分 desc, 词 id asc)`；转移分与 §7.2 同一套，已含拼写惩罚（前词取首词上下文：命中 bigram 用 bigram，否则一元 + 回退惩罚；分期 4 再加个人权重——2026-09-24 修订（分期 4）：已落实为个人 n-gram 插值与用户词一元分，§8.2）（2026-09-20 修订（计划 3）：原写「一元 + 上下文 bigram（有则加）」，命中与未命中不可比，改为同一套分数；2026-09-23 修订（分期 3.5）：排序键不变，分层判断改读 `spelling.is_exact()`，第二层扩展到含 `Fuzzy`/`Correction` 边的词，转移分含拼写惩罚）。用户词优先（2026-09-24 修订（分期 4），裁决 R3：原键无「用户词 desc」）：学 librime 的两条排序规则（只学设计）——「用户词同长优先」落在同覆盖键数的第一层内，用户词先于非用户词；「纠错候选失去优先权」：经 `Fuzzy`/`Correction` 边到达的用户词落第二层且不享有用户词优先（2026-09-24 修订（分期 4）：初稿写「不再享有用户词优先」，未把用户词项定义为 `is_user && all_exact`）。前缀候选里 base 词的转移分另加 `weight(text)`，用户词的转移分已含 weight、不再加（§8.2 用途 (b)，2026-09-24 修订（分期 4））。前缀候选与补全在输出前按上文统一归并键合并。
3. 补全词（2026-09-23 修订（分期 3.5））：见下文「词补全」；2026-09-24 修订（分期 4），裁决 R2：补全不再段落式排在全部前缀词之后，而是以「完整匹配 = 否」并入上文统一归并。
4. 按文本去重（整句、前缀、补全之间也去重，先出现者保留）。首帧最多 `MAX_CANDIDATES` = 64 条；`candidates(offset, limit)` 分页取更多。
- 词补全（2026-09-23 修订（分期 3.5），`candidates/completion.rs`）：只在输入末尾计算。触发条件：末节点的束中存在一条从剩余按键起点（偏移 0）出发、不含占位弧、每条弧都全 `Exact`、音节总数 ≥ `COMPLETION_MIN_SYLLABLES`（2）的全覆盖路径。只取其中分数最高的一条，以它的音节序列（各弧音节依次拼接）调 `lingxi-dict::lookup_prefix`（§6.3），取 `COMPLETION_CANDIDATES`（4）条。补全候选为 `Static`，`kind = CandidateKind::Completion`，`key_span` = 全部剩余键数。补全词不进整句、不进词图。补全只查 base 词典（v1），不查用户词典（2026-09-24 修订（分期 4））。补全在统一归并键里的「转移分」与前缀词同一套，即 §7.2 的 `Scorer::breakdown`：前词取首词上下文，`SpellingStats` 取触发补全那条全 `Exact` 路径的统计（拼写惩罚为 0）；再加上 base 词的 `weight(text)` 加成（与前缀候选里的 base 词一致，§8.2 用途 (b)；2026-09-24 修订（分期 4）：原写只到 `Scorer::breakdown`，未写 weight 加成），即补全在归并里的排序分与前缀词完全相同；补全之间按这个分数排序，不再按 `lookup_prefix` 的一元次序（2026-09-24 修订（分期 4）：原写无定义，补全沿 `lookup_prefix` 返回的次序排列；取哪 `COMPLETION_CANDIDATES` 条仍由 `lookup_prefix` 决定）。本期 `lookup_prefix` 只对全 `Exact` 路径开放（含区间 spec 会退化为多块扫描），签名不作限制，注释写明。取舍：补全只查最高分一条路径，多路径补全等 `SpanCache`（分期 5）。
- 单次合成按键上限 48（含已上屏段的键），超出的字符忽略并在 `Frame` 里标记。

### 7.4 上屏流程
2026-09-27 修订（B 批）：§7.3 命中的同文本用户词按一个显式点选的 `SegmentSource::User(id)` 段上屏；`last_commit` 指向该用户词，`Commit.joined = None`。句首记 `<s> → 用户词`，有前词时记 `前词 → 用户词`，热度按显式点选增加 2 份。学习关闭时仍能选该候选，但不调用 `on_commit`。未命中的整句继续逐弧展开。
- `Select(i)` 选中全覆盖候选：`Frame.commit = Some(已上屏段文本 + 候选文本)`，合成清空，引擎记住末词（`Static` 是词本身，整句取末弧的词，以占位弧结尾或 `Raw` 记无；2026-09-24 修订（分期 4）：记为 `last_commit: Option<LastWord { id, text, syllables }>`，原写 `last_commit_word`，§8.1「id 稳定性」），调用 `Learner::on_commit`（分期 4；分期 3 只留调用点）。`i` 越界回显当前状态（2026-09-20 修订（计划 3））。
- 上屏回调（2026-09-24 修订（分期 4）：原写「调用 `Learner::on_commit`」，参数为段切片加前文）：挂了 learner 且学习开启（`set_learning(true)`，默认）时，全覆盖上屏以一个 `Commit`（§8.1）调用 `Learner::on_commit(&Commit)`：`segments` 是已上屏段依次加本次候选段；`selected` 按候选来源定（`Word` / `Char` / `Completion` 为 `true`，含 `Space` 选中第 0 位；`Sentence` 为 `false` 并展开成逐词段，单词库词退化成 `Static` 的整句按 `Word`，占位弧段为 `Raw`），各段 `syllables` 取 `key_of` 规范键；`context` 是 `last_commit` 的文本，作为个人 n-gram 的前文；`last_commit` 为空（引擎新建、`reset()` 后、上次上屏以占位弧或 `Raw` 结尾、`Enter` 上屏时留有原始字母、末词重解析失败）时 `context = None`，表示句首——与打分侧 `Context::Start` 是同一条件——学习层据此以 `<s>` 起链（§8.2）（2026-09-24 修订（分期 4，句首上下文））；`joined` 由引擎按建词规则填充（§8.1）。每次正向上屏 learner 的逻辑 tick 加一（§8.3）；`on_commit` 之后引擎检查 `user_words_epoch()`，变化则重解析末词 id（§8.1）。学习关闭时不调 `on_commit`、不推进 tick，用户词仍可查。无 learner 时行为与分期 3.5 逐字节相同。
- 选中部分候选：追加到已上屏段 `{text, last_word, keys, syllables, source}`，剩余按键以该词为上下文重放（2026-09-24 修订（分期 4）：原写 `{text, last_word, keys}`；`composition::Segment` 补音节 id 序列与来源，供 `CommittedSegment`）。
- 选中补全候选（2026-09-23 修订（分期 3.5））：`Engine::select` 对 `Completion` 按「覆盖全部剩余键」处理，走与全覆盖候选相同的上屏路径：`Frame.commit = Some(已上屏段文本 + 补全词文本)`，合成清空，引擎记住补全词的 `word_id` 为末词；`Learner::on_commit` 的调用点（分期 4 注释处）不变。将来 `CommittedSegment.source` 可区分补全来源，本期只在 `CandidateKind` 上区分（2026-09-24 修订（分期 4）：已落实，补全段为 `SegmentSource::Completion`、`selected = true`）。
- `Space` 等于 `Select(0)`（无候选回显）；`Enter` 上屏「已上屏段文本 + 剩余原始字母」（合成为空回显），不调用 `on_commit`、不推进 tick，即使已有部分点选段（2026-09-24 修订（分期 4））；`Backspace` 在有剩余按键时删一个键，剩余按键为空且有已上屏段时恢复上一段（其键回到剩余按键，上下文回退）；`Escape` 清空合成不上屏、不清引擎记住的上次上屏末词，`reset()` 两者都清（2026-09-20 修订（计划 3））。
- `predictions(limit)` 返回当前上下文词（本次合成末段末词，否则上次上屏末词）的 bigram 后继，`Static` 候选、`key_span` 为 0；无语言模型或无上下文词返回空；不依赖合成是否为空，何时展示由宿主决定（2026-09-20 修订（计划 3））。
- preedit 格式：已上屏段各成一个 `Committed` 段；剩余按键按最优整句路径的音节边界分 `Pending` 组，组间空格（全拼即按音节分组的原始字母，双拼即两键一组的原始键）；占位弧显示为 `Raw`。整句路径必然全覆盖，不再有「未匹配尾部」（2026-09-20 修订（计划 3））。

### 7.5 引擎 API
2026-09-27 修订（B 批）：`Lexicon::find_user(syllables, text) -> Option<WordId>` 只查当前可见用户词典中的规范键和文本，返回带高位标记的 id；不能以先查 base 的 `Lexicon::find` 代替。公开 `Candidate`、`Learner` 类型与 `Engine` 方法签名保持不变。

```rust
pub struct Engine { /* base, config, composition, lattice, last_commit, learner, learning, dirty, reset_pending, user_epoch */ }
// 2026-09-24 修订（分期 4）：原写 last_commit_word；last_commit: Option<LastWord { id: WordId, text: String, syllables: Vec<u16> }>
impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Self;
    pub fn with_learner(self, learner: Box<dyn Learner>) -> Self;
    pub fn handle(&mut self, event: KeyEvent) -> Frame;
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>;
    pub fn predictions(&self, limit: usize) -> Vec<Candidate>;
    pub fn explain(&self) -> Explain;   // 中选路径逐弧分数拆解 + ≤5 条落选全覆盖路径（2026-09-20 修订（计划 3））
    pub fn reset(&mut self);
    pub fn persist(&mut self) -> Result<(), Error>;   // 2026-09-24 修订（分期 4）：唯一落盘入口，委托 Learner::persist；无 learner 时 Ok(())
    pub fn set_learning(&mut self, enabled: bool);    // 2026-09-24 修订（分期 4）：默认开；关时不调 on_commit、不推进 tick
    pub fn persist_hint(&self) -> bool;               // 2026-09-24 修订（分期 4）：= learner.persist_hint() || reset_pending，与 Frame.persist_hint 同值；reset() 签名不变
    pub fn last_commit(&self) -> Option<&LastWord>;   // 2026-09-24 修订（分期 4）：只读，测试用（§8.1「id 稳定性」）
}
pub enum KeyEvent { Char(u8), Backspace, Space, Enter, Select(u16), Escape }
pub struct Frame {
    pub preedit: Vec<PreeditSegment>,   // { text: String, kind: Committed | Pending | Raw }
    pub candidates: Vec<Candidate>,
    pub commit: Option<String>,
    pub has_more: bool,
    pub truncated: bool,
    pub persist_hint: bool,             // 2026-09-24 修订（分期 4）：宿主看到为真就调 persist()，§8.3
}
pub struct Candidate { pub text: TextRef, pub key_span: u16, pub kind: CandidateKind }
pub enum TextRef { Static { word_id: u32 }, Owned(String) }
pub enum CandidateKind { Sentence, Word, Char, Raw, Completion }   // Completion：2026-09-23 修订（分期 3.5）
// 2026-10-02 修订（多双拼方案）：新增唯一方案切换入口 `Engine::set_scheme(InputScheme) -> Frame`——行为相同（`same_behavior`）为真正 no-op：保留当前句柄与全部状态、不安装调用方句柄、返回当前帧；行为不同清除整个未提交 composition 及其派生的 lattice、preedit、候选，保留 last_commit、词典、学习数据，不调用 reset()；EngineConfig 随 InputScheme 失去 Copy。见多双拼 spec §8
pub struct EngineConfig { scheme: InputScheme, beam_width, span_candidates, abbrev_span_candidates, max_candidates, /* 其余见附录 B */ }
// 2026-09-23 修订（分期 3.5）：EngineConfig 新增 abbrev_penalty、partial_penalty、fuzzy_penalty、correction_penalty、
// correction_enabled、fuzzy_z_zh … fuzzy_uan_uang（11 项）、completion_min_syllables、completion_candidates
// 2026-09-24 修订（分期 4）：EngineConfig 与 TUNABLES 新增 user_unigram_floor
// 2026-09-20 修订（计划 3）
pub struct Explain { pub chosen: Vec<ArcTrace>, pub losers: Vec<(String, f32)> }
pub struct ArcTrace { pub text: String, pub key_range: (u16, u16), pub unigram: f32, pub transition: f32, pub spelling: f32, pub total: f32 }
// 2026-09-23 修订（分期 3.5）：ArcTrace 增加 spelling（该弧的拼写惩罚）；transition 为含拼写惩罚的转移分
```

- `Base` 由路径打开：`Base::open(path) -> Result<Base, Error>`。引擎一次只持有一份；宿主换数据时重建引擎。
- 学习接线（2026-09-24 修订（分期 4））：`Engine::with_learner(Box<dyn Learner>)` 挂上学习层（§8.1）；不挂时引擎行为与分期 3.5 逐字节相同。学习数据目录由宿主在 `FileLearner::open(dir, config)` 构造时注入（加载入口），`Engine::persist()` 是唯一落盘入口；二者之外无文件 I/O。
- 宿主契约（2026-09-24 修订（分期 4））：`persist()` 不属于 Track A，宿主只在空闲或停用时调用、不在按键处理中调用；`Frame.persist_hint` 为真时在下一个空闲点调 `persist()`；宿主在切换上下文调 `reset()` 后应检查 `Engine::persist_hint()`，为真即调 `persist()`；输入法停用与进程退出时不看 hint、必调 `persist()`；密码框与安全输入场景调 `set_learning(false)`，离开后恢复。`persist()` 失败只返回错误，内存表照旧，至少再过 `PERSIST_EVERY_COMMITS` 次上屏才再次提示（§8.3）。
- 用户词 id 与统一视图（2026-09-27 修订（C 批））：`WordId` 仍为 `u32`。`USER_WORD_TAG = 0x8000_0000` 包装用户词本地 id；`DELTA_USER_TAG = 0x4000_0000` 区分快照与增量，二者低 30 位均为索引且小于 `0x4000_0000`。`user_index` 去掉最高位并保留完整 31 位本地 id，`is_delta_user` 检查次高位。`UserLexicon` 对象安全，提供 `lookup(&[SyllableSpec]) -> Vec<u32>`、`text(u32) -> Option<&str>`、`key_of(u32) -> Option<Vec<u16>>`、`find(&[u16], &str) -> Option<u32>`；`Dictionary` 实现该接口。`Lexicon { base: &Dictionary, user: Option<&dyn UserLexicon> }` 保持 base 与 user 两类来源；base 查词、截断与补全规则不变，user 内部可含快照和增量索引。`lookup` 只返回规范、可见、去重的用户本地 id，增量版本优先；`find_user` 只查可见用户词。`lingxi-lm` 对用户 id 回退为一元 + 回退惩罚。
- `TextRef::Static` 供宿主子项目（FFI）零拷贝（2026-09-21 修订：原「第三子项目」）：Swift 端从 mmap 基址加 `SLOT[word_id]` 的偏移读文本。合成整句必然是新字符串，走 `Owned`。
- 每个 crate 的可调常数集中在该 crate 的 `constants.rs`，魔数不散落别处；引擎常数在 `lingxi-engine/src/constants.rs`（2026-09-20 修订（计划 3）：不另建 `ranking/` 目录），`EngineConfig` 可覆盖，`EngineConfig::set(name, value) -> Result<(), Error>` 承接 CLI `--tune 名=值`，未知名字报错并列出合法名。开关项（`correction_enabled` 与 11 个 `fuzzy_*`）以 0 / 1 设置（2026-09-23 修订（分期 3.5））。`--tune` 只覆盖引擎常数（附录 B 位置为 engine 的行），`USER_UNIGRAM_FLOOR` 属 engine、可 `--tune`；`USER_WORD_MAX_CHARS` 属 engine（建词规则由引擎判定）、不可 `--tune`（2026-09-24 修订（分期 4））；学习常数在 `lingxi-learning/src/constants.rs`，经 `LearnerConfig` 结构在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`，`eval --learn` 默认使用默认值，可通过评测专用 `--learner-config` 注入共享 K/μ（2026-09-30 修订（D 批）；见 §11.2；2026-09-24 修订（分期 4）：原写「所有可调常数集中在 `lingxi-engine/src/constants.rs`」）。
- `handle` 永不 panic、永不返回错误。

## 8. 学习与落盘（`lingxi-learning`）

2026-09-24 修订（分期 4）：本节按分期 4 的 brainstorm 整节重写。八项裁决：R1–R3 是排序规则（§7.3），R4 时间来源与宿主驱动落盘（§5.2、§8.3），R5 用户词典接入（§7.5、§8.2），R6 建词条件（§8.1），R7 权重模型（§8.2），R8 学习回归测试（§11）。作废条款在各条以「原写」记录。同日按独立审查修补（用户词 id 稳定性、建词护栏归引擎、脏标记归引擎、热度只存一份、三元停放等），修补处并入各条，改动本节初稿处记「初稿写」。

### 8.1 Learner trait 与上屏记录（定义在 `lingxi-engine`）
2026-09-27 修订（B 批）：同位采用用户词身份后的 `Commit` 恰含一个 `User` 点选段，该段规范键取用户词典。用户词 id 若在上屏后的词典重建中失效，仍沿本节既有 epoch 重解析契约处理；不新增学习字段或文件格式。

```rust
pub trait Learner {
    fn user_words(&self) -> Option<&dyn UserLexicon>;   // 用户词为空时 None
    fn user_words_epoch(&self) -> u32;              // 已发布 id 失效或映射变化时推进
    fn weight(&self, text: &str) -> f32;
    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)>; // (logp, μ)
    fn on_commit(&mut self, commit: &Commit);
    fn persist_hint(&self) -> bool;
    fn persist(&mut self) -> Result<(), LearnError> { Ok(()) }   // 引擎本身永不做文件 I/O；不重建用户词典
}
pub struct Commit {
    pub segments: Vec<CommittedSegment>,
    pub context: Option<String>,
    pub joined: Option<JoinedWord>,  // 拼接词：规则合规时引擎总是填充，不合规为 None
}
pub struct JoinedWord { pub text: String, pub syllables: Vec<u16>, pub exists: bool }   // exists 由 Lexicon::find 判定
pub struct CommittedSegment { pub text: String, pub syllables: Vec<u16>, pub source: SegmentSource, pub selected: bool }
pub enum SegmentSource { Static(WordId), User(WordId), Sentence, Completion, Raw }
pub enum LearnError { Io(std::io::Error), Persist { file: String, source: std::io::Error }, LoadBlocked { files: Vec<String> } }
```

2026-09-24 修订（分期 4）：原写 `on_commit(&mut self, segments: &[CommittedSegment], context: Option<&str>)`、`CommittedSegment` 无 `selected`、`SegmentSource { Static(u32), User, Sentence, Raw }`，且无 `persist_hint` 与 `persist`；`user_words_epoch`、`Commit.joined`、`JoinedWord` 与 `LearnError` 的形状来自同日独立审查与复审（复审前写 `Commit.new_word: Option<NewWord { text, syllables }>`，已存在时为 `None`）。`WordId` 仍是 `lingxi-dict` 的 `type WordId = u32` 别名（§7.5）。
- `user_words`：用户词典视图（§8.2），用户词为空时返回 `None`；引擎经 `Lexicon` 与 base 一起查（§7.5）。`user_words_epoch`（2026-09-28 C 批校正）：已发布 id 因隐藏、淘汰、槽复用或合并映射变化而失效时推进；纯追加且不改变旧 id、以及映射不变的维护不推进。引擎据此判断用户词 id 是否失效（见下「id 稳定性」）。`weight`：个人权重，只读计数表（§8.2）。`personal_log_prob`：个人 n-gram 概率与插值系数 μ；v1 引擎只传一个前词（`Context` 只有一个前词），三元不接入打分（§8.2、§13）；前词从未见过返回 `None`。句首时引擎传 `context = ["<s>"]`（常量 `lingxi_format::SENTENCE_START`，由 `lingxi_engine::learner` 与 crate 根重导出），不再跳过个人分；`NoLearner` 恒返回 `None`，所以无 learner 与挂 `NoLearner` 时的行为逐字节不变（2026-09-24 修订（分期 4，句首上下文））。`persist_hint` / `persist`：见 §8.3；`persist` 默认空实现。`LearnError` 随 trait 定义在 `lingxi-engine`（`lingxi-learning` 依赖 engine），`Engine::persist` 把它包成 `Error::Learning`（§10）。
- 用户词 id 稳定性（2026-09-27 修订（C 批））：快照重建前，仍可见的快照 id 不变；增量 id 仅在不会被当前合成引用时复用。删除或隐藏用墓碑屏蔽旧 id，当前合成引用仍须可解析。`on_commit` 更新源表和增量可见性，不整本重建；`persist` 引发的可见性变更推迟到合成清空。`Engine::maintain() -> Result<MaintainOutcome, Error>` 是显式合并入口，合成非空返回 `Deferred`，无变化返回 `Unchanged`，成功重建返回 `Merged`；失败保留旧视图与 epoch 并报 `Error::Learning`。仅 id 映射变化推进 epoch；合成清空后用规范键和文本重解析 `last_commit`。`settle`、`reset`、`persist` 与 `handle` 收尾不隐式整本合并。
- `Commit` 的构造（§7.4）：挂了 learner 且学习开启时，全覆盖上屏调用 `on_commit`；`Enter` 上屏原始字母不调用（§7.4）。`selected` 按候选来源定：`CandidateKind::Word` / `Char` / `Completion` 为 `true`（含 `Space` 选中第 0 位时）；`Sentence` 为 `false` 并展开成逐词段（`source = Sentence`）；单个词库词退化成 `Static` 的整句按 `Word` 处理；含占位弧的整句展开时，占位弧段为 `Raw`。`syllables` 一律取 `Dictionary::key_of(word)` 的规范音节 id（经 `Lexicon` 按 id 分派；简拼、半音节、模糊音、纠错路径上的词也取规范键，不取输入路径），整句展开的每个词段同样取 `key_of`，`Raw` 段为空。`composition::Segment` 补 `syllables` 与 `source`。`context` 是 `last_commit` 的文本，作 n-gram 前文；`None` 表示句首（§7.4）。引擎不代填 `<s>`：`Commit.context` 的类型与语义不变，句首记号只由学习层解释，`Commit` 里的文本永远是真实上屏文本（2026-09-24 修订（分期 4，句首上下文））。初稿写「`syllables` 取合成时的音节 id 路径」。
- 份数：显式点选的段（`selected = true`）记 `EXPLICIT_SELECTION_WEIGHT` = 2 份，整句顺带的词段记 1 份。空格接受整句只更新 n-gram 与各词计数（1 份），不建词。
- 建词（裁决 R6：保留原案，护栏由引擎执行）：引擎在上屏时判定——本次上屏全部段 `selected == true`、段数 ≥ 2、无 `Raw` 段、总字数 ≤ `USER_WORD_MAX_CHARS`（8）——合规时总是填充 `Commit.joined = Some(JoinedWord { text: 拼接文本, syllables: 拼接音节（各段 `syllables` 依次拼接）, exists })`，`exists` 由 `Lexicon::find(拼接音节, 拼接文本)` 判定（base 或用户词典里已有同音同字词为 `true`）；不合规为 `None`。Learner 不做任何词库查询：`exists == false` 时建词，并给新词文本在计数表记 `EXPLICIT_SELECTION_WEIGHT` 份初始热度（否则其热度为 0、立即低于隐藏阈）；`exists == true` 时已存在只计数，只给该文本记 `EXPLICIT_SELECTION_WEIGHT` 份计数。原写「只在一次上屏由两段以上部分选择组成时建词，词长 ≤ 8 字」，无「无 Raw」与「已存在只计数」两条护栏；初稿写护栏由 Learner 判定；独立审查后写 `Commit.new_word`（已存在为 `None`，拼接文本不计数），复审改为 `joined` 与 `exists`（2026-09-24 修订（分期 4））。
- 隐私开关：`Engine::set_learning(bool)`，默认开；关闭时不调 `on_commit`、不推进 tick，用户词仍可查。宿主在密码框与安全输入场景关闭（§7.5 宿主契约）。
- 无 learner 时引擎行为与分期 3.5 逐字节相同。

### 8.2 内存表
2026-09-27 修订（B 批）：可见用户词经同文本整句被选中时，计数表给该词增加 `EXPLICIT_SELECTION_WEIGHT` 份，个人 n-gram 把该词作为一个后继。隐藏词不在可见用户词典中，不能由候选身份匹配复活；仍须手动逐段点选，再按既有建词规则复活。

- 字符串驻留：文本 → u32 id，一张表（`foldhash`）。学习数据一律以文本为键（§3）。驻留表用 `Rc<str>`，让哈希键与按 id 取的文本共享一次分配；2026-09-28 修订（C 批）：每次上屏结束及维护后按引用计数回收无引用文本，待回收 id 按稳定顺序处理，槽供后续文本复用；`persist` 不压缩、不重编号。内部显式压缩辅助保留供回归验证（实现常数 `COMPACT_SLACK_DIVISOR`、`COMPACT_MIN_SLACK`，learning，不可调），同步重映射表引用但不改变可见词 id 与 epoch（2026-09-24 修订（分期 4）：原写只有「一张表」）。
- 计数表（热度只存一份，裁决 R7）：按文本记 `(heat: f32, last_tick: u32)`，base 词与用户词都记。读：`heat_now = heat · 2^(−(tick − last_tick) / H)`，`H = HEAT_HALF_LIFE`，默认 200 次上屏。写：先把 `heat` 折算到当前 tick，再累加本次份数，`last_tick = tick`。上限 5 万条，超限淘汰热度最低者，一次淘汰到上限的 99%（实现常数 `EVICT_BATCH_DIVISOR` = 100，learning，不可调），避免满容量下每次上屏都做 O(n) 扫描（2026-09-24 修订（分期 4））。原写「选择计数：id → 次数；上限 5 万条，超限整体减半并丢弃归零项」；初稿写计数表与用户词表各存一份热度。
- 个人权重：`weight(text) = min(ln(1 + heat_now), WEIGHT_CAP)`，`WEIGHT_CAP` = ln 65（即原「个人权重上限 ln(1 + 64)」），只读计数表。用途只有三处：(a) 用户词一元分 = `USER_UNIGRAM_FLOOR + weight(text)`；(b) 前缀候选排序里 base 词的转移分加 `weight(text)`（用户词的转移分已含 weight，不再加）；(c) 用户词的隐藏与淘汰。整句 Viterbi 里 base 词不用 weight，只经个人 n-gram 插值个性化；句首的首词同样经个人 n-gram（前文 `<s>`）个性化（2026-09-24 修订（分期 4，句首上下文）：原先句首不插值，句首整句只有静态分）。原写 `min(ln(1 + 次数), 上限)`；初稿写「base 词不加 weight，weight 只用于用户词一元分与排序」。
- 用户词表（2026-09-27 修订（C 批））：源表至多 2 万条，按热度与稳定键确定性淘汰。只读视图由打包快照、增量索引和墓碑组成；新建、复活、淘汰及隐藏只做局部可见性维护，下次输入即可查询。空闲时显式 `maintain()` 合并。无维护时增量层至多容纳 2 万条当前有效词，墓碑不超过上一快照的 2 万条；满界不强制合并。学习关闭时仍可查询已保存可见词。
- 个人 n-gram（2026-09-27 修订（C 批））：二元与三元合计至多 10 万，其中三元至多 4 万。新三元越过三元限额时按 `(count 升序, key 升序)` 淘汰固定小批三元；总量越限先淘汰三元，不足再淘汰二元。初值每次至多 256 条，更多超额以硬上限为先；不得全表计数减半。二元淘汰同步更新 `c(v)`、`c(w)`、`N`，存活计数不缩放。容量选择只在新键越限或批量加载时发生；加载旧 v1 按同样规则规范化。三元仍只记录和落盘，不参与 v1 打分。
- 个人 n-gram 概率定义（2026-09-27 修订（C 批）：容量策略改变，概率定义不变）：二元与三元计数为 `u32`、不带 tick，一元不另存。`c(v) = Σ_w c(v,w)`（`context_totals`）、`c(w) = Σ_v c(v,w)`、`N = Σ_{v,w} c(v,w)`，均由二元表推出。二元 `P2(w|v) = λ·c(v,w)/c(v) + (1−λ)·c(w)/N`，`λ = 0.8`；插值系数 `μ = min(c(v) / (c(v) + K), 0.5)`，`K = 8`。前词从未见过时 `personal_log_prob` 返回 `None`，不插值。三元定义为 `(u, v)` 见过时绝对折扣 `D = 0.75` 回退到 `P2`；v1 只记录并落盘三元计数，`Scorer::breakdown` 只用个人二元，三元插值与前二词上下文留待分期 5（§13）。
- 句首记号 `<s>`（2026-09-24 修订（分期 4，句首上下文））：个人 n-gram 的句首前文是保留文本 `<s>`（常量 `lingxi_format::SENTENCE_START`，由 `lingxi_engine::learner` 与 crate 根重导出，与静态语言模型的 `SSUC`、`lx-build` 语料统计的 `<s>` 同名同义）。`on_commit` 收到 `context == None` 时链以 `<s>` 起头，于是记下 `<s> → 首段` 二元与 `<s> 首段 → 次段` 三元；`context` 非空但不合规（空、含空格、制表符或换行）时仍是空链，不当句首；`Raw` 段打断链后不以 `<s>` 重起。`<s>` 只作前文、不作词：不进计数表（不计份数、没有 weight、不参与淘汰）、不进用户词表、不计入 `c(w)`；`c(<s>) = Σ_w c(<s>, w)` 取自二元表自己的合计，与其他前词同一公式，`μ = min(c(<s>) / (c(<s>) + K), 0.5)`。`<s>` 行照常计入 `N` 与 10 万转移上限，超限按 2026-09-27 C 批确定性小批淘汰。首段从此也计入 `c(w)` 与 `N`（原先句首上屏的首段不进任何二元，`c(w)` 漏计句首词）。每次句首上屏 `c(<s>)` 加一，句首 μ 在约 8 次句首上屏后即到 0.5 上限（§13）。文本恰为 `<s>` 的上屏段按 `Raw` 处理（打断链、不计数）。2026-09-26 修订（学习数据安全）：`<s>` 唯一生产定义位于 `lingxi-format::symbols`，工具 `counts::START` 是别名；正式 lx-build 导入与 vocab 读写入口拒绝文本恰为 `<s>` 的词条（§9.2），学习 TSV 读写与内存入口同样校验。一般尖括号文本合法；通用 lingxi-dict 构造 API 与手工构造的非法 .lx 不增加全词表检查。Raw 或保留标记学习段只清链，不把后段自动接到句首。
- 打分接线（§7.2）：`Scorer` 持 `Lexicon`（取代 `&Dictionary`）与 `Option<&dyn Learner>`，`Scorer::breakdown` 是唯一组合点。有个人分时 `score = ln((1−μ)·e^base + μ·e^logp) + 拼写惩罚`，即在概率域混合；`base` 是静态转移分（bigram，或一元 + 回退惩罚；用户词的一元为 `USER_UNIGRAM_FLOOR + weight(text)`）。上下文文本经 `Lexicon::text` 零拷贝取；`Context::Start` 取常量 `SENTENCE_START`（2026-09-24 修订（分期 4，句首上下文））。
- 2026-09-27 修订（C 批）：旧 10 MB 估算由满容量学习层相对无学习层的存活堆增量 ≤ 20 MiB、峰值 `phys_footprint` 增量 ≤ 40 MiB 替代；覆盖加载、首次越限、空闲合并、至少 40,000 次无维护无保存上屏。已无表或快照引用的文本须在有界步骤回收，不能只依赖成功 `persist`。旧估算与历史实测数字保留在阶段报告。2026-09-28 验收修订：批量回收后的临时待回收 id 队列最多保留 1,024 个预留槽，不因加载曾有满表条目而长期保留大数组；此收缩不改变活跃 id 与引用计数。

### 8.3 落盘

2026-09-27 修订（C 批）：`persist()` 继续从源表直接序列化全部词，包括未合并增量与隐藏词；成功保存不触发合并，文件格式仍为 TSV v1。`maintain()` 不做文件 I/O，也不解除加载阻塞；宿主在按键路径外显式调用两者。

2026-09-26 修订（学习数据安全）：完整分类、接口和恢复契约见 [学习数据安全设计](2026-09-26-learning-data-safety-design.md) §3–5；下面替代原来的非 NotFound 错误统一隔离行为。

- 时间仍由宿主驱动：逻辑 tick 每次正向上屏加一；Rust 不读时钟、不起线程。唯一加载入口 `FileLearner::open(dir: &Path, config: LearnerConfig) -> FileLearner` 永不失败，唯一落盘入口 `Engine::persist()` 委托 learner；文件 I/O 不进入按键路径。
- 查询接口：`table_sizes() -> TableSizes { user_words, counts, ngrams }`，user_words 含隐藏词，ngrams 含二元和三元；`tick() -> u32`。TSV 行级格式化函数仍公开。
- `LoadReport { skipped_lines: u32, dropped_entries: u32, corrupt_files: Vec<String>, blocked_files: Vec<LoadBlock> }`；`LoadBlock { file: String, reason: LoadBlockReason, detail: String }`；原因是 `Read(io::ErrorKind)`、`UnsupportedVersion(String)` 或 `Quarantine(io::ErrorKind)`。三种类型支持 Debug/Clone/PartialEq/Eq，LoadReport 另支持 Default，均从 learning 根导出；保留 `tsv::read::LoadReport` 路径。诊断只包含元信息，不带学习正文。
- 2026-09-28 修订（C 批）：三表流式入表顺序 counts → words → ngram，保持原内存构建的驻留 id 顺序与并列淘汰结果；加载诊断仍按 words → counts → ngram 展示。每个文件先完整读字节，后解码 UTF-8，再逐行入表。NotFound 为空表且可保存；任何其他读错误（包括读 API 返回 InvalidData）均不隔离，该表空表启动并记录 Read 阻塞。其他正常表继续加载。
- 已成功读到的非 UTF-8 内容或坏 v1 首行才尝试隔离。首行明确声明其他版本时保留原文件并阻塞：识别 `# lingxi-learning v` 后的 ASCII 数字 token（以空格/行尾结束），token 不等于 `1` 即未知版本，原样保留，不做整数解析。v1 的 tick 非法属于内容损坏。
- 隔离使用 `.corrupt`、`.corrupt.1` 等首个不存在的名字，目标存在性检查或 rename 失败均阻塞（Quarantine）；无空闲名称用 AlreadyExists。只有成功隔离才记 corrupt_files；已有副本不被顺序覆盖。单实例独占目录，跨进程名称检查/rename 竞态仍不处理。
- 合法 v1 表中的坏行跳过并计 skipped_lines；三表 tick 取成功解析者的最大值。用户词/计数文本、后继词不得为 `<s>`；n-gram 前文仅第一位允许它。写出校验与读入一致，非法写出行计 dropped_entries（仅成功保存后累加）。
- 文件格式仍是 v1：首行 `# lingxi-learning v1 tick=<u32>`，words 是音节名/文本/建词 tick，counts 是文本/heat/last_tick，ngram 是一或两词前文/后继词/次数。旧的无句首统计文件照常读入；新增句首行不需要升版。
- 保存预检：每次 persist 先清零 since_persist（既有契约），随后如 blocked_files 非空，立刻返回 `LearnError::LoadBlocked { files }`，Engine 包成 Error::Learning。在标记重建、渲染、建目录/临时文件、写入、rename、删除、累加 dropped 或压缩之前失败；全部原文件及临时/隔离副本保持。内存表、tick、epoch 不因受阻保存改变。
- 没有加载阻塞时按 counts → ngram → words 各自原子写：同目录临时文件 → sync_all → rename。不是跨文件事务，中途失败时部分文件可能已更新；旧数据与新增内存学习不能笼统称为永不丢失。
- 引擎 dirty 在成功保存后清除，失败保持；reset_pending 每次保存后清零。persist_hint 仍是 learner 的累计上屏阈值（默认 10）或 reset_pending；失败后再次提示的节奏不改。停用/退出由宿主必调 persist。
- 保护状态持续整个 learner 生命周期。输入与内存学习可继续，权限恢复也不自动解锁或在 persist 中读盘。宿主须在安全边界重新构造 learner/引擎并检查新报告；未知版本须使用兼容软件。没有内存增量合并/导出，销毁旧实例会丢弃尚未保存的新增学习，原磁盘数据保全。CLI 必须提示本会话学习未保存、需重新加载。

## 9. 数据生产

### 9.1 两份基础数据

| 文件 | 内容 | 许可 | 分发 |
|---|---|---|---|
| `seed.lx` | 8105 字全读音（`pinyin-data/kTGHZ2013.txt`，主读音取 `kMandarin_8105.txt`）加 `phrase-pinyin-data/pinyin.txt` 短语约 4.7 万条，合计约 5.5 万条；LCCC 训的小语言模型（2026-09-20 修订：原估 10 万条偏高；`large_pinyin.txt` 混有 CC-BY-SA 的 CEDICT，不用） | 数据 MIT / Unicode；语料 MIT | 随 App 打包 |
| `base.lx` | rime-ice 全量导入：`8105`、`base`、`ext`、`tencent`（按字推音）、`others` 只取「叠字」段（容错词与错音提示段不取，2026-09-20 修订）；维基加 LCCC 训的完整语言模型 | GPL-3.0-only | 宿主首启从我们的服务器下载 |

引擎一次只加载一份。宿主规则：`base.lx` 存在且校验通过用它，否则用 `seed.lx`；下载完成后重建引擎。

### 9.2 `lx-build`（Rust）
（2026-09-20 修订：子命令、读音先验、切词、一元融合按计划 2 的 brainstorm 重写）
- 子命令：`import-rime`、`import-seed`、`import-tsv`、`count`（语料统计）、`keys`（留出集按键）、`pack`、`report`。中间格式 `vocab.tsv` 五列：文本、音节、权重、读音先验、flags。
- Rime 导入器：解析 `dict.yaml` 头（`name`、`version`、`sort`、`columns`、`import_tables`，自写解析，不引 YAML 库）与正文；三列直读，缺注音列按字表推读音；权重缺省 100；同 (文本, 读音) 重复时按 `import_tables` 顺序首次出现的权重生效。声调归一、`ü→v`；映射不到音节表、超 8 音节或超 255 字节的条目丢弃并计数。
- 读音推导：先查 `phrase-pinyin-data` 短语表；未命中按字，每字取 8105 表里权重 ≥ 最高读音 5% 的读音做笛卡尔积。积大于 1 的词打 `AMBIGUOUS` 记入报告，语料一元计数低于阈值（附录 B）的不进词库。
- 读音先验：同一文本各读音的先验 = 该读音权重 / 该文本所有读音权重之和；推音词按各字权重乘积归一化；seed 的主读音先验 0.8、其余均分。语料按文本计数，落到槽时乘先验：`c(文本, 读音) = c(文本)·先验`，二元 `c(v→w)·先验(v)·先验(w)`，`<s>` 行同理。
- 切词：一元最大概率切词，两遍。第一遍以 rime 权重占比为一元先验切句，第二遍以第一遍的一元计数重切并输出最终一元与二元；句子边界用 `<s>`，其后继写 `SSUC`。多线程按分片统计后合并。留出集按键由同一切词器生成，多音字词取先验最高的读音；残余平局取先出现的并在 `keys` 输出里计数（`ties-kept`）。
- 主读音平局修正（2026-09-20 修订（计划 3））：`import-rime --primary kMandarin_8105.txt`（可选）。取声明值、忽略 `->`/`?` 校验标注（与 seed 一致）。对每个文本，只动**并列最高先验**的读音集合 T（|T| ≥ 2）：T 内每个读音按「音节与该位汉字主读音相同的位数」打分，唯一最大者得 T 总质量的 0.8，其余 T 成员均分 0.2，T 以外的读音不动；无唯一最大者保持平局并计数。在 `assign_priors` 之后对全部文本（含推音条目）跑一遍，`infer` 不改。动机：rime 8105 字表给多数多音字各读音相同权重，`vocab-base.tsv` 里 11,969 个文本先验全等（这 zhe/zhei、地、得、长、行……），既让 `keys` 尺子取错读音，也让「这」在 `zhe` 槽只拿到一半质量。
- 一元融合：`c_eff(w) = c(w) + κ·weight(w)/mean_weight`，`P(w) = c_eff(w)/Σc_eff` 写入 `SLOT`，也是二元插值的回退项。
- 剪枝：二元拆分后次数 < 3 丢弃；每前词最多 512 后继按次数取；词条裁剪：1–2 字词全留，≥ 3 字按 `c_eff` 降序保留到总数上限。
- 插值量化后打包，`META` 在第一节；同时输出 `report.md`（条数、各节体积、多音字未覆盖数、剪枝前后对比、先验拆分副本比、构建 id）与 `NOTICE`。
- 原始计数保留在 `data/generated/counts/`，不入库不随包。
- 扰动按键（2026-09-23 修订（分期 3.5），`src/commands/perturb.rs`）：`keys` 增加 `--perturb`，两种模式互斥；输出在原三列之后多一列扰动位置，同 seed、同输入、同词表输出逐字节相同。
  - `--perturb neighbor --seed N`：以 N 为种子的确定性伪随机数为每句选一个完整音节，在其中一个键位做一次同排邻键替换（邻键表与 `lingxi-pinyin/src/keyboard.rs` 相同）；只扰动全拼列，小鹤列保持原样；扰动位置列记被替换键在全拼列中的偏移（从 0 起）。
  - `--perturb fuzzy=<规则名,…>`：规则名同 §7.1（`z_zh` … `uan_uang`）；把句中命中所列规则的音节全部改写为其模糊对应音节（与引擎 `fuzzy_of` 同一张表；一个音节有多个对应音节时取音节 id 最小者），全拼列与小鹤列都按改写后的音节生成；扰动位置列记被改写音节的序号（从 0 起，逗号分隔）。
  - `Makefile` 目标 `hand-typo`（`--perturb neighbor --seed 20260923`）与 `hand-fuzzy`（`--perturb fuzzy=z_zh,in_ing,n_l`）：输入取 `hand-200.tsv` 的句子列，头部注释原样保留，分别生成 `assets/eval/hand-200-typo.tsv` 与 `assets/eval/hand-200-fuzzy.tsv`（同 `hand-keys` 的做法，行数须仍为 200）。

2026-09-26 修订（学习数据安全）：`vocab::check_entry` 增 ReservedText，文本恰为 `<s>` 时拒绝；read_vocab 带路径/行号报错，write_vocab 整份预检后才创建目录/文件。import-tsv 严格失败，不改已有输出；import-rime 与 import-seed 在读音推导/校验前丢弃并各以 reserved_text 计数，同一原始行只计一次。count/keys/pack 共用 read_vocab，不能通过手写 vocab 绕过；合法静态句首计数以前词 `<s>` 表示的协议不变。

2026-09-30 修订（D 批，实施与验收完成）：`keys --readings <json>` 严格校验完整逐句规范音节、原句和两方案 canonical keys，数据行从 1 起，注释/空行不占号；校验失败不改输出。`--generation-record <json>` 记录输入哈希、recipe/schema 版本、逐行变化前后、规则/位置与 changed。`--neighbor-scheme quanpin|xiaohe` 在指定方案编码后的可替换字符抽样一次同排邻键，另一列保持规范键；新配方 seed=20260930，旧 seed=20260923 的音节加权全拼配方仅作历史对照。模糊音仍从规范音节改写，人工读音先于扰动，无适用规则明确 unchanged。历史两个扰动 TSV 保留；新产物进忽略的运行目录。hand-keys 默认校验原键，不覆盖历史尺子。完整 schema/错误契约见 [D 批设计](2026-09-30-evaluation-reproducibility-design.md) §3–5。

### 9.3 `tools/corpus`（Python）
- uv 管理，依赖只有 `huggingface_hub`、`pyarrow`、`opencc`；下载 HF `wikimedia/wikipedia` 中文快照与 LCCC-base，版本（数据集 revision、rime-ice 与两个读音表的 commit）钉在 `tools/corpus/sources.toml`（2026-09-20 修订）。
- OpenCC `t2s`，去标记，按句号问号叹号分号切句，只保留 CJK 占比 ≥ 80%、4–200 字的句子，文件内精确去重。输出纯文本，Rust 侧只读纯文本。
- 留出：按句子哈希取 1% 为评测集，不进统计，每个集合上限 2 万句。产出 `heldout-wiki.tsv` 与 `heldout-lccc.tsv`，每行「句子、全拼按键、小鹤按键」，按键由 `lx-build keys` 用切词器与读音先验生成。
- 仓库根 `Makefile` 串起下载到打包的全部步骤，可重复；`LIMIT=N` 只取前 N 篇做开发迭代。

### 9.4 许可材料
- `assets/` 每个来源带 LICENSE 副本与来源说明；`lx-build` 生成 `NOTICE`；`META` 记 SPDX 与来源。
- `base.lx` 的合规包：构建配方、rime-ice 版本号与 LICENSE、`NOTICE`，随核心仓库公开。
- 动手前逐个核对：`pinyin-data`、`phrase-pinyin-data`、jieba、THUOCL、LCCC 的 LICENSE 文件；腾讯词向量的原始许可条款。本文所列许可来自记忆与仓库文件头，未逐一核实。

## 10. 错误处理
- 每个 crate 用 `thiserror` 定义错误；引擎统一 `lingxi_engine::Error`。分类：`Format`（魔数、版本、越界、对齐）、`Io`、`Data`（音节表哈希不符、构建 id 不符）、`Learning`（`Engine::persist` 返回的落盘失败，包装 `LearnError`；内存表照旧、脏标记保留，§8.3）（2026-09-24 修订（分期 4）：原写「落盘失败，仅记日志」）。
- 加载路径全 `Result`；按键路径无 `Result`、无 panic，非法输入退化为原始字母 preedit。
- 日志只用 `log` 门面，引擎不带实现。
- 属性测试保证：任意 `KeyEvent` 流（含 `Select`/`Space`/`Enter`/`Backspace`/`Escape`）不 panic；preedit 的按键总数恒等于已输入键数；候选 `key_span` 不超过剩余键数。
- `eval` 读评测集：列数不对、按键含非法字符报行号退出；词库无语言模型不报错，报告醒目告警（2026-09-20 修订（计划 3））。

## 11. 测试与评测

2026-09-27 修订（C 批）：增加快照/增量 id 分派、下一次输入可见、合成中 `persist` id 稳定、空闲合并及失败保留旧视图、三元 4 万与总 10 万确定性小批淘汰、40,000 次无维护无保存长跑的测试。端到端延迟每方案每场景 3 轮、每轮至少 30 个独立满容量起点，三轮 p99 均 ≤ 5 ms；记录 p50、p99、最大值、构建哈希与后台负载。内存同时报告绝对值、增量和峰值阶段。工程门禁含格式、clippy、workspace tests、覆盖率与 iOS target check。

2026-09-26 修订（学习数据安全）：`LearnError::LoadBlocked` 标识加载状态不完整导致的保存保护，与正常写入时的 Persist/Io 故障区分；新增类型不会改变 handle 永不返回错误的约定。

### 11.1 测试（TDD，覆盖率 ≥ 80%）
- 2026-09-27 修订（B 批）：同文本整句原位采用全精确同音用户词的 `Static/Word` 身份；检查候选索引、唯一文本、键覆盖、预编辑、单段 `User` 上屏、末词重解析、热度与 `<s>`/前词转移。反例覆盖同字异音、模糊音、纠错、简拼、半音节、Raw 和隐藏词。全拼/小鹤均跑建词、重选和落盘重开；真实词库补全排名在最终代码下复测并记录哈希。
- `lingxi-format`：写读往返、坏头拒绝、越界分节拒绝、`Owned` 与 `Mapped` 行为一致。
- `lingxi-pinyin`：音节表与字母序不变量（约 412 条，以静态表为准）、trie 匹配、切分用例（`xian` / `xi'an`、`nh` 简拼、末尾半音节、撇号）、小鹤全表含零声母与 `v` 键歧义过滤。
- `lingxi-dict`：样例词库上精确、前缀、简拼、区间跳块、多词库合并（2026-09-24 修订（分期 4）：`lingxi-dict` 不做多词库合并，两本词典的查询测试移到引擎 `Lexicon`）、线性扫描阈值边界。
- `lingxi-lm`：CSR 二分、插值算术、量化误差上界、`successors` 排序。
- `lingxi-engine`：`scorer` 五种转移、`arcs` 的 6/20 截断与占位插入、`beam` 末词合并与确定序、手搭小词图的 Viterbi、增量与整体重算结果一致、节点 j 只依赖前 j 键、候选顺序与分层、上屏状态机、联想、`explain`、`EngineConfig::set`、`TextRef` 解析。整句用例的语言模型固定件是 `assets/sample/sample-bigram.tsv`（`prev\tnext\tlogp`，`<s>` 为句首），引擎以 feature `testkit` 暴露构造函数给 `lingxi-cli` 的测试，不提交二进制 `.lx`（2026-09-20 修订（计划 3））。
- `lingxi-learning`：计数与衰减、建词条件、n-gram 折扣、落盘往返、坏行与坏文件容错、快照不阻塞（2026-09-24 修订（分期 4）：「快照不阻塞」随落盘线程作废，细项见下文分期 4 条）。
- 端到端黄金用例（`assets/sample`）：小鹤 `hcde` 首选「好的」、全拼 `nihao` 首选「你好」、全拼 `xian` 精确层 `先 西安 线` 在 `想` 前、整句转换、部分上屏续打、退格恢复段、`Enter` 原样上屏、`Escape` 不清记忆、联想（2026-09-20 修订（计划 3）：补 `xian` 分层与整句/上屏用例）。
- 学习回归：手写 200 句喂两遍，第二遍字准确率 ≥ 第一遍，指定用例翻转（2026-09-24 修订（分期 4）：落实为 `lingxi eval --learn`（§11.2），门槛改为第二遍 ≥ 第一遍 + 3pp，见 §4 分期 4 门槛）。
- 分期 3.5（2026-09-23 修订（分期 3.5））：`lingxi-pinyin`：模糊音表双向（a 是 b 的对应音节则 b 也是 a 的），展开都是合法音节且不含自身；邻键表对称；`edges_at` 快照补 kind。`lingxi-dict`：`lookup_prefix` 与暴力过滤对比的性质测试（复用 `tests/lookup_prop.rs` 的生成器）。`lingxi-engine`：`scorer` 拼写惩罚单测；`lattice_prop` 在开纠错、开模糊音下逐键结果等于整体重算；黄金用例新增：全拼 `dadande` 中间简拼不抢全拼、`zi` 开 `fuzzy_z_zh` 出 zhi 类候选、邻键错一键仍出正确词、补全（`zhonghuarenmin` 时「中华人民共和国」在补全位）、整句 n-best 三句都出现且全精确在前。`lingxi-cli`：`eval` 读两个新集合（四列）与 `--tune` 开关项。`lx-build`：`keys --perturb` 同 seed 同输出。覆盖率仍 ≥ 80%；固定件只用 `assets/sample`。
- 分期 4（2026-09-24 修订（分期 4））：`lingxi-learning` 单元与属性测试——TSV 往返（proptest）、容量淘汰（超限淘汰热度最低者；n-gram 整体减半、归零删除）、热度衰减单调、坏行与坏文件（`*.corrupt`）、建词规则（含无 `Raw` 与「已存在只计数」两条护栏：`exists == true` 只给拼接文本记份数、不建词）、份数（显式点选 2 份、整句顺带 1 份）。`lingxi-engine` 黄金用例：用户词进第一层首位；`fuzzy_z_zh_sentence_ranks_by_score_against_an_exact_rival` 与 `one_neighbor_key_typo_sentence_ranks_by_score_against_an_exact_rival` 按 R1 翻转（原名 `fuzzy_z_zh_sentence_stays_in_tier_behind_an_exact_rival`、`one_neighbor_key_typo_sentence_stays_in_tier_behind_an_exact_rival`，2026-09-24 修订（分期 4））；全拼 `zhonghuarenmin` 时补全进首页（前 `MAX_CANDIDATES` 内，且紧跟同覆盖键数的完整词之后）；个人 bigram 翻转一条整句；无 learner 时全部旧黄金用例不变。引擎单元测试：`Commit` 构造（整句展开逐词段、按候选来源定 `selected`、`key_of` 规范键、占位弧段为 `Raw`、`joined` 填充与 `exists` 判定、已存在只计数）；`set_learning(false)` 不回调；`Enter` 不回调；`reset()` 后 `persist_hint()` 为真、成功 `persist` 后清零；`Lexicon` 两类来源与 base 截断；用户词典重建（epoch 变化）后末词 id 重解析；合成非空时 `persist` 不改视图。2026-09-27 C 批以显式 `maintain()` 取代收尾隐式重建。覆盖率仍 ≥ 80%。
- 分期 4 句首上下文（2026-09-24 修订（分期 4，句首上下文））：`lingxi-engine` 计分器单测——`Context::Start` 以 `["<s>"]` 查 learner 并按同一公式插值；learner 对 `<s>` 不给分时与静态分逐位相同；无 learner 与 `NoLearner` 不变（`no_op_learner_changes_nothing` 仍逐字节相同）；引擎用例：`FakeLearner` 给 `<s> → 豪` 后 `reset()` 再打 `hao` 首选为「豪」。`lingxi-learning` 单测——`context == None` 的上屏记 `<s> → 首段` 与 `<s> 首段 → 次段`；`<s>` 不进计数表与用户词表；不合规前文不当句首；`Raw` 打断后不以 `<s>` 重起；文本为 `<s>` 的段按 `Raw` 处理；`ngram.tsv` 写出并读回 `<s>` 行，`<s>` 出现在词列或三元前文次位的行跳过；落盘再打开后 `personal_log_prob(["<s>"], w)` 相同（属性测试的前文取值纳入 `<s>`）。端到端（真实 `Engine` + 真实 `FileLearner`，`lingxi-learning/tests/engine_roundtrip.rs`）：`reset()` 后连选 N 次后首选翻转——base 词（`hao` 连选「豪」、`haode` 连选「好得」）与新建用户词（拼选「豪」「的」建出「豪的」后 `haode` 首位文本为「豪的」；直接选用户词 N 次同样只钉首位文本——n-gram 记的是 `<s> → 豪`、`豪 → 的`，用户词本身可能被同文本的两词整句遮住，见 §13）；`persist()` 后重开仍翻转、`ngram.tsv` 含 `<s>` 行。`lingxi-cli`：`eval --learn` 教学后的 `ngram.tsv` 含每句的 `<s> → 首段`。
- CI：fmt、clippy `-D warnings`、test、llvm-cov 阈值、`cargo audit`、`cargo check --target aarch64-apple-ios`。

2026-09-26 修订（学习数据安全）：增加可注入 I/O 的加载分类/隔离失败测试、三表轮换阻塞的目录快照、Engine dirty 与重新加载契约、全拼/小鹤正常学习往返、未知版本保全、保留标记所有读写位置、三种导入与绕过导入直接 pack 的回归；最终代码须通过 fmt/clippy/test/llvm-cov≥80%/iOS engine+learning check/audit/corpus pytest。用真实临时文件验证零覆盖，不只依赖 chmod 或整体覆盖率。

### 11.2 评测（`lingxi-cli`）
- `query <按键> [--scheme xiaohe|quanpin] [--explain]`：打印 preedit 与候选；`--explain` 打印中选路径逐弧分数拆解（词、键区间、一元、转移、累计）与 ≤5 条落选全覆盖路径的文本与总分；`--tune 名=值` 同 `eval`（2026-09-20 修订（计划 3））。
- `eval --set <tsv> --scheme <s> --dict <lx> [--tune k=v ...] [--limit N] [--report <path>]`（2026-09-20 修订（计划 3））：三列 TSV 按方案取第 2/3 列，跳过 `#` 与空行；每句 `reset()` 后逐键 `handle` 并计时；每句末尾另发一个 `Space` 并单独计时（上屏键；2026-09-24 修订（分期 4），复审）；末帧 `candidates[0]` 覆盖全部键即为假设，否则假设为空。**按键数超过 `max_keys` 的句子跳过并计数**（维基全拼 17.4%、小鹤 3.2% 超限），报告标明评测子集占比，全集用 `--tune max_keys=96` 另跑作附表。指标：整句首选率；字准确率 = 按位置匹配字数 / 参考总字数（长度不等的多出或缺少部分全算错）；按参考长度分桶（≤5 / 6–10 / 11–15 / 16+）的字准确率；每键延迟 p50/p99（µs，打字键）；上屏键 p50 / p99（µs，2026-09-24 修订（分期 4））；总耗时；前 20 条错例。报告为 markdown，含 dict 路径与字节数、集合、方案、`--tune` 覆盖值、生效的 `EngineConfig`、是否有语言模型、OS/arch、release 标记；日期由 `Makefile` 放进文件名 `docs/eval/<日期>-<集合>-<方案>.md`，CLI 不引入日期库。`Makefile` 的 `eval` 目标一次跑 3 集 × 2 方案。
- `bench`：30 键长输入逐键延迟；加载后 `phys_footprint` 的匿名与映射拆分。
- 评测集：`heldout-wiki.tsv`、`heldout-lccc.tsv`（生成，gitignore，配方固定）；`assets/eval/hand-200.tsv`（入库；同三列格式，`#` 行为注释含来源与许可声明；200 句原创手机日常输入，纯汉字、4–20 字，覆盖聊天/工作/购物出行/饮食家庭与刻意的多音字、口语助词；按键由修正后的 `lx-build keys` 生成，人工核对的是按键而非句子——它是唯一不与词库同源的尺子；200 句的字准确率置信区间约 ±2 个百分点，是 sanity check 不是统计结论）（2026-09-20 修订（计划 3））。
- 拼写扰动集（2026-09-23 修订（分期 3.5））：`assets/eval/hand-200-typo.tsv` 与 `assets/eval/hand-200-fuzzy.tsv`，入库；句子仍是 hand-200 的原创句，按键列由 `lx-build keys --perturb` 生成（§9.2，`make hand-typo` / `make hand-fuzzy`），第 4 列为扰动位置。typo 集：`--perturb neighbor --seed 20260923`，每句在一个完整音节内做一次同排邻键替换，只扰动全拼列；评测对比 `--tune correction_enabled=0` 与 `=1`。fuzzy 集：`--perturb fuzzy=z_zh,in_ing,n_l`，评测时用 `--tune fuzzy_z_zh=1 --tune fuzzy_in_ing=1 --tune fuzzy_n_l=1` 开对应规则，与全关对比。`eval` 接受三列或四列 TSV，第 4 列不参与评分。门槛见 §4「分期 3.5 验收门槛」。
- `eval --learn <dir>`（2026-09-24 修订（分期 4），裁决 R8）：`<dir>` 是学习数据目录，其余参数同 `eval`。三步：(1) 第一遍冷评，不挂 learner；(2) CLI 用独立的 `FileLearner::open(dir, config)`（默认 `LearnerConfig`），把每句参考文本按 base 词库最长匹配切段，构造 `Commit`（段 `selected = true`，`syllables` 取 `key_of`，`joined` 按 §8.1 同一规则由 CLI 经 `Lexicon` 填充；`context = None`，句间不带前文，因此每句同时教 `<s> → 首段` 与 `<s> 首段 → 次段`，2026-09-24 修订（分期 4，句首上下文）：此前句首不学，教学只含句内转移）逐句喂给 `on_commit`（教师强制），全部喂完后 `persist()`；(3) 第二遍以 `with_learner(FileLearner::open(dir, config))` 且 `set_learning(false)` 评同一集合。报告字段：两遍字准确率、差值、学习目录里各表的条目数（n-gram 条目数含 `<s>` 行）。门槛见 §4「分期 4 验收门槛」。初稿写「第一遍正常评测并喂给 Learner，第二遍同集再评」。
- `eval --learner <dir> [--learning on|off]`（2026-09-24 修订（分期 4））：挂载已有学习目录——`with_learner(FileLearner::open(dir, config))`，从不 `persist`；其余同 `eval`。`--learning` 默认 `off`：挂载后 `set_learning(false)`，只读；`on`：挂载后 `set_learning(true)`，评测中每句末尾的 `Space` 上屏照常调 `on_commit`，但不落盘（复审新增）。用途：§4 分期 4 门槛 3（学完的表评维基，`--learning off`）与门槛 4（满容量合成表，`--learning on`，打字键与上屏键 p99）。独立审查后写「只读挂载、`set_learning(false)`」，无 `--learning` 开关。
- `synth-learning <dir> --words 20000 --counts 50000 --transitions 100000 --seed <n>`（2026-09-24 修订（分期 4），复审）：`lingxi-cli` 新子命令，离线开发工具，生成门槛 4 用的满容量合成学习表——在 `<dir>` 写 `words.tsv`、`counts.tsv`、`ngram.tsv` 三个 TSV（格式同 §8.3）；用户词、计数文本与音节从 base.lx 抽样（经 `--dict <lx>` 指定），转移随机；同 seed 同输入输出相同。

2026-09-30 修订（D 批，实施与验收完成）：以下条款补充并取代上述教学按一元最高读音的旧隐含行为：
- `eval --readings <json>` 使用完整标注的 canonical keys；未标注完整输入按既有最长文本分段，保留全部静态读音做 Exact 键偏移 DP，只采用唯一完整读音路径，同音重复槽按一元降序/槽 ID 升序。歧义/无匹配/Raw 后备仍按最长文本和一元最高；逐句互斥类别 raw > unmatched > ambiguous，另报 aligned，逐段记录实际教入读音。格式/原句/编码错误直接失败；扰动/简拼教学以规范键对齐，字数音节数不一致回退。Raw 打断链契约不变。
- `eval --learner-config <json>` 仅配 learn/learner，schema_version=1，只接 personal_k（有限 >0）和 personal_mu_cap（有限 0–1），未知/重复字段拒绝；冷评、教学、只读重开使用同配置，不加入 engine --tune、不新增句首专用参数。
- `eval --report-json <path>` 保留全部逐句结果、物理行/数据行、两遍结果、实际完整配置、教学分类/段读音、跳过原因及整数分子分母；准确率仍按位置对比，零有效样本率 null，Markdown 错例上限不截断 JSON。
- `assets/eval/manifest.json` 与完整读音标注标记角色/哈希/标签；hand200第181–200数据行单列20条多音。新增11–15和16–20字各30条原创长句，默认48键排除与96键诊断分方案列出。开发拼写数据与最终验收分开；派生子集/扰动继承角色。
- `tools/experiments/` 离线标准库工具负责清单、干净源专用 --locked --offline 构建、Git/锁文件/工具链/二进制/输入哈希、参数矩阵与隔离目录；拒绝过期构建、未知来源二进制、验收集扫参、limit与非空学习目录，运行前后核对哈希，成功标记最后写。外部开发分区按固定20260930文本哈希mod5规则冻结，同文本不跨分区。
- 网格、外扩两次、开发约束和默认值同分优先协议按 [D 批设计](2026-09-30-evaluation-reproducibility-design.md) §9执行；正式常数选择和全部门槛在E批。D只交付工具及当前构建的数据验收报告。
- EngineConfig::set 的 backoff/abbrev/partial/fuzzy/correction penalty 有限且 ≤0；placeholder_score/user_unigram_floor 只要求有限，失败不改配置。fuzzy全部11规则/2048掩码用独立字符串参考验证，lx-build CLI测试按职责拆分且不得丢用例。

## 12. 分期
0. 仓库骨架、CI、`lingxi-format`、`assets/sample`
1. `lingxi-pinyin`、`lingxi-dict`、`lingxi-cli query`，样例数据跑通
2. `tools/corpus`、`lx-build`、`lingxi-lm` 读取端与 `Base.lm`，产出真实 `seed.lx` 与 `base.lx` 及构建报告（2026-09-20 修订：读取端从分期 3 提前，写读同期往返测试）
3. 整句转换（接入 `lingxi-lm`，增量节点结构）、候选组装分层、上屏状态机与联想、`eval`/`query --explain`/`--tune`、`lx-build` 主读音平局修正与数据重建、`hand-200.tsv`，跑出三个集合的基线报告与 `--max-successors 256` / `--min-bigram 4` 剪枝对比并定 `Makefile` 参数；85% 不是本分期门禁，不到就在报告里写数据分析（2026-09-20 修订（计划 3））

**3.5 拼写可信度**（2026-09-23 修订（分期 3.5），插在分期 3 与分期 4 之间）。先于分期 4 的理由：维基全拼基线 82.62%（`docs/eval/2026-09-20-baseline.md`）未达 §4 的 85%，错例机制是中间位置的简拼边零惩罚。交付：
- `lingxi-pinyin`：`SpellingKind` 与 `Edge.kind`、`fuzzy.rs`（11 条规则）、`keyboard.rs`（同排邻键），`edges_at` / `decode_pair` 产出 `Fuzzy` / `Correction` 边（§7.1）。
- `lingxi-dict`：`lookup_prefix`（§6.3）。
- `lingxi-engine`：`SpellingStats`、`scorer.rs` 拼写惩罚、按拼写类型取词数、束排序加 `exact_keys`（§7.2）；整句 n-best 全进候选、前缀分层改读 `spelling`、`candidates/completion.rs` 与 `CandidateKind::Completion`、补全上屏（§7.3–7.5）；新常数进 `constants.rs` 与 `TUNABLES`（附录 B）。
- `lx-build keys --perturb`，`hand-200-typo.tsv` 与 `hand-200-fuzzy.tsv`（§9.2、§11.2）。
- 六份基线重跑、两个扰动集评测、延迟对比、四个惩罚的扫参表进 `docs/eval/`，终值回写（§4 分期 3.5 门槛）。
- 熵减：(1) 删 `Arc.exact` 及读它的分支（`arcs.rs`、`prefix.rs`、`explain.rs`）；(2) 删 `sentence.rs` 只取首句的分支；(3) 删 `Scorer::transition(ctx, word)` 旧签名；(4) `arcs.rs` 的 `exact ? 6 : 20` 改表驱动。`HashSet` 分配不在本期处理。
- 实施在 worktree 分支 `phase-3.5-spelling`，subagent-driven development，`--ff-only` 合回 main。

4. `lingxi-learning` 与落盘，学习回归测试

**4 学习与落盘**（2026-09-24 修订（分期 4）；交付清单）。八项裁决 R1–R8 见 §7.3、§8。交付：
- 新 crate `lingxi-learning`：依赖 `lingxi-engine`，`FileLearner` 实现 `Learner`；`constants.rs` 与 `LearnerConfig`（学习常数，§7.5）；`FileLearner::open(dir: &Path, config) -> FileLearner`（永不失败）、`load_report() -> &LoadReport`、`table_sizes() -> TableSizes`、`tick()` 与公开的 TSV 行级函数（§8.3）；批量淘汰与驻留表压缩（§8.2）；字符串驻留、热度表、用户词、个人 n-gram（§8.2），TSV 加载与原子落盘（§8.3）；文件 I/O 只在 `FileLearner::open(dir, config)` 与 `persist()`。
- `lingxi-engine` 接线：`Learner` trait（含 `user_words_epoch`）、`Commit`（含 `joined`）/ `JoinedWord` / `CommittedSegment` / `SegmentSource`、`LearnError`（§8.1）；`Engine::with_learner`、`persist`、`set_learning`、`persist_hint()`、`Frame.persist_hint`、`dirty` 与 `reset_pending`、`last_commit: Option<LastWord>`、`Engine::last_commit()` 与 epoch 重解析、2026-09-27 C 批显式 `maintain()`（§7.5、§8.1、§8.3）；`composition::Segment` 补 `syllables` 与 `source`，整句上屏展开成逐词段、建词护栏判定（§7.4、§8.1）；`lexicon` 模块：`USER_WORD_TAG`、`is_user` / `user_index` / `user_id`、`Lexicon`（`lookup` / `lookup_prefix` / `text` / `key_of` / `find`），替换 arcs.rs、prefix.rs、completion.rs、engine.rs（resolve、predictions 过滤等）、scorer.rs、assemble.rs、explain.rs 的单词典参数（§7.5）；`user_unigram_floor` 进 `EngineConfig` 与 `TUNABLES`；`Scorer::breakdown` 持 `Option<&dyn Learner>`，个人插值与用户词一元分（§8.2）；新常数进附录 B。
- 排序 R1–R3（§7.3）：整句只按「不含简拼与半音节」分层（`Trace` / `Sentence` 加 abbrev、partial 累加）并翻转两条 tier 黄金用例；前缀与补全统一归并；前缀第一层加「用户词 desc」。
- `lingxi eval --learn`、`eval --learner [--learning on|off]`、`eval` 每句末 `Space` 上屏键计时与「上屏键 p50 / p99」报告字段、`lingxi synth-learning` 合成表子命令（§11.2），分期 4 测试项（§11.1）。
- 扫参：新分层下重扫 `fuzzy_penalty` 与 `correction_penalty`，结果表进 `docs/eval/`，终值回写 `constants.rs` 与附录 B；验收按 §4「分期 4 验收门槛」。
- 熵减：删除 `lingxi-format` 预留未用的 `Kind::Learning`（§6.1、§8.3）。
- 实施在 worktree 分支 `phase-4-learning`，subagent-driven development，双线并行，`--ff-only` 合回 main。

5. 性能收口：`SpanCache`、`lookup_top(specs, n)`、`bench`、`--tune` 调参，验收报告（2026-09-20 修订（计划 3）：增量路径前移到分期 3）

## 13. 风险与未验证假设

2026-09-27 修订（C 批）：无空闲回调时增量索引和墓碑须保持有界，文本回收不能依赖 `persist`；Apple Silicon 的 20/40 MiB 增量结果不能代表 iOS jetsam 通过。若真实 `Engine::handle` 建词 p99 超过 5 ms，须保留分段或火焰图证据再处理热点。

- 2026-09-26 修订（学习数据安全）：加载受阻的 learner 本生命周期禁写；重新加载不迁移旧实例新增学习。内存增量导出/合并、三文件整体事务和跨进程隔离改名竞态仍未实现；本批不新增任意 .lx 全词条校验。
- iOS jetsam 是否计入干净映射页：iOS 宿主子项目 spike 验证（2026-09-21 修订：原「第三子项目」）。
- 85% 字准确率是经验估计；基线不到时先看数据（剪枝、切词、多音字），再看算法（trigram、神经重排）。
- 腾讯词向量按字推音的多音字错误会被语言模型放大；构建报告盯数量，必要时对未覆盖多音字词提高准入阈值。
- rime-ice 上游「华宇野风系统词库」来源不清；我们以 GPL 分发 `base.lx` 并不进安装包，把风险限制在下载服务侧。
- Mac 延迟是真机的量级参考，不是保证。
- 评测按键由读音表生成，与词库读音同源；手写 200 句的人工核对是唯一独立尺子。
- 方案 1（软惩罚 + 端点分层，§7.2）若在默认配置下仍达不到维基全拼 85%，第一后备是方案 3「末节点过滤」：frame 时若末节点束存在全精确路径，整句候选剔除含简拼的路径；它只动输出、不动束（2026-09-23 修订（分期 3.5））。
- 【2026-09-24 修订（分期 4）：已按 §7.3 裁决】学习层接入（分期 4）时要补两条排序规则（学 librime 设计）：「用户词同长优先」「纠错候选失去优先权」（2026-09-23 修订（分期 3.5））。
- 全拼纠错默认开的条件：等分期 4 用户词或 AI 重排能抵消其干净集损失后再评估（2026-09-23 修订（分期 3.5））。
- 开纠错时延迟偏高（写计划时参考 p99 约 4.8ms）的可选后备：全拼纠错收紧为只试声母位（2026-09-23 修订（分期 3.5））。
- 多路径补全等 `SpanCache`（分期 5）；分期 3.5 的补全只查最高分一条路径（2026-09-23 修订（分期 3.5））。
- rime-ice `others` 的口语容错段未导入 `base.lx`（§9.1），分期 3.5 的纠错只覆盖邻键错（2026-09-23 修订（分期 3.5））。
- hand-200 的多音字块（数据行 181–200）仍未单独度量（2026-09-23 修订（分期 3.5））。
- 【2026-09-24 修订（分期 4）：已按 §7.3 裁决】整句分层对 `Fuzzy` / `Correction` 的处理待定：§7.3 第 1 条按 `exact_keys` 分层，而 `exact_keys` 只数 `Exact` 边，模糊音与纠错句因此排在同层任何全精确句之后（base.lx 实例：`zongguo` 开 z/zh 时「总国」先于「中国」，`nigao` 开纠错时「你高」先于「你好」，`nihap` 开纠错时「你哈普」先于「你好」）。评审实验：只按「无简拼/半音节」分层，默认结果逐字节不变，fuzzy 集 +6.50pp、typo 集 +2.12pp，干净集开纠错 −0.55pp、开 11 条模糊 −0.47pp（细节见 `docs/eval/2026-09-23-phase-3-5.md`「已知限制」）。本条只记录，§7.3 规则未改；修订后须在终值下重扫 `fuzzy_penalty` 与 `correction_penalty`，并翻转黄金用例 `fuzzy_z_zh_sentence_stays_in_tier_behind_an_exact_rival`、`one_neighbor_key_typo_sentence_stays_in_tier_behind_an_exact_rival` 里钉住的现行顺序（2026-09-23 修订（分期 3.5 最终评审））。
- `SentenceScorer` 不放在 Track A 同步路径内：L2 重排结果经 generation 异步回填，接缝的最终签名在 lingxi-ai spec 定；引擎侧只保证前 K 条整句可被外部重打分（2026-09-23 修订（方向））。
- 学习数据的多设备合并不做；v1 学习表只在单设备（2026-09-24 修订（分期 4））。
- 上屏后撤销窗口（librime 3 秒退格、qingjian 最近 4 次）不做：误选同样被学习，计数与用户词只能靠热度半衰淡出（2026-09-24 修订（分期 4））。
- `predictions()` 联想只用静态 bigram 后继，不混入个人 bigram（2026-09-24 修订（分期 4））。
- 2026-09-27 修订（C 批）：引擎继续只有 base 与 user 两类来源；user 是统一视图，内部含打包快照、增量索引与墓碑。
- `USER_UNIGRAM_FLOOR`（−8.0）与 `HEAT_HALF_LIFE`（200）取 brainstorm 值，未扫参（2026-09-24 修订（分期 4））。
- 个人 n-gram 不带 tick、无时间衰减；2026-09-27 C 批改为越限时确定性小批淘汰
- 个人三元 v1 只记录并落盘、不接入打分：`Context` 只有一个前词，三元插值与前二词上下文停放到分期 5，与 `SpanCache` 一起做（2026-09-24 修订（分期 4））。
- `Learner` 是否要求 `Send`（宿主可能在别的线程上调 `persist()`）交 lingxi-ffi spec 裁决（2026-09-24 修订（分期 4））。
- 用户词 id（高位 `0x8000_0000` 置位）不在 mmap 基座内，§7.5「`TextRef::Static` 按 `SLOT[word_id]` 偏移零拷贝直读」对它不成立；宿主如何取用户词文本留给 lingxi-ffi spec（2026-09-24 修订（分期 4））。
- `eval --learn` 是教师强制：参考文本按 base 词库最长匹配切词、全部当显式点选喂入，与真实用户的拼选方式有偏差；第二遍提升衡量的是学习机制，不是真实使用体验（2026-09-24 修订（分期 4））。每句都从句首教起，`c(<s>)` 等于教学句数，句首 μ 立即饱和到 0.5；§4 分期 4 门槛 3 衡量的正是这份句首统计对别的集合的伤害（2026-09-24 修订（分期 4，句首上下文））。
- 句首个性化的强度（2026-09-24 修订（分期 4，句首上下文））：`c(<s>)` 随每次句首上屏增长，比任何一个词作前文都快，句首 μ 在约 8 次句首上屏后即到 0.5 上限；从未作过首段的词在句首一律得 `ln(1 − μ)`（饱和时 −0.69），作过首段的词按个人首词分布抬升。「句首」在引擎里的操作定义是「没有 `last_commit`」：宿主 `reset()`（切换输入框、失焦）、占位弧或 `Raw` 结尾的上屏、`Enter` 留有原始字母之后；标点后是否 `reset()` 由宿主决定（lingxi-ffi / macOS 宿主 spec）。门槛 3 因此不过后按后备方案扫参（2026-09-24 修订（分期 4，句首上下文）：扫参见 `docs/eval/2026-09-24-phase-4-sentence-start.md`）：sentence-start-only 的 K（8–200）对门槛 3 无影响，因为 `c(<s>)` = 200 时任何 K 都已让 μ 饱和；只有单独给 `<s>` 一个更低的 μ 上限才能移动门槛 3——按原 0.2pp 门槛，cap 0.3 仍不过（−0.25pp），cap 0.2 勉强过（−0.19pp，余量 0.01pp），cap 0.1 与 0.05 更保守（−0.16pp、−0.14pp）。但凡能过门槛 3 的 cap（0.2、0.1、0.05）都会让句首建出的用户词无法在句首夺回首位（拼选「豪」「的」→「豪的」在共享上限 0.5 下 6 轮翻转，cap ≤ 0.2 时 30 轮内不翻转，cap ≤ 0.1 时「好得」这种非用户词的个人 bigram 组合也不再翻转），抵消了本次修订要交付的建词学习效果。裁决：保留共享的 μ 上限 0.5，不给 `<s>` 单独设 cap，门槛 3 按上条放宽到 0.4 个百分点。按上下文类别分层设 cap，或换一种形状的句首信号（例如不让 `c(<s>)` 随教学量线性堆积），留给分期 5 的 λ / backoff 调参一并处理。
- 同文本的整句遮住用户词（2026-09-24 修订（分期 4，句首上下文）：既有行为，句首学习后更常见）：拼选「豪」「的」建出用户词「豪的」时，n-gram 记的是 `<s> → 豪`、`豪 → 的`，不是 `<s> → 豪的`；下次打 `haode` 时两词整句「豪的」可能先于单词用户词进入整句 K 条，§7.3 按文本去重保留整句、丢掉用户词，空格上屏的是两个非点选段，用户词的热度得不到补充。用户看到的首位文本正确，但用户词本身会随热度衰减被隐藏。是否在去重时让同文本的用户词顶替整句，留给后续 spec。
- 2026-09-27 修订（B 批）：上一条描述的是修复前现象。已裁决严格等价时在原位采用可见用户词身份，详见 §7.3；同字异音、非精确路径和隐藏词仍不借文本相同获得身份。按文本去重使同字异音的另一读音无法单独选中，这一现有限制仍开放。旧报告的补全第 523 位来自 R2 前排序；当前真实 `base.lx` 上全拼和小鹤均第 4，最终代码仍需复测。
- 句首占位弧之后的词按 `<s>` 打分，但学习层在 `Raw` 段处清链、不把它记成 `<s>` 后继（2026-09-24 修订（分期 4，句首上下文））；与前文为词时占位弧之后的处理同样是近似，不修。

2026-09-30 修订（D 批，实施与验收完成）：历史 K/μ 扫参脚本已丢失，新版本化驱动标记“重建实验”，不声称恢复原代码。教学输入对齐会改变旧最高一元策略的学习表，报告需披露来源与回退。长句默认键长排除不能作为准确率通过，空桶不能报100%；历史typo小鹤未扰动列不能证明小鹤纠错收益。扫参边界仍未收敛时如实记录；最终默认参数与六份基线/错例分析留 E。`data/plan35` 先提取替代入口，产物清理留 F。

## 14. 参考项目与使用边界
- `/Volumes/TBU/Github/qingjian`（GPL-3.0-or-later）：学 crate 分层、`.qj` 容器、词图与束搜索、个人 n-gram 插值、评测方法；不复制代码。
- `/Volumes/TBU/Github/rime-ice`（GPL-3.0-only）：数据经导入器进入 `base.lx`，以 GPL 分发；小鹤映射表作为核对事实。
- `/Volumes/TBU/Github/squirrel`（GPL-3.0）：只学 schema 与 translator 设计。
- `/Volumes/TBU/Github/librime`（BSD-3）：只学设计——schema 与 translator、拼写可信度、简拼剪枝思想、邻键纠错、词补全、n-best 截断；不封装、不复制代码（2026-09-23 修订（分期 3.5）：原与 squirrel 同列，只写「学 schema 与 translator 设计」）。
- `/Volumes/TBU/Github/KeyboardKit`：tag `8.9.0` 及以前为 MIT 源码；与本子项目无关，留给 UI 子项目。

## 附录 A：小鹤双拼映射（公开方案事实）

2026-10-02 修订（多双拼方案）：小鹤表改为内置常量编译表之一，与自然码、微软、搜狗同列；四表的来源与许可记录在 `assets/licenses/`，规则见 [多双拼方案与自定义映射设计](2026-10-02-multiple-double-pinyin-custom-mapping-design.md) §10。下表仍是小鹤方案的行为说明。

声母：`zh → v`，`ch → i`，`sh → u`，其余同字母。

韵母键：

| 键 | 韵母 | 键 | 韵母 |
|---|---|---|---|
| q | iu | w | ei |
| r | uan | t | ue / üe |
| y | un | o | uo |
| p | ie | s | ong / iong |
| d | ai | f | en |
| g | eng | h | ang |
| j | an | k | ing / uai |
| l | iang / uang | z | ou |
| x | ia / ua | c | ao |
| v | ui / ü | b | in |
| n | iao | m | ian |
| a | a | e | e |
| i | i | u | u |

零声母：单元音双写（`aa`、`oo`、`ee`）；两字母韵母原样（`ai`、`an`、`ao`、`ei`、`en`、`er`、`ou`）；`ang → ah`，`eng → eg`。一键多韵母的歧义由音节表过滤消除。

## 附录 B：常数默认值

| 常数 | 值 | 位置 |
|---|---|---|
| 束宽 | 8 | engine |
| 格子候选数 / 简拼格子候选数（2026-09-23 修订（分期 3.5）：按拼写类型，含 `Abbrev` 或 `Partial` 取 20，其余取 6） | 6 / 20 | engine |
| 词最大音节数 | 8 | engine |
| 每起点最大音节路径数 | 64 | engine |
| 合成按键上限 | 48 | engine |
| 首帧候选上限 | 64 | engine |
| 回退惩罚 / 占位边分 | -4.0 / -30.0 | engine |
| 占位边长度（2026-09-20 修订（计划 3）） | 1 键，两种方案相同 | engine |
| 整句备选条数 K | 3 | engine |
| 个人插值 K / μ 上限 | 8 / 0.5 | learning（2026-09-24 修订（分期 4）：原写 engine；μ 由 `Learner::personal_log_prob` 返回，§8.2） |
| 三元绝对折扣 / 个人二元插值 | 0.75 / 0.8 | learning（2026-09-24 修订（分期 4）：原写 engine） |
| 个人权重上限 `WEIGHT_CAP`（2026-09-24 修订（分期 4）：命名） | ln(1 + 64) = ln 65 | learning（2026-09-24 修订（分期 4）：原写 engine；`weight` 由 `Learner` 提供，§8.2） |
| 简拼惩罚 `abbrev_penalty` / 模糊音惩罚 `fuzzy_penalty`，每个简拼 / 模糊音节（2026-09-23 修订（分期 3.5）；终值按 docs/eval/2026-09-23-phase-3-5.md 扫参回写；`fuzzy_penalty` 2026-09-24 修订（分期 4）：R1 新分层下重扫，终值按 docs/eval/2026-09-24-phase-4.md 回写） | −3.5（≈ ln 0.03） / −1.4（≈ ln 0.25） | engine |
| 半音节惩罚 `partial_penalty`，末尾半音节（2026-09-23 修订（分期 3.5）；终值按 docs/eval/2026-09-23-phase-3-5.md 扫参回写） | −3.0（≈ ln 0.05） | engine |
| 纠错惩罚 `correction_penalty`，每个纠错音节（2026-09-23 修订（分期 3.5）；终值按 docs/eval/2026-09-23-phase-3-5.md 扫参回写） | −3.0（≈ ln 0.05） | engine |
| 邻键纠错开关 `correction_enabled`（2026-09-23 修订（分期 3.5）） | 0（全拼、双拼） | engine |
| 模糊音开关 `fuzzy_z_zh` … `fuzzy_uan_uang`，共 11 项，每条规则一个 0/1（2026-09-23 修订（分期 3.5）） | 0 | engine |
| 补全触发下限 `completion_min_syllables`（2026-09-23 修订（分期 3.5）） | 2 音节 | engine |
| 每帧补全条数 `completion_candidates`（2026-09-23 修订（分期 3.5）） | 4 | engine |
| 插值 λ | 0.8 | lx-build |
| 二元最小次数 / 每前词最大后继 | 3 / 512 | lx-build |
| 量化范围 | [-20, 0] 奈特，u16 | lx-build |
| 一元伪计数 κ（2026-09-20 修订） | 1 | lx-build |
| 多音字未覆盖词最小计数（2026-09-20 修订） | 5 | lx-build |
| seed 主读音先验（2026-09-20 修订） | 0.8 | lx-build |
| 主读音平局份额（2026-09-20 修订（计划 3）） | 0.8（只动并列最高先验的读音集合） | lx-build |
| 词条上限（2026-09-20 修订） | 60 万 | lx-build |
| 切词遍数（2026-09-20 修订） | 2 | lx-build |
| 留出集每集上限（2026-09-20 修订） | 2 万句 | tools/corpus |
| 线性扫描阈值 | 48 条 | dict |
| 学习表上限 | 计数 5 万、用户词 2 万、n-gram 合计 10 万、其中三元 4 万（2026-09-27 修订（C 批）：计数与用户词按热度及稳定键淘汰；n-gram 确定性小批淘汰） | learning |
| 落盘提示间隔 `PERSIST_EVERY_COMMITS`（2026-09-24 修订（分期 4）：原「落盘防抖 2 秒」） | 10 次上屏 | learning |
| 热度半衰期 `HEAT_HALF_LIFE`（2026-09-24 修订（分期 4）） | 200 次上屏 | learning |
| 用户词隐藏阈 `USER_WORD_HIDE_HEAT`（2026-09-24 修订（分期 4）） | 0.05 | learning |
| 用户词一元分下限 `USER_UNIGRAM_FLOOR` / `user_unigram_floor`（2026-09-24 修订（分期 4）；可 `--tune`） | −8.0 | engine |
| 显式点选份数 `EXPLICIT_SELECTION_WEIGHT`（2026-09-24 修订（分期 4）；整句顺带 1 份） | 2 | learning |
| 用户词最大字数 `USER_WORD_MAX_CHARS`（2026-09-24 修订（分期 4）；建词规则由引擎判定，不可 `--tune`） | 8 | engine（2026-09-24 修订（分期 4）：原写 learning） |
| 淘汰批量 `EVICT_BATCH_DIVISOR`（2026-09-24 修订（分期 4）；实现常数，不可调；超限一次淘汰到上限的 1 − 1/100） | 100 | learning |
| 驻留表压缩松弛 `COMPACT_SLACK_DIVISOR`（2026-09-24 修订（分期 4）；实现常数，不可调；空闲槽数超过 max(活跃条数 / 4, `COMPACT_MIN_SLACK`) 时压缩） | 4 | learning |
| 驻留表压缩最小松弛 `COMPACT_MIN_SLACK`（2026-09-24 修订（分期 4）；实现常数，不可调；空闲槽少于此数不压缩） | 1024 | learning |
| 待回收 id 队列保留容量 `INTERN_PENDING_CAPACITY`（2026-09-28 验收修订；实现常数，不可调；批量回收清空后收缩） | 1024 | learning |

这些值多数与 qingjian 的取值相同，属于文献常见量级，不是从其代码复制；v1 用 `--tune` 在留出集上重新扫描。

2026-09-24 修订（分期 4）：新增 5 行、替换 1 行（「落盘防抖」），均取 brainstorm 默认值；每个 crate 的可调常数集中在该 crate 的 `constants.rs`，`--tune` 只覆盖位置为 engine 的行；位置为 learning 的行（`HEAT_HALF_LIFE`、`USER_WORD_HIDE_HEAT`、`WEIGHT_CAP`、`EXPLICIT_SELECTION_WEIGHT`、`PERSIST_EVERY_COMMITS`、三个容量上限、个人插值 K / μ 上限 / λ / D）经 `LearnerConfig` 在 `FileLearner::open(dir, config)` 注入，v1 不接 `--tune`；「落盘防抖 2 秒」随防抖作废改为 `PERSIST_EVERY_COMMITS`；`USER_UNIGRAM_FLOOR` 与 `HEAT_HALF_LIFE` 未扫参（§13）。`USER_WORD_MAX_CHARS` 位置为 engine 但不进 `TUNABLES`（原列在 learning 清单中）；另有三行实现常数（`EVICT_BATCH_DIVISOR`、`COMPACT_SLACK_DIVISOR`、`COMPACT_MIN_SLACK`），不可调、不进 `LearnerConfig`。

2026-09-23 修订（分期 3.5）：新增七行取 brainstorm 默认值；四个拼写惩罚的终值以分期 3.5 扫参结果（§4 分期 3.5 第 6 条）为准，回写本表与 `constants.rs`。终值来源：`docs/eval/2026-09-23-phase-3-5.md` 的扫参表（`abbrev_penalty` −0.69 → −3.5、`correction_penalty` −4.6 → −3.0；`fuzzy_penalty` −0.69 与 `partial_penalty` −3.0 保留原值）；2026-09-24 修订（分期 4）：R1 新分层下重扫 `fuzzy_penalty` 与 `correction_penalty`（§4 分期 4 第 5 条），终值来源 `docs/eval/2026-09-24-phase-4.md` 的扫参一节（`fuzzy_penalty` −0.69 → −1.4；`correction_penalty` −3.0 保留）。
