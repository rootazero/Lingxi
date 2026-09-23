# 灵犀核心引擎 v1 设计（lingxi-core）

- 日期：2026-09-19
- 状态：设计已逐节确认；计划 1（分期 0–1）已实施合入 main；2026-09-20 按计划 2 的 brainstorm 修订 §5.3、§6.1、§6.2、§7.2、§7.3、§9、§12、附录 B，修订处标「2026-09-20 修订」；同日按计划 3 的 brainstorm 修订 §7.1–7.5、§9.2、§10、§11、§12、附录 B，修订处标「2026-09-20 修订（计划 3）」；计划 3（分期 3）已实施合入 main（2026-09-20，fast-forward 至 eda9cfc）；2026-09-21 修订 §1、§3「子项目顺序」与宿主称谓（定位改为 AI 输入法，AI + 语音移入 Rust 层为第一优先，macOS 成为第一个宿主），修订处标「2026-09-21 修订」
- 上游文档：`/Volumes/TBU/Workspace/Lingxi/Lingxi_Architecture_Notes.md`（整体架构笔记）与 `/Volumes/TBU/Workspace/Lingxi/CLAUDE.md`（项目宪法）
- 本文只覆盖第一个子项目：平台无关的 Rust 中文转换引擎。AI 与语音（Rust 层）、macOS 输入法（IMKit + FFI 桥接）、iOS 键盘扩展各自另立 spec（2026-09-21 修订：原列「iOS 键盘 UI、FFI 桥接、AI 云端、语音、macOS 输入法」）。

## 1. 背景与目标

灵犀（Lingxi）是面向现代苹果生态（macOS 与 iOS 16+）的 AI 中文输入法——键盘与语音都以 AI 为基底，本引擎是离线毫秒级的地板而非天花板（2026-09-21 修订：原写「面向 iOS 16+ 的中文输入法」）。Open Core 模式：Rust 核心开源，Swift UI 闭源上 App Store。核心引擎是最大的技术未知，因此第一个子项目先把它打穿。

v1 目标：给定按键序列（全拼或小鹤双拼），在毫秒级内返回与苹果原生输入法（macOS 简体拼音 / iOS 键盘）同构的候选列表（整句在前、前缀词在后；2026-09-21 修订：原写「与 iOS 原生键盘同构」），支持部分上屏续打、上屏后联想、越用越准的用户学习；在命令行里可复现地评测准确率、延迟与内存。

## 2. 范围

**v1 包含**
- 全拼与小鹤双拼；简拼与末尾半音节。
- 整句转换（词级 bigram 加束搜索 Viterbi）加逐词候选。
- 用户学习：选择计数、手动拼词建词、个人二元三元 n-gram，防抖落盘。
- 上屏后联想（bigram 后继）。
- `.lx` 只读 mmap 数据容器；两份基础数据 `seed.lx`（随包）与 `base.lx`（下载）。
- 数据生产工具：Rime `dict.yaml` 导入器、TSV 导入器、语料统计、打包。
- 命令行：查询、解释、评测、基准。

**v1 不包含**（记入 v2 候选）
- 模糊音、敲错纠错、英文模式、emoji、快捷候选（日期等）。
- 合成中间的光标编辑与插入。
- 按键级下一字概率（AI 动态热区的数据源）。
- 神经重排；只留 `SentenceScorer` 接缝。
- 词库下载、校验、更新逻辑（宿主子项目负责）。
- 其他双拼方案（自然码、微软、搜狗）；结构上只是加表。

## 3. 关键决策与理由

| 决策 | 选择 | 理由 |
|---|---|---|
| 子项目顺序 | 引擎 → AI + 语音（Rust 层）→ macOS 宿主（IMKit + FFI）→ iOS 键盘扩展（2026-09-21 修订：原为「引擎 → iOS UI → FFI 集成 → AI → 语音 → macOS」） | 引擎是最大未知，且不依赖 UI 即可测；AI 与语音是产品基底且平台无关，先于任何宿主；macOS 无内存沙盒、可端侧语音，先做第一个宿主 |
| 参考项目 qingjian（GPL-3.0-or-later） | 只学设计，不依赖不复制代码 | 依赖或复制会把闭源 UI 拖成 GPL，Open Core 失效 |
| 参考项目 rime-ice（GPL-3.0 only） | 数据通过导入器使用，`base.lx` 以 GPL 分发且不进 App Store 包 | 数据是运行时读取的独立作品，不传染代码；不进安装包绕开 App Store 与 GPL 的灰区 |
| 参考项目 squirrel / librime | 只学设计 | 引擎走 Rust 自研（方案 A），不封装 librime |
| 引擎算法 | 词级 bigram 加束搜索 Viterbi，音节 DAG 处理切分歧义 | 成熟、毫秒级、mmap 友好；先测基线再决定是否上 trigram 或神经重排 |
| 词 id | 词库槽下标即语言模型词 id，同一文件 | 省一次哈希与一份词文本；代价是词库与语言模型绑定版本 |
| 音节 id | 按拼音字母序编号 | 声母与前缀天然对应连续 id 区间，简拼查询变成区间收窄 |
| 插值 | Jelinek-Mercer，λ 在构建期固定 | 运行时只查一次表；调 λ 需重建，几分钟 |
| 学习数据的键 | 文本，不用词 id | `seed.lx`、`base.lx` 词 id 空间不同，重建也不迁移 |
| 建用户词的条件 | 只在用户手动分段拼出时 | 引擎自己的整句输出不当作用户意图学，避免自我强化 |
| 并发 | 引擎单线程；落盘线程收不可变快照 | 宿主是单线程调用；不引入 DashMap |
| 落盘格式 | TSV，原子写 | 肉眼可查可手改；体积小 |
| 代码许可 | MIT OR Apache-2.0 | Rust 惯例，Apache 带专利授权 |

## 4. 验收指标

| 指标 | v1 目标 | 度量方法 |
|---|---|---|
| 整句字准确率 | ≥ 85%，top-1 | 留出维基 1% 与手写 200 句各自达标；留出 LCCC 只报数字 |
| 整句首选率 | 报告，不设底线 | 同上三个集合 |
| 单键查询延迟 | p99 ≤ 5ms | `lingxi-cli bench`，Apple Silicon Mac，Release；真机数字留给宿主子项目（2026-09-21 修订：原「第三子项目」） |
| 引擎匿名内存 | ≤ 15MB | `phys_footprint` 分开匿名与映射页 |
| `base.lx` 体积 | ≤ 40MB | 构建报告 |
| `seed.lx` 体积 | ≤ 8MB | 构建报告 |
| 测试覆盖率 | ≥ 80% | `cargo llvm-cov`，CI 卡线 |

85% 是对 bigram 方案的经验估计，未在本项目语料上验证；评测工具是 v1 第一个必须交付的东西，基线出来后再决定是否调整目标或算法。

## 5. 仓库、许可与架构约束

### 5.1 仓库
- 路径 `/Volumes/TBU/Workspace/Lingxi/lingxi-core/`，独立 git 仓库，将来公开。`Lingxi/` 目录是私有仓库（架构笔记、截图与以后闭源的 Swift UI；`lingxi-core/` 在其 `.gitignore` 中，不嵌套、不做 submodule）。Open Core 的边界就是目录边界：`lingxi-core/` 内全部公开，其外全部私有；不要把私有笔记放进 `lingxi-core/docs/`。
- 技术名 `lingxi`，crate 前缀 `lingxi-`，数据容器后缀 `.lx`。
- 许可 `MIT OR Apache-2.0`。
- Rust stable，edition 2024，`rust-toolchain.toml` 钉版本。

### 5.2 架构硬约束（写入仓库 CLAUDE.md，CI 检查）
- 引擎及其依赖不调用任何系统 API、不联网；文件 I/O 只出现在明确的加载与落盘入口。判定标准：宿主从 iOS 键盘扩展换成 macOS IMK 或 CLI，引擎一行不改。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`（门面）。`serde` 只准出现在 `tools/` 与 `lingxi-cli`；`tokio` 不进任何引擎 crate。`rayon` 只准在 `tools/`。
- `unsafe` 只允许出现在 `lingxi-format` 的视图代码，每处注明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）。
- 每个源文件 200–400 行，上限 800；函数 50 行内；嵌套不超过 4 层。
- 引擎对外接口按值返回新对象，不暴露内部可变引用。

### 5.3 crate 结构（依赖单向无环）

```
lingxi-format     .lx 容器：header、分节表、零拷贝 Table<T>/Text、写入器。无兄弟依赖
     ▲
lingxi-pinyin     音节表、音节 trie、SyllableSpec、双拼 Scheme 解码（小鹤表）
     ▲
lingxi-dict       词库视图：u16 音节键排序数组加词槽，按位置二分收窄；多词库聚合查询
     ▲
lingxi-lm         词级 bigram CSR 视图；查表与回退（只依赖 format，不依赖 dict）；读取端在分期 2 交付（2026-09-20 修订）
     ▲
lingxi-engine     Engine 门面：composing 状态机、音节 DAG、词图与束 Viterbi、候选组装、排序、上屏、联想、trait 接缝
     ▲
lingxi-learning   用户词、选择计数、个人 n-gram 的内存表与防抖落盘；实现 Learner
     ▲
lingxi-cli        query / explain / eval / bench
tools/lx-build    Rust：Rime 与 TSV 导入器、语料统计、剪枝、插值量化、打包 .lx、多音字报告
tools/corpus      Python：维基与 LCCC 下载、OpenCC 繁转简、清洗切句、留出集抽样
```

`lingxi-engine` 定义两个 trait 接缝：
- `Learner`：用户词视图、个人权重、个人 n-gram 概率、上屏回调。v1 由 `lingxi-learning` 实现。
- `SentenceScorer`：对前 K 条整句重打分。v1 只有空实现。

## 6. 数据模型

### 6.1 `.lx` 容器（`lingxi-format`）
- Header 32 字节：魔数 `LINGXI` 加两字节零、格式版本 u16、种类 u16（`Base`、`Learning` 预留）、分节数 u32、构建 id u64、音节表哈希 u64。哈希放 Header 而不放 META，是为了让引擎不用解析 TOML。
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
- 多词库：`&[&Dictionary]` 逐个查询后合并，来源无关。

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
- 双拼解码：两键一音节，`(声母键, 韵母键)` 展开为候选音节，按音节表过滤，方案设计保证过滤后唯一；结尾单键是半音节（声母区间）。解码结果与全拼同为 `SyllableSpec` 序列，下游不知道双拼存在。
- 全拼：不预先定死切分。在按键偏移上建**音节 DAG**：从每个偏移出发，trie 给出所有合法完整音节边与前缀边（声母简拼、半音节）；撇号强制边界。
- 无法解释的按键（如全拼开头的 `i`、双拼无效键对）产生占位边，两种方案统一长度 1，文本为原始字母；只在某个按键偏移没有任何真实入弧时才加（2026-09-20 修订（计划 3）：原写双拼一对；双拼的末尾半音节边随时能重新对齐，「一对」反而需要对齐状态，`placeholder_len` 随之删除）。

### 7.2 词图与束搜索（`lingxi-engine::lattice`，2026-09-20 修订（计划 3）：原名 `sentence`）
- 节点是按键偏移 0..=n。格子 = (起点, 音节路径)，路径长度 ≤ 8 音节；每个起点最多枚举 64 条路径，长音节优先。
- 每格查词库取前 6 个词，简拼格子取前 20；结果进 `SpanCache`，键是 (起点, 音节路径)，一次合成内不失效，合成结束清空。
- 每节点保留束宽 8 条部分路径 `{ score, back: (prev_node, prev_idx), arc }`，`arc` 含词 id、起点、是否全精确音节与音节边界（供 preedit 与 explain）。同一节点按末词合并（Viterbi merge）：同一 `word_id` 只留最高分，再取前 8；排序 `(score desc, word_id asc, prev_idx asc)` 全确定（2026-09-20 修订（计划 3）：bigram 下未来只看末词，不合并会让 8 个槽被同词不同历史占满）。
- 转移分：静态 bigram（首词查 `SSUC`），未命中用一元加回退惩罚 -4.0；无语言模型的 `Base`（如 `sample.tsv`）退化为一元对数概率，只用于测试状态机与排序规则，不测准确率（2026-09-20 修订（计划 3））；再与个人 n-gram 插值 `P = (1-μ)·P_static + μ·P_personal`，`μ = c/(c+K)`，K = 8，封顶 0.5。个人三元用绝对折扣 0.75 回退到二元，二元按 0.8 与一元插值。
- 三元上下文靠回指近似：取前驱的前驱作前二词，不扩状态。
- 增量：节点 j 的束只依赖前 j 个键与首词上下文。追加键只算新节点（对每个起点 i<j 枚举恰好落在 j 的音节路径，查词后从节点 i 的束转移）；退格丢最后节点；部分上屏、上下文变化或 `reset` 整体重放。分期 3 就按此结构实现，`SpanCache` 与 `bench` 留分期 5；性质测试保证逐键结果等于整体重算、且节点 j 在全序列上算再过滤等于在前缀上算（2026-09-20 修订（计划 3）：原计划增量在分期 5，先做全量再改增量是把核心循环写两遍）。
- 占位边分 -30.0，保证路径总能走通。
- 首词上下文：本次合成已上屏段的末词，否则引擎记住的上一次上屏末词；两者都没有时用 `SSUC`（`<s>` 后继）；`reset()` 清空（2026-09-20 修订：补 `<s>`）。
- 输出前 K = 3 条全覆盖路径，按文本去重。只有第一条进候选列表，其余只供 `explain` 与（分期 4 的）`SentenceScorer` 重打分。

### 7.3 候选组装
1. 覆盖全部剩余按键的最优整句（`Sentence`/`Owned`）；若它是单个词库词，退化为 `Static` 并与下面去重；若全是占位弧，为 `Raw`/`Owned`（原字母），让空格也能把无法解释的输入上屏（2026-09-20 修订（计划 3））。
2. 前缀候选：覆盖最长前缀的词优先；同长度先分两层：路径上全部音节都是完整音节的词在前，含半音节或简拼匹配的词在后（2026-09-20 修订：全拼 `xian` 时「西安」「线」排在「想」前；分期 3 实现）；层内按与 §7.2 相同的转移分排序（前词取首词上下文：命中 bigram 用 bigram，否则一元 + 回退惩罚；分期 4 再加个人权重）；逐级缩短至单字（2026-09-20 修订（计划 3）：原写「一元 + 上下文 bigram（有则加）」，命中与未命中不可比，改为同一套分数）。
3. 按文本去重。首帧最多 64 条；`candidates(offset, limit)` 分页取更多。
- 单次合成按键上限 48（含已上屏段的键），超出的字符忽略并在 `Frame` 里标记。

### 7.4 上屏流程
- `Select(i)` 选中全覆盖候选：`Frame.commit = Some(已上屏段文本 + 候选文本)`，合成清空，引擎记住末词（`Static` 是词本身，整句取末弧的词，以占位弧结尾或 `Raw` 记无），调用 `Learner::on_commit`（分期 4；分期 3 只留调用点）。`i` 越界回显当前状态（2026-09-20 修订（计划 3））。
- 选中部分候选：追加到已上屏段 `{text, last_word, keys}`，剩余按键以该词为上下文重放。
- `Space` 等于 `Select(0)`（无候选回显）；`Enter` 上屏「已上屏段文本 + 剩余原始字母」（合成为空回显）；`Backspace` 在有剩余按键时删一个键，剩余按键为空且有已上屏段时恢复上一段（其键回到剩余按键，上下文回退）；`Escape` 清空合成不上屏、不清引擎记住的上次上屏末词，`reset()` 两者都清（2026-09-20 修订（计划 3））。
- `predictions(limit)` 返回当前上下文词（本次合成末段末词，否则上次上屏末词）的 bigram 后继，`Static` 候选、`key_span` 为 0；无语言模型或无上下文词返回空；不依赖合成是否为空，何时展示由宿主决定（2026-09-20 修订（计划 3））。
- preedit 格式：已上屏段各成一个 `Committed` 段；剩余按键按最优整句路径的音节边界分 `Pending` 组，组间空格（全拼即按音节分组的原始字母，双拼即两键一组的原始键）；占位弧显示为 `Raw`。整句路径必然全覆盖，不再有「未匹配尾部」（2026-09-20 修订（计划 3））。

### 7.5 引擎 API

```rust
pub struct Engine { /* base, config, composition, lattice, last_commit_word, learner */ }
impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Self;
    pub fn with_learner(self, learner: Box<dyn Learner>) -> Self;
    pub fn handle(&mut self, event: KeyEvent) -> Frame;
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>;
    pub fn predictions(&self, limit: usize) -> Vec<Candidate>;
    pub fn explain(&self) -> Explain;   // 中选路径逐弧分数拆解 + ≤5 条落选全覆盖路径（2026-09-20 修订（计划 3））
    pub fn reset(&mut self);
}
pub enum KeyEvent { Char(u8), Backspace, Space, Enter, Select(u16), Escape }
pub struct Frame {
    pub preedit: Vec<PreeditSegment>,   // { text: String, kind: Committed | Pending | Raw }
    pub candidates: Vec<Candidate>,
    pub commit: Option<String>,
    pub has_more: bool,
    pub truncated: bool,
}
pub struct Candidate { pub text: TextRef, pub key_span: u16, pub kind: CandidateKind }
pub enum TextRef { Static { word_id: u32 }, Owned(String) }
pub enum CandidateKind { Sentence, Word, Char, Raw }
pub struct EngineConfig { scheme: InputScheme, beam_width, span_candidates, abbrev_span_candidates, max_candidates, /* 其余见附录 B */ }
// 2026-09-20 修订（计划 3）
pub struct Explain { pub chosen: Vec<ArcTrace>, pub losers: Vec<(String, f32)> }
pub struct ArcTrace { pub text: String, pub key_range: (u16, u16), pub unigram: f32, pub transition: f32, pub total: f32 }
```

- `Base` 由路径打开：`Base::open(path) -> Result<Base, Error>`。引擎一次只持有一份；宿主换数据时重建引擎。
- `TextRef::Static` 供宿主子项目（FFI）零拷贝（2026-09-21 修订：原「第三子项目」）：Swift 端从 mmap 基址加 `SLOT[word_id]` 的偏移读文本。合成整句必然是新字符串，走 `Owned`。
- 所有可调常数集中在 `lingxi-engine/src/constants.rs`（2026-09-20 修订（计划 3）：不另建 `ranking/` 目录），`EngineConfig` 可覆盖，`EngineConfig::set(name, value) -> Result<(), Error>` 承接 CLI `--tune 名=值`，未知名字报错并列出合法名。
- `handle` 永不 panic、永不返回错误。

## 8. 学习与落盘（`lingxi-learning`）

### 8.1 Learner trait（定义在 `lingxi-engine`）

```rust
pub trait Learner {
    fn user_words(&self) -> Option<&Dictionary>;
    fn weight(&self, text: &str) -> f32;
    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)>; // (logp, μ)
    fn on_commit(&mut self, segments: &[CommittedSegment], context: Option<&str>);
}
pub struct CommittedSegment { pub text: String, pub syllables: Vec<u16>, pub source: SegmentSource }
pub enum SegmentSource { Static(u32), User, Sentence, Raw }
```

### 8.2 内存表
- 字符串驻留：文本 → u32 id，一张表。
- 选择计数：id → 次数；上限 5 万条，超限整体减半并丢弃归零项。`weight(text) = min(ln(1 + 次数), 上限)`。
- 用户词：音节键 → 文本 id；上限 2 万条。**只在一次上屏由两段以上部分选择组成时建词**，词长 ≤ 8 字；音节键取合成时的音节路径，不推读音。变更时用 `Dictionary::Owned` 重建视图。
- 个人 n-gram：二元与三元计数，上限 10 万转移，超限整体减半。按空格接受的整句只更新 n-gram，不建词。
- 最坏总占用 ≤ 5MB。

### 8.3 落盘
- 三个 TSV：`words.tsv`（音节键、文本、建词时间）、`counts.tsv`（文本、次数）、`ngram.tsv`（前文、词、次数）。首行 `# lingxi-learning v1`。文本字段禁止制表符与换行，写入前校验，违规条目丢弃并计数。
- 原子写：临时文件加 rename。触发：`on_commit` 后防抖 2 秒；`reset()` 时若有脏数据立即写。
- 落盘线程只接收不可变快照（channel 传 `Arc<Snapshot>`），主线程不等待。
- 加载：坏行跳过并计数；整文件解析失败改名为 `*.corrupt` 后从空表启动。加载失败永不阻止引擎启动。
- 目录由宿主注入。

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
- 每个 crate 用 `thiserror` 定义错误；引擎统一 `lingxi_engine::Error`。分类：`Format`（魔数、版本、越界、对齐）、`Io`、`Data`（音节表哈希不符、构建 id 不符）、`Learning`（落盘失败，仅记日志）。
- 加载路径全 `Result`；按键路径无 `Result`、无 panic，非法输入退化为原始字母 preedit。
- 日志只用 `log` 门面，引擎不带实现。
- 属性测试保证：任意 `KeyEvent` 流（含 `Select`/`Space`/`Enter`/`Backspace`/`Escape`）不 panic；preedit 的按键总数恒等于已输入键数；候选 `key_span` 不超过剩余键数。
- `eval` 读评测集：列数不对、按键含非法字符报行号退出；词库无语言模型不报错，报告醒目告警（2026-09-20 修订（计划 3））。

## 11. 测试与评测

### 11.1 测试（TDD，覆盖率 ≥ 80%）
- `lingxi-format`：写读往返、坏头拒绝、越界分节拒绝、`Owned` 与 `Mapped` 行为一致。
- `lingxi-pinyin`：音节表与字母序不变量（约 412 条，以静态表为准）、trie 匹配、切分用例（`xian` / `xi'an`、`nh` 简拼、末尾半音节、撇号）、小鹤全表含零声母与 `v` 键歧义过滤。
- `lingxi-dict`：样例词库上精确、前缀、简拼、区间跳块、多词库合并、线性扫描阈值边界。
- `lingxi-lm`：CSR 二分、插值算术、量化误差上界、`successors` 排序。
- `lingxi-engine`：`scorer` 五种转移、`arcs` 的 6/20 截断与占位插入、`beam` 末词合并与确定序、手搭小词图的 Viterbi、增量与整体重算结果一致、节点 j 只依赖前 j 键、候选顺序与分层、上屏状态机、联想、`explain`、`EngineConfig::set`、`TextRef` 解析。整句用例的语言模型固定件是 `assets/sample/sample-bigram.tsv`（`prev\tnext\tlogp`，`<s>` 为句首），引擎以 feature `testkit` 暴露构造函数给 `lingxi-cli` 的测试，不提交二进制 `.lx`（2026-09-20 修订（计划 3））。
- `lingxi-learning`：计数与衰减、建词条件、n-gram 折扣、落盘往返、坏行与坏文件容错、快照不阻塞。
- 端到端黄金用例（`assets/sample`）：小鹤 `hcde` 首选「好的」、全拼 `nihao` 首选「你好」、全拼 `xian` 精确层 `先 西安 线` 在 `想` 前、整句转换、部分上屏续打、退格恢复段、`Enter` 原样上屏、`Escape` 不清记忆、联想（2026-09-20 修订（计划 3）：补 `xian` 分层与整句/上屏用例）。
- 学习回归：手写 200 句喂两遍，第二遍字准确率 ≥ 第一遍，指定用例翻转。
- CI：fmt、clippy `-D warnings`、test、llvm-cov 阈值、`cargo audit`、`cargo check --target aarch64-apple-ios`。

### 11.2 评测（`lingxi-cli`）
- `query <按键> [--scheme xiaohe|quanpin] [--explain]`：打印 preedit 与候选；`--explain` 打印中选路径逐弧分数拆解（词、键区间、一元、转移、累计）与 ≤5 条落选全覆盖路径的文本与总分；`--tune 名=值` 同 `eval`（2026-09-20 修订（计划 3））。
- `eval --set <tsv> --scheme <s> --dict <lx> [--tune k=v ...] [--limit N] [--report <path>]`（2026-09-20 修订（计划 3））：三列 TSV 按方案取第 2/3 列，跳过 `#` 与空行；每句 `reset()` 后逐键 `handle` 并计时；末帧 `candidates[0]` 覆盖全部键即为假设，否则假设为空。**按键数超过 `max_keys` 的句子跳过并计数**（维基全拼 17.4%、小鹤 3.2% 超限），报告标明评测子集占比，全集用 `--tune max_keys=96` 另跑作附表。指标：整句首选率；字准确率 = 按位置匹配字数 / 参考总字数（长度不等的多出或缺少部分全算错）；按参考长度分桶（≤5 / 6–10 / 11–15 / 16+）的字准确率；每键延迟 p50/p99（µs）；总耗时；前 20 条错例。报告为 markdown，含 dict 路径与字节数、集合、方案、`--tune` 覆盖值、生效的 `EngineConfig`、是否有语言模型、OS/arch、release 标记；日期由 `Makefile` 放进文件名 `docs/eval/<日期>-<集合>-<方案>.md`，CLI 不引入日期库。`Makefile` 的 `eval` 目标一次跑 3 集 × 2 方案。
- `bench`：30 键长输入逐键延迟；加载后 `phys_footprint` 的匿名与映射拆分。
- 评测集：`heldout-wiki.tsv`、`heldout-lccc.tsv`（生成，gitignore，配方固定）；`assets/eval/hand-200.tsv`（入库；同三列格式，`#` 行为注释含来源与许可声明；200 句原创手机日常输入，纯汉字、4–20 字，覆盖聊天/工作/购物出行/饮食家庭与刻意的多音字、口语助词；按键由修正后的 `lx-build keys` 生成，人工核对的是按键而非句子——它是唯一不与词库同源的尺子；200 句的字准确率置信区间约 ±2 个百分点，是 sanity check 不是统计结论）（2026-09-20 修订（计划 3））。

## 12. 分期
0. 仓库骨架、CI、`lingxi-format`、`assets/sample`
1. `lingxi-pinyin`、`lingxi-dict`、`lingxi-cli query`，样例数据跑通
2. `tools/corpus`、`lx-build`、`lingxi-lm` 读取端与 `Base.lm`，产出真实 `seed.lx` 与 `base.lx` 及构建报告（2026-09-20 修订：读取端从分期 3 提前，写读同期往返测试）
3. 整句转换（接入 `lingxi-lm`，增量节点结构）、候选组装分层、上屏状态机与联想、`eval`/`query --explain`/`--tune`、`lx-build` 主读音平局修正与数据重建、`hand-200.tsv`，跑出三个集合的基线报告与 `--max-successors 256` / `--min-bigram 4` 剪枝对比并定 `Makefile` 参数；85% 不是本分期门禁，不到就在报告里写数据分析（2026-09-20 修订（计划 3））
4. `lingxi-learning` 与落盘，学习回归测试
5. 性能收口：`SpanCache`、`lookup_top(specs, n)`、`bench`、`--tune` 调参，验收报告（2026-09-20 修订（计划 3）：增量路径前移到分期 3）

## 13. 风险与未验证假设
- iOS jetsam 是否计入干净映射页：iOS 宿主子项目 spike 验证（2026-09-21 修订：原「第三子项目」）。
- 85% 字准确率是经验估计；基线不到时先看数据（剪枝、切词、多音字），再看算法（trigram、神经重排）。
- 腾讯词向量按字推音的多音字错误会被语言模型放大；构建报告盯数量，必要时对未覆盖多音字词提高准入阈值。
- rime-ice 上游「华宇野风系统词库」来源不清；我们以 GPL 分发 `base.lx` 并不进安装包，把风险限制在下载服务侧。
- Mac 延迟是真机的量级参考，不是保证。
- 评测按键由读音表生成，与词库读音同源；手写 200 句的人工核对是唯一独立尺子。

## 14. 参考项目与使用边界
- `/Volumes/TBU/Github/qingjian`（GPL-3.0-or-later）：学 crate 分层、`.qj` 容器、词图与束搜索、个人 n-gram 插值、评测方法；不复制代码。
- `/Volumes/TBU/Github/rime-ice`（GPL-3.0-only）：数据经导入器进入 `base.lx`，以 GPL 分发；小鹤映射表作为核对事实。
- `/Volumes/TBU/Github/squirrel`（GPL-3.0）与 librime（BSD-3）：只学 schema 与 translator 设计。
- `/Volumes/TBU/Github/KeyboardKit`：tag `8.9.0` 及以前为 MIT 源码；与本子项目无关，留给 UI 子项目。

## 附录 A：小鹤双拼映射（公开方案事实）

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
| 格子候选数 / 简拼格子候选数 | 6 / 20 | engine |
| 词最大音节数 | 8 | engine |
| 每起点最大音节路径数 | 64 | engine |
| 合成按键上限 | 48 | engine |
| 首帧候选上限 | 64 | engine |
| 回退惩罚 / 占位边分 | -4.0 / -30.0 | engine |
| 占位边长度（2026-09-20 修订（计划 3）） | 1 键，两种方案相同 | engine |
| 整句备选条数 K | 3 | engine |
| 个人插值 K / μ 上限 | 8 / 0.5 | engine |
| 三元绝对折扣 / 个人二元插值 | 0.75 / 0.8 | engine |
| 个人权重上限 | ln(1 + 64) | engine |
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
| 学习表上限 | 计数 5 万、用户词 2 万、n-gram 10 万 | learning |
| 落盘防抖 | 2 秒 | learning |

这些值多数与 qingjian 的取值相同，属于文献常见量级，不是从其代码复制；v1 用 `--tune` 在留出集上重新扫描。
