# Lingxi 辅助码活动表资源治理与用户导入设计

日期：2026-11-13
状态：待用户审批
工作区：`/Volumes/TBU/Workspace/Lingxi.worktrees/auxiliary-rebuild`
基线：`main` / `1bacc7fd`

> `compatibility` 字段与官方码表种类已由 [辅助码词库与按需下载设计](2026-12-22-auxiliary-code-tables-design.md) 修订：该字段不再有含义，可发布的官方表为笔画、万象、墨奇。本文的再分发授权规则仍然有效。

## 1. 意图

Lingxi 当前的辅助码运行时已经具备独立辅助段、稳定候选过滤、原始拼音上屏、generation 绑定视图、C ABI、macOS/iOS 设置与笔画资源管线。本轮要解决的是资源治理和功能连线：把活动码表从一个散落的文件路径提升为有身份、来源、版本、哈希和安装状态的资源；让自然码与小鹤作为明确的用户导入兼容方案接入；保持现有 L1 行为和跨平台运行时契约。

自然码、小鹤辅助码表目前没有足够的明确再分发授权。公开来源中，`metasequoiaime/msime-helpcode/NOTICE.md` 明确声明这些表没有明确再分发授权；`copperay/ZRM_Aux-code/README.md` 标注禁止商用；`rightester/xhup_ct/README.md` 说明数据来自 Android 应用提取且没有许可。它们只能用于结构、覆盖和行为研究，不能进入 Lingxi 随包资源、测试固定件或生成报告中的复制数据。

## 2. 目标

1. 建立通用辅助码表资源模型，区分随包资源和用户导入资源。
2. 继续使用现有 `AuxiliaryIndex` 作为热路径索引，避免让文件格式、许可或文件 I/O 进入按键路径。
3. 为每张表保存稳定 ID、显示名、兼容方案标签、取码规则、格式版本、内容 SHA-256、来源类型、来源说明和再分发状态。
4. 让 macOS 与 iOS 都能完成表的预览、原子安装、选择、卸载、配置迁移和错误诊断。
5. 保持只有一张活动表的运行时语义；表切换时清除辅助段、失效旧候选和旧注释，但保留普通拼音组合。
6. 让自然码/小鹤表可以作为用户导入的兼容方案被明确识别和使用。兼容标签只说明用户选择的方案，不代表 Lingxi 为该表取得了官方授权。
7. 将辅助码资源作为现有“词库”设置页的第三类资源，与“基础词库”“扩展词库”并列管理；输入页只保留辅助码运行参数，并提供跳转到词库页的入口。

## 3. 非目标与反目标

本轮不做：

- 不随包加入自然码或小鹤辅助码原始表、社区整理表或应用提取表。
- 不复制、依赖或改写 `msime`、`qingjian`、Rime 配置或其他第三方项目的代码和数据。
- 不新增自然码/小鹤双拼方案；输入方案与辅助码表方案保持两个独立维度。
- 不同时启用多张辅助码表，不做跨表并集或交集筛选。
- 不改变当前 L1 候选排序、候选身份、学习键、原始回车上屏和 AI/L2 契约。
- 不在 Rust 热路径解析 YAML、联网下载表、读取文件或启动 Tokio/Rayon 任务。
- 不把“兼容自然码/小鹤”写成“官方表”“官方授权”或类似产品文案。
- 不把表来源、辅助码或辅助段送进拼音词库、学习数据或 AI 请求。

失败方式也有明确反目标：损坏或缺失的活动表不能静默变成另一张表；表文件替换失败不能留下半份 manifest；配置迁移失败不能让 L1 失效；用户导入表不能覆盖当前活动表直到预览、校验和安装全部成功。

## 4. 已考虑的方案

### 方案 A：取得授权后随包内置

建立多表资源目录和完整发布清单，自然码、小鹤只有取得方案作者明确再分发授权后才随 macOS/iOS 发布。

优点是最终体验完整。缺点是当前无法凭已找到的公开材料完成数据交付，并且资源授权的持续维护会成为发布门槛。本轮不把外部授权当作已存在的前提，但设计保留无迁移接入点。

### 方案 B：通用运行时与用户导入，未授权表留在资源闸门外（采用）

内置笔画表继续走正式资源管线。自然码/小鹤以兼容标签进入用户导入流程；用户提供文件后，Lingxi 负责格式校验、统计、规范化、哈希、manifest、原子安装、跨平台同步和运行时使用。

这个方案能立即完成架构、功能和错误处理，不把未授权数据带进仓库。代价是本轮不能声称随包提供自然码/小鹤官方表，用户导入表的官方性由用户从来源渠道自行确认。

### 方案 C：从社区表和应用提取件重建

该方案无法证明数据独立生成，且会带来来源权利和准确性风险。它与 Lingxi 的数据治理规则冲突，排除。

## 5. 资源模型

### 5.1 资源目录

平台维护一个受控的辅助码表目录。目录中的每个表使用同名的两个文件：

```text
auxiliary/
  builtin-strokes.tsv
  builtin-strokes.manifest.json
  imported-<stable-id>.tsv
  imported-<stable-id>.manifest.json
```

macOS 目录位于现有应用配置/管理目录下；iOS 目录位于现有 App Group 的 `auxiliary/` 下。平台差异只影响根目录和文件生命周期，manifest 字段和安装规则相同。

内置笔画表继续使用现有发布文件名 `aux-strokes.tsv` 与 `aux-strokes-manifest.json`，平台加载层把它映射为稳定资源 ID `builtin-strokes`，避免改变既有包和验证脚本的文件契约。用户导入表使用平台生成的稳定 ID，不能由用户输入路径中的 `../`、绝对路径或符号链接决定。

### 5.2 Manifest

manifest 是资源身份和 provenance 的事实源，不把用户输入文件名当作身份。字段如下：

```json
{
  "schema_version": 1,
  "id": "imported-ziranma-<hash-prefix>",
  "display_name": "自然码辅助码（用户导入）",
  "compatibility": "ziranma",
  "format": "lingxi-aux-tsv-v1",
  "word_rule": "none",
  "table_sha256": "...",
  "source_kind": "user_import",
  "source_name": "用户选择的文件名",
  "redistribution": "user_supplied",
  "license_evidence": "user_supplied_or_unknown",
  "record_counts": { "read": 0, "usable": 0, "skipped": 0 }
}
```

`compatibility` 允许 `none`、`ziranma`、`xiaohe` 等稳定小写标签。它是用户选择的兼容目标，不是许可声明。`redistribution` 至少区分 `bundled_audited`、`user_supplied` 和 `blocked`。只有 `bundled_audited` 资源可以进入随包资源目录；当前只有内置笔画资源满足该状态。

用户导入 manifest 不复制来源文件的长篇说明，不把未核验的 URL 或许可证写成事实。平台只记录用户选择的文件名、导入时间、内容哈希和导入统计；需要作者授权的表必须由未来的资源评审显式转换为 `bundled_audited`。

### 5.3 输入格式

继续以 UTF-8 canonical TSV 为运行时格式：

```text
文本<TAB>小写码
```

同时保留当前受限的 `字=码` 兼容格式。导入器执行以下规则：空行、注释跳过；码必须是 1–16 个 ASCII 小写字母；文本按 Unicode 标量计数；重复记录去重；单次输入和记录数沿用 Rust 的 16 MiB、250,000 条记录、64 个 Unicode 标量和码长上限。预览和正式装载都调用同一个 Rust 解析器，避免“预览能过、运行时失败”。

本轮不把完整 YAML 解析器塞进引擎。需要导入 YAML 的用户先使用外部转换得到 canonical TSV；平台错误信息必须说明当前接受的格式。未来若确实需要 YAML，可新增离线转换器，不能扩大按键进程的解析边界。

### 5.4 与现有“词库”设置页的关系

辅助码表是资源类型，不是输入方案。现有词库设置页保留“基础词库”和“扩展词库”两个区块，并增加第三个“辅助词库”区块：

```text
词库
├── 基础词库
│   ├── 当前路径 / 来源 / 版本 / 可用状态
│   └── 既有基础词库状态
├── 扩展词库
│   ├── 当前路径 / 来源 / 版本 / 可用状态
│   └── 既有扩展词库状态
└── 辅助词库
    ├── 内置笔画
    ├── 用户导入：自然码辅助码
    ├── 用户导入：小鹤辅助码
    ├── 当前活动表选择
    ├── 导入辅助词库…
    └── 资源来源、规则、哈希、统计与删除
```

“辅助词库”区块复用词库页的资源列表、来源状态、错误提示和导入确认语义，但单独使用 `AuxiliaryTableCatalog`，不把辅助表伪装成 `base.lx` 或 `domain.lx`。列表中可以保存多张用户导入表，但运行时同一时间只激活一张；“安装到目录”和“作为当前活动表”是两个明确步骤，活动表变化才调用 Rust runtime。

macOS 的 `PreferencesCategory.dictionary` 页面负责三类资源的展示和管理；`PreferencesCategory.chineseInput` 页面只保留启用、触发键、注释、空段退格等运行参数，并将现有“导入辅助码表…”按钮改为“管理辅助词库”，跳转到词库页。iOS 主 App 的 `SettingsCategory.dictionary` 同样展示三类资源并管理 App Group 文件；键盘扩展只读取已提交的活动表，不能在扩展进程内导入或替换资源。

词库页上的“基础词库”和“扩展词库”继续遵守现有词库的替换/下载契约；本轮不把辅助表合并进 `dictionaryInfo` 的词条计数。辅助表的 `read/usable/skipped` 统计、`word_rule`、兼容标签和 provenance 状态使用独立的辅助资源行展示。

## 6. 运行时架构

### 6.1 Core

保留 `core/crates/engine/src/auxiliary/index.rs` 的 `AuxiliaryIndex` 作为不可变热路径索引，保留 `AuxiliaryWordRule` 和现有输入门禁。Core 只接收已经解析成功的 index，不认识文件路径、manifest、许可证或平台目录。

保留 `core/crates/engine/src/engine/auxiliary.rs` 的状态生命周期：配置和表切换清除辅助态并推进 revision；候选池重建时丢弃冻结证据；辅助退出后普通候选重新发布。继续保持 `filter.rs` 的候选类别白名单和稳定顺序，不在本轮引入精确码重排或码长重排。

需要针对本轮复核并修正的逻辑边界：

- 活动表卸载后 `available=false`，触发键立即回到宿主普通路径；
- 导入失败不能替换现有 index；
- 表切换、配置变化、方案切换、reset、focus/deactivate 都必须清除辅助段和冻结候选；
- 回车使用原始拼音键，不能包含引导符或辅助字母；
- auxiliary view 的 generation、window start、row count 和 annotations 必须来自同一已发布候选窗口；
- 无匹配候选时不能由空格或数字隐式选中隐藏的普通候选。

### 6.2 FFI

保留现有 `LxAuxiliaryConfig`、`LxAuxiliaryImportStats`、`LxAuxiliaryView`、`lx_auxiliary_inspect_table`、`lx_host_load_auxiliary_table` 和 `lx_host_auxiliary_slice` 的 ABI 语义。表身份和 provenance 由平台 catalog 持有，不把路径或 JSON 指针塞进 C ABI。

只做必要的 additive 调整：若平台需要在一次加载后取得规范化统计或诊断，扩展现有统计结构时使用 size/version 前缀；不修改 `LxHostConfig`、`LxFrame`、`LxCandidate` 的既有布局。任何新的结构都必须有布局、size/version、空指针、超限、generation 过期和 borrowed 生命周期测试。

`lx_host_load_auxiliary_table` 继续保持解析失败原子保留旧表的底层契约。平台在确认失败后必须主动卸载旧的“已选择表”或保留旧选择，具体策略由用户操作决定，但不能把旧表错误显示成新表已经生效。

### 6.3 Platform catalog

macOS 和 iOS 各自实现平台目录适配器，使用同一 manifest 字段和状态机：

1. 扫描受控目录，拒绝路径逃逸、符号链接、manifest/table 不成对和 ID 不匹配。
2. 校验 manifest schema、表 SHA-256、文件大小和 `redistribution` 状态。
3. 返回可显示的表列表：内置笔画、用户导入表、兼容标签、规则、记录数、当前状态和诊断。
4. 对选定表先调用 `inspect`；成功后再调用 `load`；成功后才持久化 active table ID。
5. 失败时保留 L1；若旧表仍是当前配置的有效选择，则继续使用旧表并显示“新表未切换”；若用户明确删除/禁用，则卸载并显示不可用状态。
6. 使用临时文件加 `rename` 完成安装，避免崩溃留下半写文件。

macOS 复用 `AuxiliaryCodeSettings`、`LingxiConfiguration` 和 `AuxiliaryBridge` 的现有入口；配置从单一 `tablePath` 迁移到 `activeTableID`，保留读取旧字段的兼容迁移。iOS 复用 `IOSAuxiliarySettings`、`AppGroupStore` 和 `RustFFIEngine`；配置同样保存稳定 ID/文件名而不是用户任意路径。

### 6.4 UI 与行为

词库页是资源管理的唯一入口：macOS 和 iOS 都在同一个“词库”页面并列展示基础词库、扩展词库和辅助词库。辅助词库行至少显示名称、兼容标签、当前/未选中状态、规则、记录统计、哈希摘要、来源状态和可用性；导入、选择、删除和失败原因都在该区块完成。

“辅助词库”区块不把未授权资源显示为官方资源。用户导入自然码/小鹤表时显示“用户导入 · 兼容自然码/小鹤”，而不是“自然码官方”或“小鹤官方”。内置笔画显示“Lingxi 内置 · 已审计来源”。

中文输入页仍显示“启用辅助码”“显示辅助码注释”“空辅助段保留原始输入”和触发键等运行设置；其资源按钮只导航到词库页，不再在两个页面各自实现一套导入流程。表资源切换后，输入页的状态文案显示当前活动辅助词库和实际生效结果。

候选窗口、辅助段、无障碍文本和 iOS 键盘入口继续沿用现有实现。表资源目录重构不能改变辅助码输入行为；只有当前活动表和当前 engine state 决定是否接管触发键。

## 7. 清理范围

实现完成后清理：

- macOS/iOS 中直接假设“存在 `aux-strokes.tsv` 就是活动表”的重复分支；
- 配置同时保存路径和隐含内置规则造成的双重事实源；
- 失败导入后仍显示旧/新表状态不一致的临时状态变量；
- 只为测试旧路径而保留的过期 fixture 和注释。

不删除：现有 `aux-strokes.tsv` 发布文件名、Rust auxiliary ABI、L1 fallback、既有双拼方案和导航逻辑。若扫描发现某段代码仍承担兼容迁移职责，必须保留到迁移测试覆盖后再删。

## 8. 测试与验收

### Core/FFI

- canonical TSV、受限 `字=码`、重复项、非法码、UTF-8、空表、16 MiB、250,000 记录、64 标量和非 BMP 边界；
- 用户导入表失败时旧 index 仍可用；成功切换后旧候选、旧注释和旧 generation 失效；
- 触发键消歧、辅助字母、Backspace/Esc/Enter、无匹配、部分选择、分页、所有双拼方案；
- `LxAuxiliaryView` 和 slice 的 size/version、generation、window、row count、borrowed 生命周期；
- L1 在辅助表缺失、损坏、卸载、配置错误时仍能输入和上屏。

### Platform

- 旧配置 `tablePath` 自动迁移为受控目录中的资源并只迁移一次；
- manifest 缺失、哈希不匹配、路径逃逸、符号链接、临时文件和目录权限错误；
- 预览成功但正式加载失败、加载成功后配置保存失败、删除活动表、切换方案和焦点重置；
- macOS 横向/纵向候选、Preferences 导入与诊断；
- iOS App Group 传播、主应用到键盘扩展、资源缺失诊断和 L1 正常提交；
- 使用原创最小 fixture 标注 `compatibility: ziranma` / `xiaohe`，不把第三方完整表复制进测试。

### 数据治理

- 内置笔画资源继续通过 `core/tools/auxiliary/verify_strokes.py` 和现有 macOS/iOS 发布门禁；
- 新增 manifest schema 的确定性校验；
- 仓库中不出现自然码/小鹤完整表、应用提取件、未授权样例或 GPL 数据；
- 检查 `git diff --check`、Rust 格式/Clippy/测试、相关 Swift 测试和资源脚本；性能只在真实测量后报告 P50/P95/P99。

## 9. 实施边界与交付物

实现分为四个依赖顺序：

1. Core/FFI 边界复核与导入/活动表状态契约；
2. macOS/iOS catalog、配置迁移、原子安装和错误连线；
3. 旧路径清理、平台展示和跨边界回归测试；
4. 集成验证、独立 review、提交和交付报告。

最终交付应包含：

- 设计中定义的活动表/manifest 目录模型；
- 自然码/小鹤用户导入兼容能力及清晰的非官方文案；
- 内置笔画资源无回归；
- Rust/FFI/macOS/iOS 测试与验证记录；
- 资源授权边界报告，明确本轮没有随包加入未授权自然码/小鹤表。

## 10. 留给实现者的判断

实现者可以在不改变上述行为的前提下决定 Swift catalog helper 的具体文件位置、manifest JSON 解码方式、稳定 ID 的 hash 前缀长度和错误枚举名称。若实现过程中发现需要修改公开 ABI、改变候选顺序、支持完整 YAML 或加入第二张同时活动的码表，必须停止并重新评审范围。
