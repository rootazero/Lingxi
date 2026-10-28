# Lingxi 详细统计设计

日期：2026-10-28  
状态：已批准并实现，已通过集成验证
参考截图：`CleanShot 2026-10-28 at 9.31.26 AM@2x.png`  
参考项目：`/Volumes/TBU4/Github/qingjian`（只借鉴设计，不复制其实现代码）

## 1. 目标

把现有只显示学习目录与占位的「统计」页，改为真实、持久、可重启恢复的详细统计页：

- 今天、最近 7 天（含今天）、累计：汉字、中文词、英文词、上屏次数。
- 累计汉字的书籍折算、首次有输入日期、有输入天数。
- 英语词汇：见过、看熟（曝光至少 3 次）、上屏过、直接打出、本周新见。
- A1–C2：词表总量、见过、看熟、上屏过。
- 英文曝光来自真实候选展示；英文上屏与直接打出使用真实提交来源，不伪造数据。
- 安全输入、隐私模式、按应用禁用及暂停学习时停止记录；L1 始终可用。

非目标：英文候选译词、候选生词颜色、云端统计、输入日志、跨设备同步、按小时图表。

## 2. 方案选择与架构

采用 **独立 Rust 统计模块 + 现有 Host/FFI 串行通道 + AppKit 展示**。

不采用两种替代方案：

- Swift 重新计算提交分词与来源：会与 `CommittedSegment` 的真实语义产生双份口径。
- 扩展 `Learner`：学习器内部统计不是使用统计，且学习器生命周期与使用统计不应耦合。

数据流：

```text
Engine Commit / raw commit
        │  Rust UsageDelta（真实 segments 与来源）
        ▼
FFI Host ── 内存聚合 ── 现有 persist 边界 ── 本地 TSV
   ▲  │                                      │
   │  └─ English exposure / direct text commit│
   │                                         │
macOS 注入本地日历日                           ▼
   │                                  重启读取与折叠
   └─ typed statistics query → RustHostBridge → AppKit 统计页
```

### 2.1 模块边界

新增 `core/crates/statistics`，只负责：

- 按日使用统计聚合与查询。
- 英文词汇曝光、提交、直接打出聚合。
- CEFR 等级表解析。
- TSV 读取、追加、原子 compact。
- 不读取系统时钟、不创建线程、不依赖 AppKit，也不决定隐私策略。

`core/crates/engine` 新增内部 `UsageDelta` 及 Rust-only `Frame.usage` 元数据：

- `UsageDelta` 包含四项用量，以及本次英文候选词与直接英文词。
- `finish_commit` 从 `Commit.segments` 派生，中文词按真实 segments 计数；整句保留其 segment 边界。
- Raw Enter 等不经过 `finish_commit` 的提交路径显式构造 Raw delta。
- `Frame.usage` 不进入 C ABI；FFI 发布帧时消费一次，重复读取当前帧不会重复计数。

`core/crates/ffi` 的 `LxHostInner` 持有统计存储：

- `publish_frame` 在引擎确实产生 commit 时记录 delta。
- `set_learning_enabled` 同时切换统计记录门禁；候选专属的 `allow_learning=false` 不等同于全局隐私门禁，不能误删该次使用统计。
- 直写文本通过显式 Host API 记录；它只记录实际上屏文本，并区分候选英文与 Raw 英文。
- 统计文件损坏或不可写不能阻止 Host/Engine 创建和 L1 输入；内存统计继续可用，页面显示持久化状态。

### 2.2 时间边界

现有 `nowMs` 是单调时钟，不能换算当地日期。新增 Swift `StatisticsDate` 值：

- `dayKey`：本地 Gregorian `yyyyMMdd` 的 `UInt32`。
- `rollingWeekStart`：今天减 6 天。
- `currentWeekStart`：本地周一开始日。

macOS 在引擎事件前更新 Host 的当前 `dayKey`；曝光与直写提交显式携带日期；查询同时传入三个日期。Rust 只做 `DayKey` 排序与范围查询，不猜时区，也不引入日期依赖。

## 3. 计数口径

### 3.1 使用统计

- **汉字**：上屏文本中的 Han 字符数；一个字符计一。
- **中文词**：`CommittedSegment` 中含汉字的独立段计一；一次多段整句按段计数。中文段里的英文另按英文规则计数。
- **英文词**：ASCII 字母序列，允许内部 `'` / `-`；纯数字不计。英文候选与 Raw 英文都计入英文词数。
- **上屏次数**：每次 Host commit 或直写 `insertText` 计一，不按词数计。
- **今天**：`dayKey == today`。
- **最近 7 天**：`rollingWeekStart...today`，含今天共 7 个日历日。
- **累计 / 有输入天数 / 首次日期**：只由实际上屏记录产生；仅曝光不算有输入一天。
- 所有计数使用饱和加法，损坏输入不能造成整数回绕。

书籍折算只是 UI 格式化：从累计汉字不超过的参照书中选最厚一本；低于最小参照量时只显示累计字数。参照表包含《道德经》《论语》等，数值与文案属于 Lingxi 自身展示逻辑。

### 3.2 英语词汇

每个规范化英文词保存：

```text
word, seen, committed, used, first_seen_day, last_seen_day
```

- 规范化：小写；仅接受合法 ASCII 英文词，不保存整句或上下文。
- **见过**：`seen > 0` 的独立词数。
- **看熟**：`seen >= 3` 的独立词数。
- **上屏过**：`committed > 0` 的独立词数；来自 English 候选。
- **直接打出**：`used > 0` 的独立词数；来自 Raw 英文或直接英文上屏。
- **本周新见**：`first_seen_day` 落在本地本周且见过至少一次的独立词数。
- 同一个 `frame.generation` 内，同一个词只记一次曝光，避免竖排两次布局、重绘和导航重复计数；新 generation 可再次记曝光。
- 只有实际送达候选面板的可见英文候选参与曝光，未显示、被隐藏或屏幕约束失败的帧不计。
- CEFR 总览统计所有被追踪词；A1–C2 行只统计等级表内词。等级表外的合法英文仍可进入总览。

CEFR 资源使用带完整来源与许可的 `levels-en.tsv`：CEFR-J Wordlist 1.5（A1–B2）与 Octanove C1/C2 1.0。保留资源头署名，在资源 README、应用 About/许可说明及安装包中补齐 attribution；不引入 qingjian 代码或运行时依赖。资源缺失时总览仍可用，等级区明确显示不可用，不显示零值冒充完整词表。

## 4. 持久化与性能

复用现有 `learn` 数据目录，但使用独立文件：

- `usage-v1.tsv`：按日 delta 行；加载时折叠同日记录。
- `english-vocabulary-v1.tsv`：每个变更词追加完整快照；加载时同词最后一行生效。

记录曝光与提交只更新内存中的 `BTreeMap` / 词表和 dirty 集合，不在每次候选绘制时写文件。现有 `persist` 边界一次性追加 pending 变化；统计窗口打开查询前也可触发 flush。失败保留 dirty 数据以便下次重试。

journal 超过阈值时进行原子 compact：写同目录临时文件、flush、rename；usage 每天一行，vocabulary 每词一行。compact 不在候选曝光方法中执行。TSV 只含计数与单词，不含输入上下文、例句或所在应用。

这一设计利用 Rust 的固定类型、饱和计数、排序映射和紧凑值布局；当前 Host 已有串行队列，记录路径无需再加锁或创建并发线程。只有后续真实 profiling 证明 compact 阻塞时，才把 compact 移到宿主后台任务，不预先引入并发复杂度。

## 5. FFI 与 Swift 接口

新增版本化 `#[repr(C)]` 快照：

- `LxUsageCounts { hanzi, chinese_words, english_words, commits }`
- `LxUsageSummary { today, recent_7_days, total, active_days, first_day }`
- `LxVocabularyLevel { level, total, seen, familiar, committed }`
- `LxVocabularySummary { seen, familiar, committed, used, new_this_week, levels[6] }`
- `LxStatisticsSummary { size, version, available, levels_available, usage, vocabulary }`

所有公开 ABI 类型使用固定宽度整数、显式 size/version 与饱和转换；不跨 ABI 传 Rust `bool`、String、Vec 或引用。新增接口：

- 设置当前本地 `dayKey`。
- 记录一组实际可见英文候选及 generation。
- 记录直写文本提交及来源。
- 查询给定 `today / rollingWeekStart / currentWeekStart` 的统计快照。

`HostBackend` → `RustFFIBackend` → `RustHostBridge` 增加对应 typed 方法；Swift 侧返回不可变 `StatisticsSnapshot`。Preferences 通过 InputController 安装的真实 provider 闭包取得快照，不在 UI 层读取文件或另建引擎。

## 6. 页面与旧代码清理

保留现有分类、窗口与 `PreferencesLayout` / `PreferencesRowFactory`：

- 统计页使用独立可滚动内容，避免完整 A1–C2 表超出窗口。
- 使用 `NSGridView` 对齐三行用量表与六行等级表；数字使用等宽数字字体与千分位。
- 增加书籍折算、日期、本地统计与看熟阈值说明。
- 打开窗口、切换至统计页时刷新；数据不可用时显示真实错误状态。
- 英文等级资源不可用时隐藏表格数值并说明缺少资源，绝不把缺失显示成全零。

删除被替代的 `statisticsUnavailable` 占位项与“累计输入未实现”旧文案。学习目录和占用可保留为页面底部「本机数据」分区，但不与统计值混为一谈。

## 7. 测试与验收

### Rust

- 汉字、中文 segment、英文 token、纯数字、混合文本与 commits 口径。
- 今天、最近 7 天、累计、active days、first day。
- English 候选与 Raw 来源；同 generation 曝光去重；看熟阈值 3；本周新见。
- CEFR 总量与分级；缺失等级资源的状态。
- journal reload、重复行折叠、vocabulary 最后快照、原子 compact、损坏行与 I/O 失败。
- Engine commit / Raw Enter / L2 / AI confirm 只记一次；preview 不计。
- FFI size/version、null、饱和转换、隐私门禁与真实 Host 集成。

### Swift / AppKit

- 本地 `dayKey`、rolling 7 天与周一 week start，含跨月/跨年。
- FFI owned snapshot 解码与 unavailable/levels unavailable。
- 统计页真实数值、千分位、书籍折算、空数据、滚动与 Accessibility identifier。
- 偏好页打开与切换刷新；直写与候选提交不重复计数。

### 验证门禁

- 从 `core` 执行相关 crate 测试、fmt 与 Clippy。
- 从 `apple/macos` 执行 Swift 测试与构建。
- 执行资源/安装门禁，确认 CEFR 文件及 attribution 被打包。
- 完整统计页做真实 AppKit 渲染检查；不得用 fixture 数值冒充实机数据。
- 最终提交前检查 worktree diff、无占位旧代码、无未使用 API。

## 8. 实施拆分

1. Rust 统计类型、聚合、CEFR 与持久化。
2. Engine UsageDelta 与所有提交路径连线。
3. FFI / RustHostBridge typed 接口与隐私门禁。
4. macOS 真实事件、日期注入与 CEFR 资源打包。
5. AppKit 完整统计页与旧占位清理。
6. 测试、性能检查、构建安装门禁与提交。
