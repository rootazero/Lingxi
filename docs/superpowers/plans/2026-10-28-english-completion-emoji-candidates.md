# 英文补全与 Emoji 候选实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax to track progress.

**Goal:** 在中文输入状态下提供原生风格的英文精确词/前缀补全与中英文关键词 emoji，并允许在偏好设置中独立关闭两类候选。

**Architecture:** 英文继续使用现有不可变 `EnglishIndex`；新增独立、版本化的 `EmojiIndex`。Rust 统一完成本地候选查询、排序、去重、类型与学习隔离；Track A FFI 传递 emoji 资源路径和两个配置开关；Swift 只负责资源配置、偏好设置和现有候选渲染/提交。CLDR 数据在构建时转换成首选 emoji 表，运行时只读、精确查询。

**Tech Stack:** Rust（engine / ffi）、Python 3 标准库（emoji 数据生成）、Swift / AppKit / XCTest、Unicode CLDR 与 Unicode emoji 数据。

**Approved Spec:** `docs/superpowers/specs/2026-10-28-english-completion-emoji-candidates-design.md`

## Global Constraints

- 不修改已批准的行为契约；若实现发现契约冲突，先停止并报告，不自行扩scope。
- 不复制 qingjian、rime-ice、rime-wanxiang 的代码或数据；emoji 输入只来自固定版本的 Unicode 数据和本项目覆盖表。
- 不引入 AI、网络请求、REA、私有框架、Keychain 或新运行时依赖。
- L1 独立工作；资源缺失/损坏只禁用对应增强。按键路径不做磁盘 I/O、全表扫描或整个前缀区间排序。
- 英文与 emoji 均不得进入中文学习、中文 n-gram 或 L2 中文读音证明链路。
- 每个任务先写失败测试、确认失败原因，再写最小实现并运行通过；每个任务完成后单独提交。
- Rust 测试从 `core/` 运行，Swift 测试从 `apple/macos/` 运行；不要从仓库根目录直接运行测试。
- 遵守现有 Rust/Swift 风格，避免无关重构。提交信息使用 conventional commit。

## Review Focus

1. `applic → application、啊、阿…` 与“明确完整中文整词优先”是否同时成立。
2. 英文精确词/补全去重、Top 3 排名、最短两字母限制和关闭开关是否完整。
3. emoji 是否只跟随第一个有映射的本地中/英文来源词，每帧最多一个，双拼与全拼结果一致。
4. `CandidateKind::Emoji` 在 frame、slice、stable ID、选择、AI 快照边界是否不会退化成英文或中文学习。
5. v4 `LxHostConfig` 是否仍可按旧布局安全解码，v5 新字段的默认值和 offsets 是否正确。
6. 两个设置是否默认开启、独立保存、重载后生效；旧配置是否无迁移失败。
7. Unicode 数据来源、覆盖表、许可证、bundle manifest 和损坏降级是否可审计。

## File Map

### Create

- `core/crates/engine/src/emoji.rs` — emoji TSV 解析、校验、只读索引。
- `core/crates/engine/src/emoji/tests.rs` — 解析和查询单元测试。
- `core/tools/corpus/corpus/lexicon/emoji.py` — 固定版本 CLDR/emoji 数据下载校验与资源生成器。
- `core/tools/corpus/tests/test_lexicon_emoji.py` — 生成器离线测试。
- `core/assets/emoji/emoji-overrides.tsv` — 本项目审阅的首选 emoji 覆盖表（受版本控制的构建输入）。
- `core/data/out/emoji-annotations.tsv` — 生成的 `lingxi-emoji-resource-v1` 资源（构建产物，不直接提交）。
- `core/data/out/NOTICE-emoji.txt` — Unicode License v3 与资源来源说明（构建产物，不直接提交）。

### Modify

- Engine：`core/crates/engine/src/lib.rs`、`base.rs`、`config.rs`、`types.rs`、`english.rs`、`candidates/assemble.rs`、`candidates/assemble/mixed_input_tests.rs`、`engine.rs`、`engine/learning.rs`、`commit.rs`。
- FFI：`core/crates/ffi/src/abi.rs`、`frame.rs`、`slice.rs`、`host.rs`、`ai_host/wake.rs`、`host/l2.rs`、`cbindgen.toml`、对应 mixed-input/selection/L2/AI 测试、`core/crates/ffi/tests/layout.rs`、`core/crates/ffi/tests/mixed_input.rs`、生成的 `core/crates/ffi/include/lingxi_track_a.h`。
- Swift bridge：`apple/macos/Sources/RustHostBridge/HostConfig.swift`、`FrameSnapshot.swift`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`。
- Swift app：`apple/macos/Sources/InputController/InputController.swift`、`PreferencesCategories.swift`、`PreferencesFieldValues.swift`、`PreferencesWindowController.swift`、`apple/macos/Sources/HostSupport/LingxiConfiguration.swift`。
- Packaging：`core/Makefile`、`core/tools/corpus/corpus/cli.py`、`apple/macos/Scripts/build-input-method.sh`、`verify-navigation-bundle.sh`、`test-build-install-gates.sh`、`apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift`。
- Tests/performance：现有 HostConfig、FrameSnapshot、LingxiConfiguration、PreferencesBinding、SettingsEndToEnd、MixedInput 测试；`core/crates/ffi/examples/installed_dictionary_latency.rs` 或现有等价已安装资源延迟探针。

---

## Task 1: EnglishIndex 有界前缀补全

**Files:**
- Modify: `core/crates/engine/src/english.rs`
- Test: `core/crates/engine/src/english.rs` 现有 `#[cfg(test)]` 模块（若当前为子目录测试，则放同模块现有测试文件）

- [ ] **Step 1: 写失败测试**

在真实 `EnglishIndex` 解析器构造的小型有序资源上覆盖：

```rust
assert_eq!(displays(index.completions("appl", 3)), ["apple", "application", "apply"]);
assert_eq!(index.completions("app", 3).iter().any(|e| e.key == "app"), false);
assert!(index.completions("a", 3).is_empty());
assert!(index.completions("App", 3).is_empty());
assert!(index.completions("app'", 3).is_empty());
assert!(index.completions("app1", 3).is_empty());
```

另构造混合 `Measured` / `RankFallback` 条目，断言：所有 measured 在前，组内分别按 `zipf_milli` 降序和资源顺序；频率并列按 key；`limit=0..4` 始终只返回前 `limit` 个。构造大量同前缀 fallback 条目，验证返回不依赖整段排序。

- [ ] **Step 2: 运行并确认编译失败**

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine english::tests`

Expected: 失败原因是 `EnglishIndex` 没有 `completions` 方法，而不是夹具资源无效。

- [ ] **Step 3: 实现最小查询 API**

在 `core/crates/engine/src/english.rs` 增加：

```rust
impl EnglishIndex {
    pub fn completions(&self, raw: &str, limit: usize) -> Vec<EnglishEntry<'_>>;
}
```

实现要求：只接受 `raw.len() >= 2` 且全部为小写 ASCII 字母；用已有有序 records 的 `partition_point`/二分得到 `[raw, raw + 前继任一后缀)` 范围；排除 `entry.key == raw`；用最多 `limit` 项的就地插入维护已排序结果，不 collect/sort 整个区间。排序键为“measured 组优先、measured 的 `zipf_milli` 降序、fallback 的资源下标升序、key 升序”。

- [ ] **Step 4: 运行测试**

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine english::tests`

Expected: 新旧 EnglishIndex 测试全部通过。

- [ ] **Step 5: 提交**

```bash
git add core/crates/engine/src/english.rs
git commit -m "feat(core): add bounded English prefix lookup"
```

## Task 2: 可复现的 Unicode emoji 资源与只读索引

**Files:**
- Create: 本计划 File Map 中所有 emoji 数据生成、输入、输出与 `core/crates/engine/src/emoji*` 文件
- Modify: `core/crates/engine/src/lib.rs`、`core/crates/engine/src/base.rs`、`core/Makefile`

- [ ] **Step 1: 写生成器失败测试**

`core/tools/corpus/tests/test_lexicon_emoji.py` 使用内联 CLDR XML 与 emoji-test fixture，覆盖：XML namespace、CLDR short name 优先、annotation 顺序与码点序稳定、多码点/variation selector 保留、非 emoji 排除、重复冲突确定、输出 header、输入哈希清单。生产 English 资源目前可能全是 rank-fallback，不得把 measured fixture 假设迁移到 emoji 或英文集成测试。

固定覆盖表测试必须断言：

```text
哈哈	😄
高兴	😊
可爱	🐶
水果	🍉
拥抱	🫂
信用卡	💳
牛	🐮
ok	👌
```

Run: `cd core && uv run --directory tools/corpus pytest -q tests/test_lexicon_emoji.py`

Expected: 因生成模块不存在而失败。

- [ ] **Step 2: 实现生成器并生成真实资源**

实现 `core/tools/corpus/corpus/lexicon/emoji.py` 并在 `corpus/cli.py` 注册 `lexicon emoji`。固定 CLDR en/zh annotations 与 `emoji-test.txt` 的精确 release、原始 URL、SHA-256；下载只发生在显式数据生成目标，缓存于已被 gitignore 的 `core/data/raw/unicode/`，校验后生成 `core/data/out/emoji-annotations.tsv` 与 `NOTICE-emoji.txt`。英文 key 在生成阶段折叠为小写，中文保持原文，每个来源词只输出一个 emoji；运行时与单元测试不联网。

`core/Makefile` 增加 `emoji-pack`，命令为 `$(PY) lexicon emoji --raw ../../$(RAW) --overrides ../../core/assets/emoji/emoji-overrides.tsv --out ../../$(OUT)/emoji-annotations.tsv --notice ../../$(OUT)/NOTICE-emoji.txt`，并将 `emoji-pack` 加入现有 `all` 数据生成链。生成的 out 文件是构建产物，不用 `git add -f` 提交。

Run: `cd core && uv run --directory tools/corpus pytest -q tests/test_lexicon_emoji.py && make emoji-pack`

Expected: 测试通过，生成结果可重复；连续两次生成 SHA-256 不变。

- [ ] **Step 3: 写 EmojiIndex 失败测试**

在 `core/crates/engine/src/emoji/tests.rs` 覆盖：有效 v1、精确中文/英文查询、缺失词、错误 header、重复 key、空字段、非法 UTF-8/非 emoji、超限资源、无部分前缀匹配。资源上限定为 8 MiB、200,000 条、来源词 256 UTF-8 bytes、emoji 64 UTF-8 bytes；超出只拒绝 emoji 资源。

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine emoji::tests`

Expected: 因 `emoji` 模块/API 不存在而失败。

- [ ] **Step 4: 实现 EmojiIndex 与 Base 接线**

```rust
pub struct EmojiIndex { /* HashMap<String, String> */ }

impl EmojiIndex {
    pub fn parse(input: &str) -> Result<Self, EmojiResourceError>;
    pub fn lookup(&self, word: &str) -> Option<&str>;
}

impl Base {
    pub fn with_emoji(mut self, emoji: EmojiIndex) -> Base;
    pub fn with_emoji_path(mut self, path: &Path) -> Base;
}
```

遵循 `EnglishIndex` 的 fail-closed 诊断模式；`Base` 新增 `pub emoji: Option<EmojiIndex>`，所有构造器默认 `None`。`lib.rs` 只暴露现有风格需要的模块/API。

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine emoji::tests && /tmp/lingxi-cargo-guard.sh cargo test -p engine base::tests`

Expected: 全部通过；无 emoji 资源的 Base 行为不变。

- [ ] **Step 5: 提交**

```bash
git add core/crates/engine/src/emoji.rs core/crates/engine/src/emoji core/crates/engine/src/lib.rs core/crates/engine/src/base.rs core/tools/corpus core/assets/emoji core/Makefile
git commit -m "feat(core): add versioned emoji candidate resource"
```

## Task 3: Rust 统一排序、开关与提交隔离

**Files:**
- Modify: `core/crates/engine/src/config.rs`、`types.rs`、`candidates/assemble.rs`、`candidates/assemble/mixed_input_tests.rs`、`engine.rs`、`commit.rs`

- [ ] **Step 1: 写失败装配测试**

扩展现有 mixed-input fixture，使用真实 EnglishIndex/EmojiIndex 解析器和真实 `assemble` 实现，至少断言：

```text
applic → application、啊、阿…
ok + ok→OK/👌 → OK、👌、哦…
明确完整全 Exact 中文 + 英文补全 → 中文整词仍在补全前
关闭 english_candidates_enabled → 无精确英文/英文补全，中文与中文 emoji 保留
关闭 emoji_candidates_enabled → 中文/英文保留，无 emoji
英文关闭时 emoji_candidates_enabled=true → 不生成英文 emoji
```

另测：每帧最多 1 个 emoji；只跟第一个有映射的 L1 来源词；来源相邻；英文显示文本折叠查询；emoji 不是 Raw/AI/L2；重复项不重复；`max_candidates` 仍严格受限。

- [ ] **Step 2: 运行并确认失败**

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine candidates::assemble`

Expected: 新 API/Emoji kind 缺失，或旧排序不满足上述断言。

- [ ] **Step 3: 实现统一装配**

`EngineConfig` 增加并在 `new()` 默认：

```rust
pub english_candidates_enabled: bool, // true
pub emoji_candidates_enabled: bool,   // true
```

`CandidateKind` 增加 `Emoji`。将候选装配入口统一为接收 `english: Option<&EnglishIndex>`、`emoji: Option<&EmojiIndex>` 与两个布尔值的本地资源函数（可命名为 `assemble_with_resources`），`engine.rs::candidate_list` 只调用该入口。

基础顺序严格为：明确中文整词 → 精确英文（最多 1）→ `english.completions(keys, 3)` → 其他有效 L1。只有全部为小写 ASCII 字母的 raw keys 才请求补全；英文补全使用 `CandidateKind::English`、`TextRef::Owned`、`key_span == keys.len()`。

在基础序列上从前往后找第一个有 emoji 映射的中文（Sentence/Word/Char/Completion）或 English 候选；英文用显示文本折叠小写查询。将 `CandidateKind::Emoji` 的 owned 候选紧随来源插入，继承来源 `key_span`，每帧最多一个。Raw、AI/L2 和其他派生候选不作为来源。

- [ ] **Step 4: 写并修复 emoji 提交隔离测试**

在 `core/crates/engine/src/commit.rs` 测试选中 owned emoji 后返回的文本恰好是 emoji、`LastWord=None`、`joined_word=None`，且不是 `SegmentSource::English`，不会进入中文词段。英文补全仍走现有 English 分支。

在 `candidate_segments` 的 `TextRef::Owned` 中于 English 分支旁显式处理 Emoji：返回 `selected=true`、空 syllables 的非学习 Raw 段和 `None`，不得落入 sentence 匹配。Raw 已被 `joined_word` 和 learning table 排除，因此无需扩大 `SegmentSource` 公共枚举。`engine.rs::frame` 派生中文预编辑时必须同时排除 English/Emoji。`engine/learning.rs` 增加统计断言：emoji 只使总 commits +1，hanzi/chinese_words/english_words/英文分类均为 0。

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine commit::tests && /tmp/lingxi-cargo-guard.sh cargo test -p engine candidates::assemble && /tmp/lingxi-cargo-guard.sh cargo test -p engine && /tmp/lingxi-cargo-guard.sh cargo test -p learning --test english_isolation`

Expected: 全 engine 测试通过。

- [ ] **Step 5: 提交**

```bash
git add core/crates/engine/src/config.rs core/crates/engine/src/types.rs core/crates/engine/src/candidates core/crates/engine/src/engine.rs core/crates/engine/src/engine/learning.rs core/crates/engine/src/commit.rs
git commit -m "feat(core): assemble English completions and emoji"
```

## Task 4: Track A v5 配置与 emoji 候选契约

**Files:**
- Modify: `core/crates/ffi/src/abi.rs`、`frame.rs`、`slice.rs`、`host.rs`、`ai_host/wake.rs`、`host/l2.rs`、`cbindgen.toml`、生成的 `core/crates/ffi/include/lingxi_track_a.h`、`core/crates/ffi/tests/layout.rs`、`core/crates/ffi/tests/mixed_input.rs` 及现有 host selection/L2/AI mixed-input 测试

- [ ] **Step 1: 写失败 ABI/layout 测试**

`layout.rs` 断言 v5：

```text
LX_HOST_CONFIG_VERSION = 5
emoji_path offset = 88
english_candidates_enabled offset = 104
emoji_candidates_enabled offset = 108
size_of::<LxHostConfig>() = 112
align_of::<LxHostConfig>() = 8
LX_CAND_KIND_EMOJI = 5
```

构造 v4 字节布局并经过私有配置 decoder，断言旧 host 得到 `emoji_path=None`、两个开关为 true；v5 false 值不得被默认值覆盖。emoji path 为 null/空/非法时只禁用 emoji，English 和中文仍工作。

- [ ] **Step 2: 写失败 frame/slice/selection 测试**

用真实 host + 小型英文/emoji 资源断言：frame 和 slice 的 emoji 均 `kind=5`、owned、`flags & LX_CAND_FLAG_ENGLISH == 0`；英文补全仍 `kind=WORD` 且有 English flag。刷新 frame、翻页、stable ID、trusted select 后 emoji 不漂移；选择 emoji 的 commit 文本正确且不学习。`ai_host/wake.rs` 不把 Emoji 建成 `FullSpanAnchor`；`host/l2.rs` 为保持基线索引把 Emoji 显式映射为 AI `Raw`，绝不映射为中文 Word/英文锚点，L2 快照和读音证明索引保持不漂移。

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test layout && /tmp/lingxi-cargo-guard.sh cargo test -p ffi --test mixed_input`

Expected: 因 v5 字段、emoji kind 或路径接线缺失而失败。

- [ ] **Step 3: 实现兼容 decoder 与映射**

在现有 v4 尾部追加字段，不重排旧字段；更新 Rust 和 C header 的版本/常量。decoder 必须按 `config_version` 与 `struct_size` 验证，不直接读取短结构体尾部。v4 默认两个开关 true；v5 使用传入值。

`host.rs` 在现有 English path/config 同步边界调用 `with_emoji_path` 并设置两个 EngineConfig 字段。`frame.rs` 和 `slice.rs` 的 `candidate_kind` 都将 `CandidateKind::Emoji` 映射为 `LX_CAND_KIND_EMOJI`；English flag 只对 English 设置。`ai_host/wake.rs` 排除 Emoji anchor，`host/l2.rs` 显式映射 AI Raw。

在 `cbindgen.toml` 的显式 export include 列表加入新常量，然后重新生成 header，不手改生成文件：

Run: `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h`

- [ ] **Step 4: 运行 FFI 全测试**

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p ffi`

Expected: ABI、混合输入、分页、stable selection、L2 与其他现有测试全部通过。

- [ ] **Step 5: 提交**

```bash
git add core/crates/ffi
git commit -m "feat(ffi): carry emoji candidates and local toggles"
```

## Task 5: Swift bridge 资源配置与单一英文生产者

**Files:**
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift`、`FrameSnapshot.swift`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`、`apple/macos/Sources/InputController/InputController.swift`
- Modify tests: `apple/macos/Tests/RustHostBridgeTests/` 与 `RustHostBridgeFFITests/` 中现有 HostConfig/frame/backend fixture；`apple/macos/Tests/TrackBTests/MixedInputUITests.swift` 或现有等价集成测试

- [ ] **Step 1: 写失败 Swift 测试**

覆盖：HostConfig 新布尔字段默认 true，false 能编码进 v5；`CandidateItem.Kind.emoji.rawValue == 5` 且 `isEnglish == false`；backend initializer 携带 emoji path 并在 `reloadDictionaries` 后保留；不存在/损坏 emoji path 不阻止 host 启动。

- [ ] **Step 2: 实现 bridge 接线**

`HostConfig` 增加：

```swift
public let englishCandidatesEnabled: Bool
public let emojiCandidatesEnabled: Bool
```

initializer 与 `installedBundle` 的对应参数均默认 true，避免破坏现有调用。`RustFFIBackend` initializer 增加 `emojiPath: String? = nil`，按 v5 offsets 填充三个新增字段；不要改 Swift 自有 business config 的语义。

`FrameSnapshot.CandidateItem.Kind` 增加 `case emoji = 5`；flags 注释从“only defined bit”更新为当前事实，但不要给 emoji 设置 English flag。

Run: `cd apple/macos && swift test --filter HostConfig && swift test --filter FrameSnapshot && swift test --filter RustFFIBackend`

Expected: 相关测试通过。

- [ ] **Step 3: 移除旧 Swift 英文补充生产链**

`InputController.initialHostConfig(store:)` 从配置 store 传两个开关；现有 reload 路径复用同一 HostConfig。删除 `injectEnglishSupplements(frame:)` 的产品调用与仅为该通道存在的 supplemental candidate 状态，避免 Swift/Rust 双生产者。先把 `RustFFIBackend` 对 `EnglishLexiconProvider.resourceName` 的依赖替换为 bridge 自己拥有的 `english-words` 资源名常量，再运行 `rg -n 'EnglishLexicon|injectEnglishSupplements|supplementalEnglish' apple/macos/Sources apple/macos/Tests`。删除已无独立用途的 provider/lexicon、preload 与旧 LeadEnglish/supplemental 测试；其他 cloud L2 supplement 机制不得误删。

- [ ] **Step 4: 验证混合输入与提交**

增加/更新真实 Rust frame 集成测试：`applic` 同帧有英文补全和中文；选择补全上屏完整单词；emoji 是普通本地候选且选择上屏 emoji；关闭英文只移除英文，关闭 emoji 只移除 emoji。

Run: `cd apple/macos && swift test --filter MixedInput && swift test --filter RustHostBridgeFFI`

Expected: 全部通过，无双候选/旧 supplemental 路径。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/RustHostBridge apple/macos/Sources/RustHostBridgeFFI apple/macos/Sources/InputController/InputController.swift apple/macos/Tests
git commit -m "feat(app): route local candidates through Rust"
```

## Task 6: 独立偏好设置开关

**Files:**
- Modify: `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`、`apple/macos/Sources/InputController/PreferencesCategories.swift`、`PreferencesFieldValues.swift`、`PreferencesWindowController.swift`
- Modify tests: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift`、`apple/macos/Tests/TrackBTests/PreferencesBindingTests.swift`、`SettingsEndToEndTests.swift`

- [ ] **Step 1: 写失败配置测试**

断言旧 JSON 缺字段时两个值都 true；Codable roundtrip 保留四种 true/false 组合；key 恰好为 `english_candidates_enabled` / `emoji_candidates_enabled`；reset 恢复 true；非法类型沿用现有配置校验策略，不静默覆盖其他字段。

Run: `cd apple/macos && swift test --filter LingxiConfigurationTests`

Expected: 因字段/keys 不存在而失败。

- [ ] **Step 2: 实现配置持久化**

`LingxiConfiguration` 增加 `var englishCandidatesEnabled: Bool = true` 与 `var emojiCandidatesEnabled: Bool = true`，加入 CodingKeys，分别用 `decodeIfPresent(Bool.self, forKey:) ?? true` 解码，并显式 encode。不要修改无关配置默认值。

Run: `cd apple/macos && swift test --filter LingxiConfigurationTests`

Expected: 全部通过。

- [ ] **Step 3: 写失败 UI binding 测试并接线**

PreferencesFieldSnapshot 增加两个布尔值；中文输入分类增加稳定 item identifiers `englishCandidatesEnabled`、`emojiCandidatesEnabled`；PreferencesWindowController 用现有 checkbox 模式展示“英文候选”（说明含精确词与补全）和“Emoji 候选”，加入读取、apply、保存、reset 与 reload。复用 Task 5 的 `initialHostConfig`/reload，不新增第二套配置写入路径。

测试四种组合、逐项 reset、保存后重载和辅助功能标识；确认修改一个开关不会翻转另一个。

Run: `cd apple/macos && swift test --filter PreferencesBindingTests && swift test --filter SettingsEndToEndTests`

Expected: 全部通过。

- [ ] **Step 4: 提交**

```bash
git add apple/macos/Sources/HostSupport/LingxiConfiguration.swift apple/macos/Sources/InputController/PreferencesCategories.swift apple/macos/Sources/InputController/PreferencesFieldValues.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift apple/macos/Tests/TrackBTests
git commit -m "feat(app): add English and emoji candidate settings"
```

## Task 7: 应用 bundle 资源完整性与安装门禁

**Files:**
- Modify: `apple/macos/Scripts/build-input-method.sh`、`verify-navigation-bundle.sh`、`test-build-install-gates.sh`
- Modify tests: `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift`

- [ ] **Step 1: 写失败脚本与 bundle fixture 测试**

扩展 `test-build-install-gates.sh` 和 `BundleCompatibilityTests.swift` fixture：有效 bundle 必须包含 `emoji-annotations.tsv` 与 `NOTICE-emoji.txt` 且 SHA-256 匹配；缺少、空文件或篡改 emoji 资源时验证失败；错误不得被当成“可选资源缺失”忽略。英文和 `.lx` 现有校验保持原样。

Run: `cd apple/macos && bash Scripts/test-build-install-gates.sh && swift test --filter BundleCompatibilityTests`

Expected: 新 emoji fixture 失败，指出现有 allowlist/manifest 尚未包含新资源。

- [ ] **Step 2: 实现打包与校验**

构建脚本先运行/校验 `make emoji-pack` 产物，再把 emoji TSV 和 NOTICE 复制到与 `english-words.tsv` 相同的 Resources 数据边界并纳入 manifest；Unicode 下载只发生在显式资源生成目标，普通测试不联网。验证脚本同步 allowlist、哈希和许可证检查。

Run: `cd apple/macos && bash -n Scripts/build-input-method.sh Scripts/verify-navigation-bundle.sh Scripts/test-build-install-gates.sh && bash Scripts/test-build-install-gates.sh && swift test --filter BundleCompatibilityTests && bash Scripts/build-input-method.sh`

随后对实际构建产物运行带必填参数的 verifier（路径与 build 脚本默认 dist 输出一致）：

Run: `bash apple/macos/Scripts/verify-navigation-bundle.sh --bundle apple/macos/dist/Lingxi.app --manifest apple/macos/dist/Lingxi.app/Contents/Resources/navigation-build.json --repo-root .`

Expected: 脚本测试和实际 bundle 校验通过，app 含两个文件且 manifest 匹配。签名或安装环境阻塞必须记录，不能声称未运行的 gate 通过。

- [ ] **Step 3: 提交**

```bash
git add apple/macos/Scripts apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift
git commit -m "chore(app): package emoji candidate resources"
```

## Task 8: 真实资源回归、性能与最终验收

**Files:**
- Modify: 必要的集成测试与 `core/crates/ffi/examples/installed_dictionary_latency.rs`（或现有等价真实资源探针）
- Modify: 设计/计划中仅需要记录实际验证结果的项目文档，不虚构性能达标

- [ ] **Step 1: 运行真实资源行为矩阵**

用产品 `english-words.tsv`、`emoji-annotations.tsv` 和真实 engine/FFI，不只 mock：全拼/双拼的 `哈哈、高兴、可爱、水果、拥抱、信用卡、牛`，英文 `ok`、`applic`，以及两个开关四种组合。断言首选 emoji 与批准表一致、来源相邻、英文/中文并存、选择上屏正确、中文学习数据库无英文/emoji 词条或 n-gram。

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo test -p engine && /tmp/lingxi-cargo-guard.sh cargo test -p ffi`

Run: `cd apple/macos && swift test --filter MixedInput && swift test --filter SettingsEndToEndTests`

Expected: 全部通过。

- [ ] **Step 2: 测量而不是假定性能**

扩展现有已安装资源延迟探针，增加 `--english PATH` / `--emoji PATH` 参数与英文/emoji fixture，覆盖 `applic`、常见两字母英文前缀、`ok`、中文 emoji 来源词及关闭增强的 baseline；输出 P50/P95/P99，并明确只测 engine/FFI 还是包含 Swift/UI。普通按键路径不得新增磁盘 I/O。

Run: `cd core && LINGXI_INSTALLED_DICT=data/out/base.lx /tmp/lingxi-cargo-guard.sh cargo run --release -p ffi --example installed_dictionary_latency -- --dict data/out/base.lx --english data/out/english-words.tsv --emoji data/out/emoji-annotations.tsv`

Expected: 获得可复现数字。L1 首次候选可见 P95 ≤ 20 ms 只能由包含可见路径的探针判定；core-only 数字不能冒充满端到端验收。若有回归，停止交付并定位，不通过删除断言掩盖。

- [ ] **Step 3: 全量检查与人工截图验收**

Run: `cd core && /tmp/lingxi-cargo-guard.sh cargo fmt --all --check && /tmp/lingxi-cargo-guard.sh cargo clippy --all-targets --all-features -- -D warnings && /tmp/lingxi-cargo-guard.sh cargo test --workspace`

Run: `cd apple/macos && swift test && bash Scripts/test-build-install-gates.sh`

在开发构建中实际检查横/竖候选框、全拼/双拼、数字键与翻页、两个设置开关、资源删除后的中文降级。保存必要截图/日志；未执行的人工项明确列出。

**实测记录（2026-10-29，Apple M3 Max，macOS 27.2，release）**

资源：`base.lx` sha256 `31d530c1…51fe7a`，`english-words.tsv` `4b06de5e…abc3540`，`emoji-annotations.tsv` `a0981f98…d7313d4`。

- 行为矩阵：`core/crates/ffi/tests/real_resources.rs`（真实资源 + 公开 host ABI，资源缺失打印 `SKIP real_resources: …`，`LINGXI_REQUIRE_REAL_RESOURCES=1` 时改为失败）5 通过 / 1 ignored。全拼与小鹤 `哈哈😄 高兴😊 可爱🐶 水果🍉 拥抱🫂 信用卡💳 牛🐮` 均为来源首位、emoji 紧随且每页唯一，选择分别上屏来源词/emoji；`ok → OK、👌`；四种开关组合只移除各自候选族；连续提交中文/emoji/英文/补全后学习库无英文/emoji 词条或 n-gram。
- **未达成 spec §5.2 示例**：产品 `english-words.tsv` 187093 行全部是 `rank-fallback`（无实测词频），补全按资源 key 顺序取 Top 3，`applic` 得到 `applicability、applicable、applicably`，`application` 不在首屏（需输入 `applicati`）。该示例以 ignored 测试 `applic_ranks_application_first_per_spec_example` 保留，待实测词频资源。小鹤下 `ok` / `applic` 无中文读音，只有英文/emoji 与 raw。
- Swift 解码器拒绝 emoji + English flag（`testDecodeRejectsEmojiKindWithEnglishFlag`，先红后绿）。
- 延迟（只测 Rust FFI，不含 AppKit 可见路径；2000 样本，nearest-rank）：`key_tail_char` P95 baseline → enhanced：全拼 `co` 1.40 → 2.08 ms、`th` 1.35 → 1.79 ms、`re` 0.45 → 0.70 ms、`哈哈` 1.35 → 1.70 ms、`牛` 0.62 → 0.78 ms、`applic` 0.28 → 0.29 ms、`ok` 0.10 → 0.10 ms；小鹤 `re` 0.04 → 0.19 ms、`co` 0.06 → 0.27 ms。最大单键 P95/P99 为全拼 `水果` 2.76/2.92 ms（baseline 2.75/2.84 ms）。两字母前缀增量随英文前缀区间线性增长（`co` 6143 行），属真实回归但仍在 5 ms 按键预算内；`toggles_off` 与 baseline 无可分辨差异。
- AppKit 可见路径（既有 opt-in `MixedInputUILatencyTests`，仅英文资源、未含 emoji，100 样本）：首候选 draw+flush P95 6.9–17.5 ms，最高为小鹤横排 `application` 17.5 ms；测试因小鹤 `wall` 首选 `瓦亮`（明确中文整词优先，符合 mixed-input 规则）与其旧断言 `wall` 不符而失败，测试未修改。
- 全量：`cargo fmt --check`、`clippy -D warnings` 通过；`cargo test --workspace` 1823 通过 / 0 失败 / 4 ignored；`swift test` 1478 执行 / 0 失败 / 15 skipped（环境变量门控）；`test-build-install-gates.sh` 20 通过。
- 未执行的人工项：开发构建中横/竖候选框实机目视、数字键选择与翻页、偏好设置两个开关的 UI 操作、删除资源后的中文降级实机检查。

- [ ] **Step 4: 最终提交**

```bash
git add core apple/macos docs/superpowers/specs/2026-10-28-english-completion-emoji-candidates-design.md docs/superpowers/plans/2026-10-28-english-completion-emoji-candidates.md
git commit -m "test: verify English completion and emoji candidates"
```

## Self-Review

- Spec coverage：Tasks 1/3 覆盖英文精确与补全、排序、上限、频率策略；Tasks 2/3 覆盖 Unicode 数据、覆盖表、emoji 查询/排序；Task 3/4/5 覆盖类型、提交、AI/学习隔离；Task 4 覆盖 v4 兼容与 v5；Task 6 覆盖独立设置；Task 7 覆盖资源完整性；Task 8 覆盖真实行为与性能。
- Step clarity：每个实现任务都有明确文件、测试、运行命令、失败预期、最小契约和提交步骤。
- Type consistency：English 继续复用 `EnglishEntry`；emoji 使用 owned `CandidateKind::Emoji`；FFI 新增 kind=5 而不复用 English flag；AI 快照显式使用 Raw 基线映射并排除 anchor；v5 使用 `u32` path + 两个 `u32` bool 保持 8-byte 对齐。
- 顺序依赖：资源/索引 → 统一 engine → FFI → Swift bridge → 设置 → 打包 → 全量验收；不并行修改同一 Rust 装配契约。
