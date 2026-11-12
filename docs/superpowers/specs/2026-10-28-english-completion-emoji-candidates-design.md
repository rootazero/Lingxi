# 英文补全与 Emoji 候选设计

日期：2026-10-28
状态：已批准（2026-10-28）；Emoji 插槽、搜索面板与资源边界由 [2026-11-12 输入工具设计](2026-11-12-input-utilities-design.md) 的 §6 取代。英文补全部分继续适用。

## 1. 意图

让灵犀在中文输入状态下具备接近 macOS 原生输入法的两类本地能力：

- 输入 `applic` 时得到 `application、啊、阿…`，而不是英文与中文互斥。
- 输入 `ok` 时得到 `OK、👌…`；输入 `haha` / 双拼对应编码时得到 `哈哈、😄…`。
- “英文候选”和“emoji 候选”在偏好设置中独立开关，默认开启。

两项都属于 L1 本地候选，不调用 AI、网络或 macOS 私有输入法接口。目标不是复刻苹果内部实现，而是实现截图确认的外部行为。

## 2. 当前问题与约束

- `core/crates/engine/src/candidates/assemble.rs` 只装配精确英文；`EnglishIndex` 只有精确查询。
- `apple/macos/Sources/InputController/InputController.swift` 的旧 Swift 英文前缀补充只在 Rust 无候选时保留，因此中文出现时补全被清空。
- 当前没有 emoji 资源、索引、候选类型或设置。
- 既有 `docs/superpowers/specs/2026-10-27-mixed-input-ranking-design.md` 的“明确中文优先”继续有效，但这次新增英文前缀补全，并明确：没有完整、全 Exact 中文整词时，英文精确词/补全可排在普通拼音候选前。
- 英文资源继续独立于中文 `.lx`；资源不可变、按键路径不做磁盘 I/O；英文与 emoji 选择不得污染中文学习或成为中文 n-gram 上下文。
- 参考 qingjian / Rime 的行为与架构，不复制其 GPL 代码或数据。emoji 数据从 Unicode CLDR 与 Unicode emoji 数据重新生成并保留 Unicode License v3。
- 不使用 REA 或私有框架作为实现依赖；现有截图和公开数据足以定义需求。

## 3. 目标与非目标

### 目标

1. 一个 Rust 候选序列统一承载中文、英文精确词、英文前缀补全与 emoji。
2. 全拼、双拼共享行为；emoji 依据候选显示文本而非拼音编码查询。
3. 排序稳定、去重稳定，分页与数字键选择不因补全出现而跳动。
4. 两个设置保存到 `config.json`，旧配置缺字段时默认开启，修改后按现有配置重载边界生效。
5. 资源缺失或损坏时只降级对应增强，中文 L1 继续工作。

### 非目标 / 反目标

- 不做英文拼写纠错、整句续写、英文 AI 推荐或 emoji 语义生成。
- 不做独立 emoji 面板、emoji 搜索框、颜文字/符号扩展。
- 不把英文或 emoji 加入中文词库，不让英文补全取代明确中文整词。
- 不在 Swift 与 Rust 各保留一套会产生重复候选的英文补全路径。
- 不为候选洪泛牺牲中文体验：首屏英文补全和 emoji 均有固定小上限。

## 4. 方案比较与选择

### 方案一：统一放进 Rust 候选装配（已选择）

扩展 `EnglishIndex`，新增独立 `EmojiIndex`，在 Rust 内完成查询、排序、去重和提交身份。Swift 只传配置、资源与渲染/提交结果。

优点：单一排序事实源；完整复用现有英文提交与学习隔离；双拼、分页和 FFI 行为一致。代价是需要扩展 Rust 资源与 FFI 契约。

### 方案二：修复 Swift 英文补充通道并新增 Swift emoji

改动初期较少，但两套候选装配会共同争夺顺序、去重和分页，且容易再次产生“有中文就无英文”的互斥行为，因此不采用。

### 方案三：集成 Rime 翻译器/OpenCC

引入另一套运行时和资源配置，不符合最小侵入与现有引擎边界，因此不采用。只参考 `table_translator` 的 `enable_completion` 和 emoji 开关语义。

## 5. 候选行为

### 5.1 英文精确词与补全

“英文候选”开关同时控制精确英文和英文前缀补全；关闭后移除这两类 L1 英文候选，不影响原始英文输入/回车上屏。

- 查询键是当前未提交的完整 raw ASCII 字母段；使用英文词典的折叠小写 key，显示文本沿用词典规范写法（如 `ok → OK`）。
- 前缀补全要求至少 2 个小写 ASCII 字母，且候选比已输入内容更长。含拼音分隔符、数字或符号的编码不生成前缀补全。
- 精确英文最多 1 个；当当前 raw 输入已有精确英文时，不再追加同一前缀的补全，避免 `ok` 被 `OK'd` 等词条淹没；没有精确英文时，前缀补全每帧最多 3 个。首版不做编辑距离纠错。
- `EnglishIndex` 利用现有有序 key 二分定位前缀区间，不对整个区间排序、不做全词表扫描：只遍历区间内的实测词频行（独立有序索引）维护 Top 3，rank-fallback 行按资源顺序取够即停，纯 fallback 区间的代价为 O(log n + 3)。
- 有实测词频的补全整体排在 rank-fallback 补全之前，组内分别按词频降序、资源原有确定性顺序；词频并列以词典 key 升序保证稳定。rank-fallback 不伪造词频。精确词不重复出现在补全中。（设计者决定）
- 产品偏好覆盖（2026-10-29，非词频）：受跟踪的常量表 `FALLBACK_COMPLETION_PREFERENCES`（`core/crates/engine/src/english.rs`）列出经批准的 `(trigger, key)`；当输入以 `trigger` 开头且 `key` 是资源中的 rank-fallback 补全时，它排在其余 rank-fallback 补全之前，但仍在所有实测词频补全之后。当前唯一条目为本节批准示例 `applic → application`（因发布资源全部为 rank-fallback，否则按 key 顺序会得到 `applicability`）。新增条目需要产品决定；它不是词频，也不改变 `ap`/`appl` 等更短输入的顺序。
- 英文补全使用 `CandidateKind::English`，与精确英文共用提交、曝光和学习隔离路径；提交的是完整补全词，而不是剩余后缀。

### 5.2 与中文的排序

在现有“全跨度、完整、全 Exact 中文整词”定义不变的前提下，只有真正完整匹配当前输入的中文词条可以进入中文优先层；完成的简拼候选仍按既有 L1 顺序参与普通候选排序，不因 `complete` 标记单独升层：

1. 全跨度、完整、全 Exact 中文整词层。
2. 精确英文（若有）。
3. 英文前缀补全（若有）。
4. 其他有效 L1 拼音候选，包括完成的简拼候选。
5. Raw 回退仍按现有规则保证可用。

因此 `applic` 没有完整、全 Exact 中文整词时是 `application、啊、阿…`；`ok` 是 `OK、👌、哦…`，不会把 `OK'd` 等前缀词放在来源中文之前。只有输入同时构成完整、全 Exact 中文整词时，中文才在英文候选之前；完成的简拼词/字继续遵循既有 L1 顺序。英文候选之间内部顺序始终是精确词、补全。

### 5.3 Emoji 装配

“emoji 候选”开关独立控制 emoji，不影响中文或英文来源词。

- 用中文候选原文查询中文表；用英文候选显示文本的折叠小写查询英文表。
- 只扫描排序后的基础 L1 中英文候选，不为 Raw、AI/L2、拼写纠错或其他派生候选生成 emoji。
- 从前往后找到第一个有映射的来源词，在其后插入 1 个 emoji；每帧最多 1 个，避免连续 emoji 挤占候选。
- 来源词与 emoji 保持相邻，例如 `哈哈、😄`、`水果、🍉`、`OK、👌`。单字来源词也保持这一相邻规则，即使 emoji 因此占用下一个数字候选位；这是对原生截图行为的明确取舍。若来源候选后已有英文/emoji 分组，装配顺序必须仍由 Rust 一次性决定，不能由 UI 再插槽。
- emoji 是独立 `CandidateKind::Emoji`，无 AI 星标；FFI 增加稳定 kind/flag 映射，Swift 将其作为普通本地候选渲染和选择。
- 选择 emoji 只提交 emoji 并结束本次组合；不提交来源词，不学习来源词，不进入中文 n-gram，不触发英文学习。

## 6. 数据与资源

### 6.1 英文

复用 `core/data/out/english-words.tsv` 的 `english-resource-v2` 和现有构建来源，不改变词典格式。此次只新增索引查询能力。

### 6.2 Emoji

新增版本化、只读 TSV 资源（建议 `emoji-annotations.tsv`），独立于 `.lx`：

```text
# lingxi-emoji-resource-v1 word emoji
哈哈	😄
水果	🍉
ok	👌
```

- 构建工具从 Unicode CLDR 中文/英文 annotations 提取关键词映射，并用 Unicode emoji 数据过滤为国际标准 emoji；保留多码点序列与 variation selector。
- 生成器纳入所有通过校验的 CLDR 标注词，不只保留截图词。将多对多标注反转成“来源词 → emoji”时，CLDR short name 与来源词完全相同的条目前置，其余按 CLDR 标注顺序、emoji 码点序确定稳定顺序；运行时只做精确 HashMap 查询，不做关键词搜索。
- 项目维护一个小型、明确审阅的覆盖表处理产品偏好，覆盖自动反转结果。首版固定截图示例为 `哈哈 → 😄`、`高兴 → 😊`、`可爱 → 🐶`、`水果 → 🍉`、`拥抱 → 🫂`、`信用卡 → 💳`、`牛 → 🐮`、`ok → 👌`；覆盖表是本项目数据，不来自参考项目。（设计者决定）
- 构建时校验 UTF-8、重复词、空字段、非法/非 emoji 值、条目与文件大小上限；加载失败时禁用 emoji 并保留诊断，不影响其他候选。
- 将资源与 Unicode License 纳入应用 bundle、构建/安装 manifest 的 SHA-256 完整性校验。
- 数据生成记录 CLDR/Unicode 版本和输入哈希；不得从 qingjian、rime-ice 或 rime-wanxiang 拷贝生成结果。

具体资源尺寸上限和构建脚本存放位置由实现者按现有 `core/data` 工具约定确定；不得因此放宽英文资源现有边界。

## 7. 配置、引擎与宿主接线

- `LingxiConfiguration` 新增 `englishCandidatesEnabled` 与 `emojiCandidatesEnabled`，JSON 键采用 `english_candidates_enabled` / `emoji_candidates_enabled`，缺字段均为 `true`。
- 偏好设置“输入”分类增加“英文候选”（说明含精确词和补全）与“Emoji 候选”两个复选框，复用现有读取、校验、保存、重置和运行时重载路径。
- Rust `EngineConfig` 增加对应布尔值；宿主在现有 engine 配置同步边界传入，避免每个按键读取配置文件。
- `RustFFIBackend` 在启动/重载英文资源同一边界加载 emoji 资源并交给 `Base`/`Engine`。资源路径由宿主解析，Rust 库不发现系统路径。
- 移除/停用旧 `injectEnglishSupplements` 的产品调用及候选面板补充通道，避免双生产者；历史 Swift `EnglishLexicon` 若无其他调用则一并删除，若仍有非候选用途则保留该用途。
- emoji 候选需要贯穿 frame/slice FFI、稳定选择身份、AI 快照边界和 Swift `CandidateSelectionPayload`；AI 内部没有 Emoji wire kind，沿用英文的基线索引策略显式映射为 AI `Raw`，同时从 `FullSpanAnchor` 排除，不得把 emoji 当作中文词或英文学习锚点。
- emoji 上屏可计入总 commit 次数，但汉字、中文词、英文词及英文分类统计均为 0；不新增中文/英文学习记录。（设计者决定）

## 8. 验证与验收

### Rust 单元/契约测试

- 前缀范围、最短长度、Top 3、频率/回退顺序、大小写显示、精确词去重、非法 raw 输入。
- `applic → application、啊、阿…`；`ok → OK、👌…`；真正完整、全 Exact 的中文整词仍在补全前；完成的简拼候选继续遵循既有 L1 顺序。
- 中文/英文 emoji 查询、只插一个、来源相邻、关闭开关、资源缺失降级。
- emoji 提交不学习中文/英文；英文补全提交沿用英文隔离；AI anchor 不消费 emoji。
- frame 与 slice 的分页、stable ID、kind/flag 在新增候选后保持一致。

### Swift/集成测试

- 配置缺字段默认 true、Codable roundtrip、两个开关独立保存并重载。
- 偏好设置复选框、辅助功能标识与重置默认值。
- 真实 Rust 资源下英文和中文同时可见；全拼与双拼中文 emoji 一致；选择补全/emoji 的上屏文本正确。
- bundle 包含 emoji 资源和许可证，manifest 校验能发现丢失或篡改。

### 性能

- 普通按键路径无资源磁盘 I/O、无全词表扫描、无全前缀区间排序。
- 在现有 L1 候选性能测试中增加常见两字母前缀与长前缀场景，分别记录 P50/P95/P99；L1 首次候选可见仍须满足 P95 ≤ 20 ms，英文补全不得造成回归。
- emoji 查询为有界候选扫描 + O(1) 平均哈希查询，不新增线程或长期后台任务。

## 9. 留给实现者的决定

- Rust 模块内 Top 3 的具体容器与既有代码风格。
- emoji TSV 的解析实现和生成脚本细节，只要满足本设计的版本、许可证、校验和资源边界。
- 偏好设置行在“输入”分类内的具体布局与现有 UI 组件保持一致。
- 测试 Fixtures 的具体构造位置，优先扩展现有 mixed-input、FFI 和配置测试。
