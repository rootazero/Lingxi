# 工具面板与本地数据 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付可主动打开的 Emoji/符号/常用语/剪贴板工具栏，历史 opt-in、内存有界，所有选择使用同一目标证明和提交路径。

**Architecture:** Swift 拥有系统剪贴板和版本化常用语文件；Rust 只接收当前有界可见窗口并拥有搜索/选择/可提交状态。一个工具面板渲染同一帧，所有入口汇合到 A2/A3。

**Tech Stack:** Foundation、AppKit、现有 InputController/HostSupport/Preferences、RustHostBridge utility ABI、Swift Testing/XCTest。

**Spec:** `docs/superpowers/specs/2026-11-12-input-utilities-design.md` §6/9/11/12；必须同读 `2026-11-12-input-utilities.md` 的全局约束和 A 计划的 ToolItem/ToolToken/CommitPlan 接口。

## Global Constraints

- 历史默认关闭，最多 20 条，单条 <=64KiB UTF-8，仅内存；关闭/退出清空，安全期暂停并跳过期间变更；不进磁盘、AI、日志、crash 附件、QuickReplyMemoryStore 或 Learner。
- 常用语默认空；最多 1000 条，正文 <=16K Unicode scalar，纯文本，可换行；按唯一 ID 编辑，损坏原文件保留，不清空重写。
- `Command+.` 仅 Lingxi 当前非安全目标处理；不注册全局 hotkey。全拼 bare-v+Space 由 Rust 接受后才显示；双拼/形码 v 不抢占。
- 打开非空普通组合不自动提交/丢弃。所有工具用 A2 token 选择，用 A3 CommitPipeline 插入；Swift 不根据可见索引另猜提交文字。
- 辅线只能在独立工作树写新模块/独立测试；共享 InputController.swift、Package.swift、配置 schema/治理文档由主线集成。

## Review Focus

1. enable 时已有剪贴板及打开列表：不偷偷补录旧内容；B1 测试。
2. concealed/transient、secure/未知安全状态及安全期 changeCount 跳变：不采集/补读；B1 测试。
3. 多窗口改常用语、损坏 JSON、删除后再点旧列表：旧 token 无效，旧文件保留；B2/B3 测试。
4. 工具面板出现时组合/目标变化：已接受状态和真正输入目标一致；B3 测试。
5. 鼠标和 Enter 连续触发、翻页后旧 selection：同一 CommitPlan 不插入两次；B3/A3 联合测试。

## Task B1：opt-in、只在内存的剪贴板历史

**Files:** Create `apple/macos/Sources/InputController/{ClipboardHistoryStore.swift,ClipboardHistoryService.swift}`, `apple/macos/Tests/TrackBTests/ClipboardHistoryTests.swift`; main modifies `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`, preferences, input activation/privacy hooks; update `CLAUDE.md` §5 and `AGENTS.md` 同一窄例外指针。

**Interfaces:**

- `struct ClipboardHistoryItem: Equatable, Sendable { let id: UUID; let text: String }`；Foundation store `mutating func ingest(_ text: String) -> ClipboardCaptureResult`、`mutating func clear()`、`var items: [ClipboardHistoryItem] { get }`，内部 MRU 去重与 20 条上限。`ClipboardCaptureResult` 为 inserted/duplicate/empty/tooLarge。
- `@MainActor ClipboardHistoryService` 拥有进程内唯一 store 和 polling 生命周期；`setEnabled(_ enabled: Bool)`, `poll()`, `privacyChanged(secure: Bool?)`, `captureCurrentClipboard()`, `clear()`，只暴露只读 items/notice。`secure=nil` 按不可靠安全状态暂停。service 初始化可注入 `ClipboardReader`，生产实现使用 NSPasteboard。
- `@MainActor protocol ClipboardReader`：`var changeCount:Int { get }`、`func readPlainText() -> ClipboardReadResult`；结果为 text(String)/empty/unsupported/sensitive。读取者在读取正文前检查 concealed/transient 标记，不转换图片/文件/富文本为文字。
- 配置 `clipboardHistoryEnabled: Bool = false`。启用时只记录当前 changeCount，不读取内容；以后非安全期的 changeCount 变化才读取。安全期/恢复时只更新基线，不补读；打开列表不触发 read。

- [ ] **Step 1:** 新增 `default_off_never_reads`、`enable_does_not_import_current_clipboard`、`mru_deduplicates_and_keeps_twenty`、`oversize_utf8_is_ignored_without_truncation`、`secure_resume_skips_backfill`、`disable_clears_and_stops_reads`。用真实 store + reader seam，断言 21 次复制淘汰最旧、重复移首、64KiB 边界、未知安全态/敏感类型不读正文。对应 fixture 的明确断言包括：

```swift
#expect(reader.plainTextReadCount == 0) // default-off fixture
#expect(store.items.count == 20) // 21-copy fixture
#expect(store.items.isEmpty) // after disable
```
- [ ] **Step 2:** `swift test --package-path apple/macos --filter ClipboardHistoryTests`，记录不存在接口导致 RED；先满足总计划真实 ffi/SwiftPM 依赖，不能以未链接当行为失败证据。
- [ ] **Step 3:** 实现 bounded store 与 service，500ms polling 只在用户启用且可可靠判断非安全状态时运行；退出/禁用销毁 timer 并清空。当前 system pasteboard 仅显式 `captureCurrentClipboard()` 可即时加入，仍经相同 gate。给超限/敏感状态简洁可见说明，不输出内容日志。
- [ ] **Step 4:** 主线增加配置默认/编码/设置说明和生命周期 hook；设置显示自动采集、20 条、内存、退出清空；加「清空历史」「加入当前剪贴板」。按用户批准修改治理例外，明确不传播到 L4/AI/iOS。
- [ ] **Step 5:** 重跑新测试及 `LingxiConfigurationPrivacyTests|QuickReplyCoordinatorTests|InputPrivacyPolicyTests`；检查无历史文件路径/编码调用/AI request 引用。提交 `feat(tools): add opt-in in-memory clipboard history`。

## Task B2：常用语 JSON 存储与 CRUD

**Files:** Create `apple/macos/Sources/HostSupport/CustomPhraseStore.swift`, `apple/macos/Tests/HostSupportTests/CustomPhraseStoreTests.swift`, `apple/macos/Sources/InputController/CustomPhraseEditor.swift`; main modifies preferences, `core/crates/engine/src/utilities/catalog.rs`（Create）、utility event dispatch、`core/crates/engine/tests/utilities.rs` 和 FFI utility decoder。Rust 变更由主线完成，辅线只写 store/editor/独立测试。

**Interfaces:** `struct CustomPhrase: Codable, Equatable, Sendable { let id: UUID; var abbreviation: String; var name: String; var text: String }`。`CustomPhraseStore.init(url: URL)`、`load() throws -> [CustomPhrase]`、`save(_ phrases: [CustomPhrase]) throws`；document `{version:1, phrases:[...]}`，文件 `custom-phrases.json` 位于现有 Lingxi 用户数据目录。`save` 在边界校验数量/正文/ID/版本后原子写入，不对未知未来版本进行有损覆盖；UI CRUD 成功后推进数据 revision。Rust 通过 utility ABI 的 `BeginCatalogSearch { search_id:u64, catalog_revision:u64, query:String }`、`SearchCatalogBatch { search_id:u64, items:Vec<ToolItem>, complete:bool }` 搜索完整目录：宿主分批注入，每批 <=50；Rust 保留最多 1000 项的 ID/匹配级别/原顺序，不保留全部正文。完成后按缩写→名称→正文稳定排序，翻页返回 `requested_item_ids`；宿主只回填该页正文，Rust 注册当前可见 snapshot/token。过期 search_id/catalog revision 的 batch 被拒绝。

- [ ] **Step 1:** `custom_phrase_roundtrip_and_duplicate_names`：不同 ID 同名合法、可空 abbreviation、多行正文原样；`invalid_limits_do_not_replace_original_file`：1001 条/正文超 16K scalar/重复 ID/损坏 JSON/未来版本均报告错误且文件 bytes 不变。另在 A2 的 Rust utilities 测试增加 `phrase_search_finds_match_after_first_batch`：70 项里仅第 70 项命中，必须可找到；新 query/编辑目录后旧 batch 和旧 token 拒绝。运行 `swift test --package-path apple/macos --filter CustomPhraseStoreTests` 与 `cg cargo test -p engine --test utilities phrase_search` 记录 RED。round-trip/损坏输入夹具的关键断言为：

```swift
#expect(try store.load() == phrases)
#expect(try Data(contentsOf: fileURL) == originalBytes) // after rejected save
```
- [ ] **Step 2:** 用 Foundation Codable 和现有数据目录解析接缝实现原子 load/save；不引入 AppKit 到 HostSupport、不复用 QuickReplyMemoryStore，不把短语自动写入学习或候选词库。
- [ ] **Step 3:** 实现列表/新增/编辑/删除，保留稳定 UUID；保存失败保留表单与原数据。Rust 对完整目录分批检索，在 A2 UtilitySession 中持有 ID/排序键和最多 50 项可见正文；不能只搜索首页 50 条。变更推进 catalog/snapshot revision 并拒绝旧 batch/token。
- [ ] **Step 4:** 重跑新测试、A2 stale token 测试和 HostSupport config/store tests；提交 `feat(tools): add custom phrase management`。

## Task B3：统一工具面板、入口、选择与设置

**Files:** Create `apple/macos/Sources/InputController/{UtilityPanelController.swift,UtilityPanel.swift,InputController+Utilities.swift}`, `apple/macos/Tests/TrackBTests/UtilityPanelCoordinatorTests.swift`; main modifies InputController.swift key/mode/menu/activation hooks、preferences field/category indexes、必要 Package.swift target dependencies；依赖 A1/A2/A3 和 B1/B2。

**Interfaces:** `@MainActor UtilityPanelController.render(_ frame: UtilityFrameSnapshot, anchor: NSRect)`、`close()`，用户动作通过单一 `(UtilityCommand) -> Void` callback 返回；Swift snapshot/command 类型由 A2 bridge 定义，含复制后的 items/token/revision/target/notice/commitPlan。打开时不先显示空的“假成功”面板；Rust 接受后 render，拒绝则仅提示。

- [ ] **Step 1:** `open_nonempty_composition_preserves_keys`、`command_period_is_local_and_secure_gated`、`bare_v_space_is_quanpin_only`、`emoji_alias_search_and_page_selection`、`target_change_rejects_pending_click`、`phrase_edit_invalidates_visible_token`、`keyboard_click_same_token_commits_once`。断言打开/关闭不 insert；方向/分页不猜文本；旧 token 拒绝后新目标不收到任何 insert；已有组合完整保留。`swift test --package-path apple/macos --filter UtilityPanelCoordinatorTests` 确认 RED。在旧目标/重复 token 两个独立夹具中断言：

```swift
#expect(insertedTexts.isEmpty) // stale target
#expect(insertedTexts == [selectedItem.text]) // keyboard + duplicate click
```
- [ ] **Step 2:** 实现一套四类 tab 外壳：Emoji、Symbol 使用 A1；Clipboard/Phrase 仅注入有限可见窗口到 A2。方向/翻页/Enter/click/Escape 都发送 Rust 命令；搜索支持可编辑 Unicode/英文/拼音，不照搬参考项目只收字母/吞未知快捷键的事件循环。每页最多 50 条，不同步生成数千控件。
- [ ] **Step 3:** 加 Command+period、全拼 v+Space 和模式菜单等价入口；Focus/security change 清空搜索并关闭，历史目标变更时允许保留列表但旧目标不可提交。消费一次性的 CommitPlan，经 A3 目标检查→实际插入→来源感知回执；拒绝后保留可编辑状态，不自动转向新 client。
- [ ] **Step 4:** 接入常用语编辑与历史设置；同步 PreferencesCategories/FieldValues/Layout 的索引。A1 Emoji 开关继续独立于英文与 AI master；关 AI 后工具/日期/历史/空格继续可用。空结果/坏资源/禁用历史有可理解的界面状态。
- [ ] **Step 5:** 跑新测试、A2 工具 token/普通键回归、`QuickReplyRuntimeTests|QuickReplyCoordinatorTests|InputControllerApplySettingsTests`；检查 helper 或 AppKit 没有混入 shared/iOS。窄/宽窗口、键盘和鼠标操作列为原生验收清单，未试打则明确标记。提交 `feat(macos): wire unified input utility panel`。
