# 确定性内核 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付第三槽 Emoji、统一工具入口/日期/计算器，以及保留原候选语义的可选自动空格。

**Architecture:** 索引、格式化和状态规则放 engine；FFI 在现有 `LxHostInner` 聚合它们并导出新增工具入口。Swift 不再自行插候选或按字符串猜学习类别。先固定接口，再让工具面板和翻译计划消费。

**Tech Stack:** 现有 Rust engine/ffi/pinyin、cbindgen、Python Unicode corpus、macOS RustHostBridge/InputController。

**Spec:** `docs/superpowers/specs/2026-11-12-input-utilities-design.md` §5/6/8/10/11；依赖总览和全部全局约束见 `2026-11-12-input-utilities.md`，必须同读。

## Global Constraints

- 先完成总计划 Task 0；所有命令经总计划定义的 `cg` 和双锁/4GiB 无清理守卫。
- 只扩展旧 HostConfig v5 112 bytes 外的 ABI；不改旧枚举数值和旧 iOS 默认调用。Rust 无网络/系统时间/线程/额外推理依赖。
- 工具和 Emoji 不进入中文 Learner；普通候选保留原始 L1、证据、读音和学习路径。raw Enter、双拼 v、形码不改。
- decimal：256 字符、64 token、16 层、28 位有效数字、16 位整数、12 位小数；除法半远离零保留最多 12 位小数，非精确显示约等。财务只提供有效小数 <=2 位的结果，不能静默舍入。
- 两个空格设置 `auto_space_han_latin` / `auto_space_han_digit` 默认 false；未知邻接不猜；不回删宿主已有内容。

## Review Focus

1. 首选只有局部跨度、列表不足两项、L2 同时到达：不捞后排词、不制造占位，A1 测试。
2. midnight/timezone 变化恰逢首次导航：整个日期组文本/token 冻结，A2 测试。
3. `lv`/`nv`、双拼 `v` 与 `v(`：保留编码，只在允许的入口捕获，A2 测试。
4. 超限/除零后按 Enter：不提交之前的有效结果，A2 测试。
5. IMK 回读不可用、caret 改变、英文分次输入和 ZWJ：无 proof 不补边界，实际 UTF-16 账本不失真，A3 测试。

## Task A1：第三槽 Emoji、官方资源与有界搜索

**Files:** Modify `core/crates/engine/src/emoji.rs`, `core/crates/engine/src/candidates/assemble.rs`, `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`, `core/crates/engine/src/types.rs`, `core/crates/engine/src/lib.rs`, `core/tools/corpus/corpus/lexicon/emoji.py`, `core/tools/corpus/tests/test_lexicon_emoji.py`, `core/assets/emoji/emoji-overrides.tsv`, `core/Makefile`; Create `core/crates/engine/src/emoji_search.rs`, `core/assets/emoji/search-aliases.tsv`, `core/assets/emoji/symbols.tsv`, `core/crates/engine/tests/emoji_search.rs`; Modify `apple/macos/Scripts/{validate-emoji-resource.py,build-input-method.sh,verify-navigation-bundle.sh}`, `apple/ios/Scripts/{prepare-ios-resources.sh,ios_dictionary_resources.py}` 的资源清单兼容检查.

**Interfaces:** 保留现有 `EmojiIndex::parse_bytes(bytes: &[u8]) -> Result<Self, EmojiResourceError>` / `lookup(&self, word: &str) -> Option<&str>`。新增 `EmojiSearchIndex::parse_bytes(bytes: &[u8]) -> Result<Self, EmojiResourceError>`、`search(&self, query: &str, pinyin_words: &[String], offset: usize, limit: usize) -> EmojiSearchPage`；page fields 为 `items: Vec<EmojiSearchItem>`, `total: usize`, `has_more: bool`；item fields 为 `id: String`, `label: String`, `text: String`, `category: String`。引擎只读全拼查询 `Engine::search_pinyin_words(&self, query: &str, limit: usize) -> Vec<String>` 最多取 8 个全跨度词，不改当前输入。FFI/工具任务只消费这些接口。

- [ ] **Step 1:** 新增/改真实候选测试：`emoji_uses_first_full_span_source_and_third_slot` 断言 `[开心, 开新, 😊, ...]`；`emoji_short_list_has_no_padding` 断言仅一个普通候选时 Emoji 第二；首项 Raw/局部、Emoji 关闭、重复映射均不插入。`emoji_search_aliases_and_paging` 断言 `xiao -> 😂`、`pizza -> 🍕`、`youjiantou -> →` 各为首项；分页不重叠、总数一致；只读拼音查询前后 `engine.keys()` 和 LearnLog 不变。测试夹具完成构造后使用明确断言：

```rust
assert_eq!(page.items.first().map(|item| item.text.as_str()), Some("😂"));
assert_eq!(engine.keys(), keys_before);
assert!(learn_log.commits().is_empty());
```
- [ ] **Step 2:** `cg cargo test -p engine emoji_`，预期旧邻接位置/不存在搜索接口导致失败。Python 资源测试追加指定词及英文/中文/符号字段的契约，再运行 `cd core/tools/corpus && python3 -m pytest tests/test_lexicon_emoji.py` 验证缺口。
- [ ] **Step 3:** 在唯一 assemble 位置从原始 L1 第一项完整跨度选择源，插入 `min(2,len)`，移除“扫描任意后排映射词”的旧语义。搜索按项目精确别名→符号精确→中文精确→符号前缀→英文前缀/包含→中文包含；按提交文本稳定去重。空查询按分类返回，单页上限 50；无二次宿主排序。
- [ ] **Step 4:** 用 Unicode CLDR/官方符号数据再生 `emoji-search.tsv`，版本头 `# lingxi-emoji-search-resource-v1 id category zh en aliases text`，保留现有推荐资源 v1，不使旧 iOS decoder 失效。加入资源来源/revision/许可证/可再生输入记录；符号表是官方数据整理，不抄参考表。扩展 `make emoji-pack` 的离线生成/验证，不在默认 pack 隐式联网；明确下载入口。
- [ ] **Step 5:** 跑 Step 2、`cg cargo test -p engine --test emoji_search` 和资源验证。`Engine::search_pinyin_words` 必须真正走独立只读全拼 DAG/词库查询，不调用会修改正在编辑状态的 handle。确认坏搜索资源仅禁用该可选资源、普通 L1 仍可用。
- [ ] **Step 6:** 提交精确文件，`git commit -m "feat(emoji): add third-slot suggestions and searchable resources"`。把上述接口和资源 schema 交给 A2/B3。

## Task A2：同一宿主上的工具 ABI、日期、算式和数字

**Files:** Create `core/crates/engine/src/utilities/{mod.rs,date_time.rs,calculator.rs,numerals.rs}`, `core/crates/engine/tests/utilities.rs`, `core/crates/ffi/src/{utilities.rs,utilities_abi.rs}`, `core/crates/ffi/tests/utilities_abi.rs`, `apple/macos/Sources/RustHostBridge/Utilities.swift`; Modify `core/crates/engine/src/{lib.rs,types.rs,engine.rs}`, candidate assembly/evidence, `core/crates/ffi/src/{lib.rs,host.rs,frame.rs}`, cbindgen export lists, generated `core/crates/ffi/include/lingxi_track_a.h`, Create `apple/macos/Tests/FrameGateTests/UtilitiesBridgeTests.swift`; Modify `apple/macos/Sources/RustHostBridge/{FrameSnapshot.swift,RustHostBridge.swift}`.

**Interfaces:**

- `UtilitySession::new() -> Self`；`process(&mut self, engine: &mut Engine, event: UtilityEvent, context: UtilityContext) -> UtilityUpdate`。`UtilityContext` 包含 `now_ms: u64`, `target_token: u64`, `secure: bool`；`UtilityUpdate` 包含普通 `Frame`、`UtilityFrame` 和 `Option<CommitPlan>`。工具/翻译共享这个会话入口，不能另建竞争候选状态。
- `UtilityConfig { dates_enabled:bool, v_shortcuts_enabled:bool }` 在旧 ABI 未配置时均 false，新 macOS 默认均 true；Emoji 推荐开关沿用旧字段。`UtilityFrame` 含 revision/query/items/selected_index/has_more/notice/requested_item_ids；`mode` 是 closed/tool/translation，item 包含 `ToolItem`、`ToolToken` 与本次 snapshot revision。A2 的 translation JSON 为 null，C1 才增加相应强类型字段。
- `UtilityEvent` 首批变体：`Configure(UtilityConfig)`, `Input { event:KeyEvent, selection_intent:SelectionIntent }`, `Open(ToolKind)`, `Close`, `Search(String)`, `Move(i32)`, `Page(i32)`, `Freeze`, `Refresh`, `DateTime(DateTimeSnapshot)`, `ReplaceItems(Vec<ToolItem>)`, `Select(ToolToken)`, `CommitApplied { plan_id:u64, applied:bool }`, `TargetChanged(u64)`, `PrivacyChanged(bool)`；C1 增加翻译变体。`ToolKind` 包含 Emoji/Symbol/Clipboard/Phrase/Calculator。提交 plan ID 一次性消费，CommitApplied 只确认当前 plan，不重复插入或学习。
- `DateTimeSnapshot` 为 Gregorian `year:i32`, `month/day/weekday/hour/minute/second:u8`, `timezone:String`，weekday 使用 ISO 1=Monday…7=Sunday，先校验合法日期。`date_candidates(raw: &str, snapshot: &DateTimeSnapshot) -> Vec<String>`。
- `evaluate(input: &str) -> Result<Calculation, CalculatorError>`；`Calculation { text: String, approximate: bool, financial: Option<String>, chinese: Option<String> }`；`numeral_candidates(raw: &str) -> Result<Vec<String>, CalculatorError>` 保留输入小数逐位读法。错误 enum 区分非法/未完成/除零/溢出/超限，不用旧结果 fallback。
- `ToolItem { id:String, label:String, text:String, kind:ToolKind }`；`ToolToken(u64)` opaque。token 注册表绑定 target、kind、snapshot revision、item ID、text；`CommitPlan { id:u64, target_token:u64, text:String, origin:CommitOrigin, format:FormatPolicy }`。`CommitOrigin` 明列 L1/L2/EnglishDirect/Emoji/Symbol/DateTime/Calculator/Number/Phrase/Clipboard/Translation/Raw；`FormatPolicy` 为 Eligible/PreserveRaw/PreserveAsciiStructure。不得用输出字符串猜来源。
- 新函数 `lx_host_utilities_v1(host: *mut LxHost, command_json: *const u8, command_len: u32, out: *mut *const LxUtilitiesFrameV1) -> LxStatus`。输入 UTF-8 JSON envelope 固定 `version=1`, `command`, `now_ms`, `target_token`, `secure`；payload 在 FFI 一次解码成强类型。
- `#[repr(C)] LxUtilitiesFrameV1 { version:u32, struct_size:u32, revision:u64, frame:*const LxFrame, payload:*const u8, payload_len:u32, reserved:u32 }`；frame/payload 均由 host 拥有，借用到下次宿主修改；Swift 必须当次复制。JSON 帧键固定 `version`, `revision`, `mode`, `query`, `items`, `selected_index`, `has_more`, `notice`, `requested_item_ids`, `commit_plan`, `translation`，可空字段用 null。command/帧最大 8MiB，注入窗口最多 50 项；不把全部 phrase/history 永久复制进 Rust。

- [ ] **Step 1:** `utilities.rs` 集成测试固定 `2026-11-10 15:52:09`：riqi/rq 两种日期，sj/shijian 两种时间，xingqi 星期二/周二；子串不触发、首选保留。断言 `v1+2*3 -> 7`、`v12345.67` 两个中文结果精确等于设计文本，`1/3` approximate、负数/零/分组零/16整数/28有效位/12小数和 64 token/16 nest 边界；除零后旧 `7` 不可提交。覆盖 `lv/nv`、双拼/形码 v、菜单计算入口和普通 raw Enter。calculator 测试中的核心断言为：

```rust
assert_eq!(evaluate("1+2*3").map(|value| value.text), Ok(String::from("7")));
assert!(evaluate("1/0").is_err());
```
- [ ] **Step 2:** `cg cargo test -p engine --test utilities`，预期缺少模块/行为 FAIL。FFI 测试添加旧 layout 恒定、未知版本/无效 UTF-8/空指针长度/超限拒绝后旧按键仍可用，再 `cg cargo test -p ffi --test utilities_abi` 确认 RED。
- [ ] **Step 3:** 实现 checked i128 decimal/有理中间表示与有界递归解析，按上述错误分类保留原文。只在全拼空组合 bare-v 后允许的字符或 bare-v+Space 捕获；`lv/nv` 不捕获，其他方案仅菜单入口。日期在原 L1 首项之后由同一 Rust 组装器插入，与 Emoji/L2 冻结统一注册 token；旧 iOS 未配置新能力时不注入这些工具项。
- [ ] **Step 4:** 实现 UtilitySession 和新增 ABI：拒绝非空普通组合打开工具而不改状态；已接受打开才发布面板状态；bare-v+Space 消费前缀不上屏。选择只传 token，不能夹带新正文。新增普通候选类别数值只追加，所有旧数值/layout 保留；普通 Input 携带原有 SelectionIntent，复用抽取后的现有 Rust 事务/publish 路径，保留 FrameStore、L2 身份和冻结 bookkeeping，不从 C ABI 里重入 C ABI、不重复处理按键。增加 `mixed_l1_tool_l2_selection_matches_visible_frame`，断言可见序号、实际提交和 proof 对应，日期/Emoji 插入不串位。C header 显式导出新类型。Swift bridge 加版本拒绝/复制帧的测试。
- [ ] **Step 5:** 增加 `date_token_freezes_across_midnight_and_timezone_change`：注入新时间前后 token/文本一起变，导航后冻结旧文本/token，下一次编辑/刷新才更新。Swift 仅在可见且未冻结时每秒注入；不调用 AI Scheduler、不推进翻译 Generation。覆盖数据更新/关闭/target 变更后旧 token 拒绝。
- [ ] **Step 6:** 重跑 engine/ffi RED 命令及现有 `layout`/`ai_layout`；按总计划命令再生 header 并检查差异。跑 `swift test --package-path apple/macos --filter UtilitiesBridgeTests`（先构建真实 ffi）。提交 `feat(core): add deterministic input utilities and versioned bridge`，把 UtilitySession/CommitPlan/JSON 契约冻结给 B/C。

## Task A3：来源明确的实际提交与自动空格

**Files:** Create `core/crates/engine/src/commit_format.rs`, `core/crates/engine/tests/commit_format.rs`, `apple/macos/Sources/InputController/{CommitPipeline.swift,AdjacentTextSnapshot.swift}`, `apple/macos/Tests/TrackBTests/CommitPipelineTests.swift`; Modify engine exports, FFI utility formatting command, `apple/macos/Sources/InputController/{InputController.swift,OwnCommitReceipt.swift,CommitObserver.swift}`, `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`, preferences and config tests.

**Interfaces:** `SpacingOptions { han_latin:bool, han_digit:bool }`；`AdjacentText { left:Option<String>, right:Option<String> }` 两边最多一个已证明完整 grapheme；`format_commit(text: &str, options: SpacingOptions, adjacent: &AdjacentText, policy: FormatPolicy) -> FormattedCommit`，返回 `text:String`, `utf16_len:usize`, `inserted_prefix:bool`, `inserted_suffix:bool`。通过同一 utility ABI `FormatCommit` command 暴露，不再增加另一 host handle。

Swift `CommitPlan`/`UtilityCommand`/`UtilityFrameSnapshot` 是 RustHostBridge 中对应 wire 的 Decodable/Encodable 类型，使用明确 CodingKeys 映射上述 snake_case，不重新发明字段。`CommitContext` 包含 `client:(any IMKTextInput)?`, `targetToken:UInt64`, `adjacent:AdjacentTextSnapshot`, `secure:Bool`；`AdjacentTextSnapshot` 保存最小左右 grapheme、当前 selection 与 target 的 proof，缺失一侧明确为 unknown。`@MainActor CommitPipeline.insert(_ plan: CommitPlan, context: CommitContext) -> CommitOutcome`；`CommitOutcome` 为 rejected/inserted(receipt:OwnCommitReceipt?)。不可回读时不伪造已验证范围，也不因 receipt 缺失自动重试插入。仅在已调用插入后发送一次 CommitApplied 和统计/context/tick；被拒绝则回传 applied=false。工具/外来/翻译不登记为 L3 自产句。普通 L1 学习仍以原候选与读音进行，格式化不触发第二次学习。

- [ ] **Step 1:** Rust 参数化断言两个开关四种组合；`你好Linux -> 你好 Linux`、`Linux你好 -> Linux 你好`、`第5章 -> 第 5 章`，已有空白/换行不重复；假名非 Latin、Emoji ZWJ 不拆。未知邻接不猜；raw Enter、显式 raw、URL/邮箱/代码保持不变。`cg cargo test -p engine --test commit_format` 确认 RED。formatter 用例以真实函数为入口：

```rust
let formatted = format_commit("你好Linux", SpacingOptions { han_latin: true, han_digit: false }, &AdjacentText { left: None, right: None }, FormatPolicy::Eligible);
assert_eq!(formatted.text, "你好 Linux");
assert_eq!(formatted.utf16_len, 8);
```
- [ ] **Step 2:** 实现纯 formatter；只识别 Han/Latin/ASCII digit 边界，grapheme 由宿主提供完整相邻片段；不增加热路径大依赖。FFI 校验边界片段后调用强类型接口，输出长度按实际文本计算 UTF-16。
- [ ] **Step 3:** Swift 测试 `cross_commit_latin_digit_spacing_uses_exact_caret_proof`、`external_edit_invalidates_cached_grapheme`、`formatted_receipt_uses_actual_utf16`、`non_l1_sources_never_register_produced_sentence`：用真实 coordinator/readback seam 和 LearnLog，断言一次 insert、一次上下文更新、L1 学习不重复；移动/鼠标/undo/focus/external paste 后缓存失效。`swift test --package-path apple/macos --filter CommitPipelineTests` 确认旧旁路不能满足测试。
- [ ] **Step 4:** 将现有 `apply(frame:)` 和 `commitGeneratedText` 的插入/receipt 分支迁入薄的来源感知接缝；不把后者原有 `.l1` 归属传播给外来输出。两个开关开启时直接透传的可打印英文字母/ASCII 数字也走该接缝；快捷键/控制键/marked composition 不截获。原候选内容/读音与格式化后实际插入文本分别传给各自已有消费者。
- [ ] **Step 5:** 更新配置属性、CodingKeys、decode defaults、encode、设置 UI；旧 config 缺字段仍为 false。普通/英文直接输入、日期数字、工具及翻译全部消费 CommitPipeline。重跑 Rust/Swift 新测试及 `LingxiConfigurationTests|CloudL2OwnCommitTests|InputControllerApplySettingsTests`。
- [ ] **Step 6:** 删除已迁移的重复插入/格式化分支，保留有调用者的 L4/ASCII 结构功能。提交 `feat(input): add source-aware commits and optional spacing`。
