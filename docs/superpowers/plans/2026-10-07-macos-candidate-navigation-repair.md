# macOS 候选导航契约修复 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让横排未修饰 `=`/`-` 按实际变宽完整行导航、落目标行首，并以精确视口和统一绝对索引完成所有可见选择。

**Architecture:** Rust 保存已有全表物化结果，独立 slice store 与唯一 publisher 共用缓存，新增 query/set_view 而不扩展旧事件编码。Swift 复用前向 greedy 原语，维护跨批次完整 RowChain、全表稳定编号列和带来源身份的最终 geometry；选择在同一串行闭包内 query→SELECT，仅最终提交帧进入普通提交闸门。两条实现线隔离，ABI ready 后临时 integration branch 联调，不建立第二组成状态机。

**Tech Stack:** Rust edition 2024 / rust-version `1.96`；Swift tools `6.0` / language mode `.v6` 严格并发；AppKit、IMKit、XCTest、Cargo、cbindgen；现有 staticlib `core/target/release/libffi.a`。

**Spec:** `docs/superpowers/specs/2026-10-07-macos-candidate-navigation-repair-design.md`（2026-10-07 设计，完整书面已批准；本计划仍待书面批准，以下全是未来执行步骤，不是已测事实）。

## Global Constraints

- 当前只授权 writing-plans：书面计划批准前禁止产品/测试修改、编译、GUI、安装依赖、生成头、合 main；执行方式已指定为 Agent 实现/大量读取/测试，父分析编排验收，不重新询问设计。
- 本 worktree 为 `docs/macos-candidate-navigation-design`，计划起点 `40ced31568553a33f31a3e4dbbe558a1ee2b36f0`；spec 源码基线仍为 `9599963c1fc1c77078fd57644f09d6a33e6c696a`，不重写历史。
- `apple/macos/Package.swift` 的实际最低系统为 macOS `26.0`，不是 27；当前测量机 M4 Mac mini / Mac16,10 / 16GiB、macOS 27.0.1 / 26A434 是实验环境，不是硬件门槛。
- Rust 库无网络、系统 API、时钟、线程、Tokio；unsafe 仅 format/ffi，每处不变量；非测试无 unwrap/expect；不新增第三方 UI 或 GPL 依赖、不改排序/候选算法/Learner/SentenceScorer 接缝。
- 原创/宽松许可 fixture；不复制 rime-ice 词条到测试、注释或报告；seed.lx/NOTICE 使用新 worktree 的许可有效构建，不读取用户学习目录。
- 既有 C layout/tag/status 不变；新增三结构严格遵守 spec §3.1；单批 limit≤45，展开≤5 个完整行且总项≤45，45 是容量不是行长。
- 所有借用仅到下一任意同 handle FFI 调用开始前；失败调用也结束旧借用。Swift 同队列全复制后才 nextcall/await；Rust session_id=0 不冒充激活身份贯通。
- 性能：Engine 单键 p99≤5ms；宿主≤一个输入周期，不用 displayHz 代替输入节奏；warm navigation 不退化，cold/prefix/memory 先 T1 冻结数值再性能改动。
- Cargo（包括 fmt/cbindgen 的 Cargo 间接调用）逐条经 `/tmp/lingxi-cargo-guard.sh`，该已存在 guard 持 `/tmp/lingxi-cargo.lock`，锁内用 vm_stat 实际 page_size×(free+inactive+speculative)≥4GiB；不足只 purge/非交互 sudo -n purge 后复查，失败停止，不关应用、不删数据、不收密码。
- 下文命令从实施 worktree 根运行；简称 `G` 必须先定义 `G=/tmp/lingxi-cargo-guard.sh`。每组 RED/GREEN 独立留证；可一次 compiler run 跑 2–3 组已写的 case，不能跳过 RED 或延后必要依赖构建。
- Swift lane 只写 apple/；Rust lane 只写 core/（包括 cbindgen/生成头）；临时 integration branch 接入已验收的 Rust 段满足 Swift 依赖，不等于提前合 main。父不代写实现。
- 每 task 小提交、定点 review；末尾核对 staged tree/无未暂存遗漏与 clean commit，再整分支验收，最后经用户交付门 `--ff-only` 合 main。
- 不碰 main 的既存 `NOTICE-seed.txt`、旧 native-ui worktree 或其 `.local`；真实 E2E 仅自建新文档，权限/安装/输入源切换是人工 checkpoint，不擅切 SCIM、读用户文档/剪贴板、用真密码、关应用。
- 诊断仅 spec §8 metadata；安全输入不落日志；本次不宣称完整 native B/D、像素一致、`]` 原报告根因或 installed build 匹配已完成。

## Review Focus

1. R1：候选前缀未变但 persist 错误/maintain Unchanged 重建用户 ID，旧 cache 不得再次 resolve；T3 `mutator_invalidates_before_user_id_rebuild`。
2. R2：45 批次恰好截在未完行，lookahead 必须保留且 nextUnread 前进，不能误判尾行；T6 `testBatchEndIsNotRowEnd`。
3. R3：字体数字宽度不等、99→100 和无效 metrics，编号列不能随 batch 或 NaN 裁切；T5 `testAllDecimalLabelsFitStableColumn`。
4. R4：用户点击旧 geometry 后布局/激活改变，不能换成当前 generation 掩盖来源；T9 `testOldPayloadRejectedAfterLayoutOrActivationChange`。
5. R5：已接管翻行在首尾/stale 时仍消费且零文档写入；T8/T9 `testBoundaryAndStaleRowActionNeverWritesClient`。

---

## 文件映射、接口与依赖

- T1：Rust `core/crates/ffi/tests/navigation_perf.rs`、`core/crates/engine/tests/navigation_perf.rs`、`core/tools/experiments/candidate_navigation_perf.py`；Swift `apple/macos/Tests/NavigationPerformanceTests/NavigationPerformanceTests.swift` 与 Package.swift。只建立可复跑测量/冻结门，不改产品行为。
- T2：`core/crates/engine/src/{types.rs,engine.rs}`、`core/crates/cli/src/commands/bench_learning.rs`、现有 engine/learning caller tests；仅索引宽化。
- T3：`core/crates/ffi/src/{host.rs,frame.rs}` 与 ffi/tests/host.rs；全表缓存、生命周期、统一 publisher。
- T4：`core/crates/ffi/src/{abi.rs,decode.rs,lib.rs,host.rs,slice.rs}`、cbindgen.toml、include/lingxi_track_a.h、ffi/tests/{layout.rs,decode.rs,slice.rs}；独立 store/精确入口。
- T5：`apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift`、CandidateGeometry.swift、CandidatePanelController.swift、Tests/PanelGeometryTests/StableNumberMetricsTests.swift；编号度量。
- T6：同 target 的 `CandidateRowChain.swift`、CandidateLayout.swift、CandidateGeometry.swift、Tests/PanelGeometryTests/CandidateRowChainTests.swift；纯前向行链/完整视口。
- T7：RustHostBridge/{CandidateSliceSnapshot.swift,RustHostBridge.swift}、RustHostBridgeFFI/RustFFIBackend.swift、Tests/{BridgeTests/CandidateSliceBridgeTests.swift,FFIBridgeTests/CandidateSliceFFITests.swift}、Package.swift；拥有型 DTO/后端接入。
- T8：HostSupport/{SemanticEvent.swift,CandidateSelectionPayload.swift}、KeyEventNormalizer.swift、InputController/CandidateNavigationCoordinator.swift、CandidatePanelController.swift、Tests/{KeyEventNormalizerTests/KeyEventNormalizerTests.swift,NavigationTests/CandidateNavigationTests.swift}、Package.swift；action、最终 geometry、payload 生产。
- T9：InputController.swift、ClientSession.swift、RustHostBridge/FrameGate.swift、Tests/NavigationTests/{CandidateSelectionTests.swift,MockTextInput.swift}；唯一提交链/本地身份。
- T10：apple/macos/Scripts/{build-input-method.sh,verify-navigation-bundle.sh}、Tests/NavigationTests/BundleCompatibilityTests.swift；构建身份/兼容门；两线各自更新所属测量 harness 的 after 适配，不跨写。

依赖图：`T1→T2→T3→T4` 与 `T1→T5→T6` 可并行；`T4→T7`；`T6+T7→T8→T9→T10`。T5/T6 不依赖尚未产出的 C 头，T7 先定义 snapshot DTO 后 T8 消费。T7 fake backend 扩展既有 BridgeTests fake（随本 task 修改原测试文件），不依赖未声明 helper。

当前已有事实：Engine `fn select(&mut self, index: usize) -> Option<String>`、`KeyEvent::Select(u16)`；HostBackend 的 process/persist/maintain/setLearningEnabled/destroy；`FrameSnapshot`/`CandidateItem`；`CandidateLayoutItem`/`CandidatePanelLayout.cells`/`CandidateCell.absoluteIndex`；HostExecutionContext.sync、RustHostBridge.performOnQueue；不另起同义抽象。

## Task 1：冻结可复跑 baseline 与预算（前置门）

**Files:**
- Create: `core/crates/ffi/tests/navigation_perf.rs`。
- Create: `core/crates/engine/tests/navigation_perf.rs`。
- Create: `core/tools/experiments/candidate_navigation_perf.py`。
- Create: `apple/macos/Tests/NavigationPerformanceTests/NavigationPerformanceTests.swift`。
- Modify: `apple/macos/Package.swift`，NavigationPerformanceTests依赖CandidatePanelController/RustHostBridgeFFI/HostSupport。
- Record: `core/tools/experiments/candidate-navigation-baseline.json` 与 `core/tools/experiments/candidate-navigation-budget.json`。
- Record: `apple/macos/Tests/NavigationPerformanceTests/baseline.json`；Package.swift exclude报告，不当资源。
- Harness职责：生成原创runtime TSV、复用既有临时词库/Frame深复制，测试功能只在对应test target，不变更产品。
**Interfaces:** Consumes: `Engine::handle(&mut self, event: KeyEvent) -> Frame`、`lx_host_process`、`CandidateLayoutEngine.horizontalRows(items:availableWidth:rowLimit:spacing:) -> [[UInt32]]`；Produces: Python `main(argv: list[str]) -> int`，CLI `--phase baseline|after --rust-report PATH --swift-report PATH --budget PATH` 及 `--self-test`；两个 metadata JSON 与冻结 `core/tools/experiments/candidate-navigation-budget.json`。

- [ ] **RED：写 `baseline_requires_identity_and_frozen_budget` / `testBaselineIncludesPrefixAndPeak`**。Rust 原创 sample fixture 复用 `engine::testkit::SAMPLE_TSV` 和 ffi/tests/host.rs 的临时词库/config/event 深复制方法；不重新搭产品 scaffold。
```python
assert validate(report_without_commit).ok is False
assert validate(report_without_prefix_or_peak).ok is False
assert freeze(baseline)["warm_nav_p99_ns"] == baseline["warm_nav_p99_ns"]
assert compare(after, budget_changed_after_freeze).ok is False
```
`validate(report: dict) -> Validation`、`freeze(baseline: dict) -> dict`、`compare(after: dict, budget: dict) -> Validation` 属本 task Python harness；`Validation` 为仅含 `ok: bool, errors: list[str]` 的 dataclass。
- [ ] **运行 RED**：`python3 core/tools/experiments/candidate_navigation_perf.py --self-test`；`swift test --package-path apple/macos --filter NavigationPerformanceTests.testBaselineIncludesPrefixAndPeak`。预期缺字段/冻结检查失败；先按 G 构建当前旧 ffi release 以满足真实链接，不得把链接失败当行为 RED。
- [ ] **实现测量及冻结**：测试-only Rust harness 计时，生产库不增加时钟；Swift 用 DispatchTime 计 D1 往返/布局，峰值由 macOS `/usr/bin/time -l` 的 maximum resident set size 与 harness cache/slice/row 字节计数分别报告，不把 RSS 冒充 phys_footprint。
固定原创负载：既有 sample 真实输入与 runtime 生成原创同音 TSV（128、4096 项，文本用原创序号组合，不保存词条到报告），变宽模型循环 `[20,61,133,420]pt`，oversize 840pt；宽度280/420/800、当前 theme.font、scale1/2、收展/前后/unknown-anchor 前向扫描。边界65536另用 T2 小 fixture，不造巨表。
每case先100次预热、10000样本、5独立轮；cold每样本先输入mutator/maintain。
prefix用旧全表物化后同一前向greedy从0到目标的参考成本，不声称旧接口已有query。
old warm为旧kind7导航+现有布局；after warm为实际行导航+布局，同一候选/字体/事件节奏，报告行为差异而非native等价。
生成TSV项数不等于实际候选total：必须记录实际Engine全表len，不能把128/4096词库条数当候选数。
行链压力模型另外用128/4096条纯Swift原创CandidateLayoutItem，标记synthetic，不冒充Engine/真实FFI吞吐。
每个baseline/after case须分类real-Engine、real-FFI或synthetic-layout；比较只在同类别/实际total相同的case进行。
报告 commit/dirty-tree hash、Rust/Swift版本、OS/build、machine、实际total/fixture hash、字体postscript/size、宽/scale、节奏（100Hz注入，预算周期10ms，仅此实验节奏）、样本数、p50/p95/p99、rebuild/prefix/expand/memory。真实输入节奏另在 T10 记录。
冻结规则不是“实施时自行决定”：每 case warm 上限取 old 五轮 p99 最大值；cold/rebuild 上限取 old 完整 publish 五轮 p99 最大值；prefix 上限取旧完整物化+参考前向布局五轮 p99 最大值；memory 上限取旧完整物化/布局参考峰值五轮最大值；Engine仍5ms。把实测数值及报告 SHA 写 budget，两线 review 后父冻结；无法得到有效数据或新功能必需成本超预算即阻塞并报告，不能自行加余量/改 after 阈值。
- [ ] **GREEN 与真实 baseline**（仅计划批准后执行）：
```bash
G=/tmp/lingxi-cargo-guard.sh
(cd core && "$G" cargo build -p ffi --release)
mkdir -p .local/nav-perf
(cd core && "$G" cargo test -p engine --test navigation_perf --release -- --ignored --nocapture) > .local/nav-perf/engine.log 2>&1
(cd core && "$G" cargo test -p ffi --test navigation_perf --release -- --ignored --nocapture) > .local/nav-perf/ffi.log 2>&1
/usr/bin/time -l swift test -c release --package-path apple/macos --filter NavigationPerformanceTests > .local/nav-perf/swift.log 2> .local/nav-perf/time.txt
python3 core/tools/experiments/candidate_navigation_perf.py --phase baseline --rust-report .local/nav-perf/rust.json --swift-report .local/nav-perf/swift.json --budget core/tools/experiments/candidate-navigation-budget.json
```
Rust tests 输出纯metadata JSON行；runner从 `.local/nav-perf/engine.log` 与 `.local/nav-perf/ffi.log` 合成指定rust-report。
Swift从 `.local/nav-perf/swift.log` 合成swift-report，并读取 `.local/nav-perf/time.txt` 的stderr峰值。
JSON行以 `NAV_PERF ` 前缀区别测试框架输出，runner忽略非前缀行；只有有效且全case齐全才写两个report及budget。
没有样本、缺case、实验身份不匹配返回非0，不创建空预算。
GREEN self-test PASS、两报告完整、冻结文件含数值与SHA；本任务完成前T2–T6不开始性能/产品改动。
- [ ] **提交**：`git add core/crates/{ffi,engine}/tests/navigation_perf.rs core/tools/experiments/candidate_navigation_perf.py core/tools/experiments/candidate-navigation-{baseline,budget}.json apple/macos/Package.swift apple/macos/Tests/NavigationPerformanceTests`；`git commit -m "test: freeze candidate navigation performance baseline"`。两 lane 分别 add/commit 自己路径，父汇入临时 integration branch，不跨 ownership。

## Task 2：Rust Select source interface 机械宽化

**Files:**
- Modify: `core/crates/engine/src/types.rs:8`。
- Modify: `core/crates/engine/src/engine.rs:92-93,232-260`（含cfg(test)小fixture）。
- Modify: `core/crates/cli/src/commands/bench_learning.rs:265-310,490-510`。
- Test: `core/crates/engine/tests/golden.rs`。
- Test/caller: `core/crates/engine/tests/learning.rs`。
- Test/caller: `core/crates/learning/tests/engine_roundtrip.rs`。
- Test/caller: `core/crates/learning/tests/data_safety.rs`。
**Interfaces:** Consumes: `Candidate`、`TextRef`、`Engine::candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>`；Produces: `KeyEvent::Select(u32)`、私有 `fn select(&mut self, index: u32) -> Option<String>`；CLI `fn selection(engine: &Engine, text: &str) -> Result<u32, Box<dyn std::error::Error>>`、`prepare_join(engine: &mut Engine, a: &Part, b: &Part) -> Result<u32, Box<dyn std::error::Error>>`、`finish_join(engine: &mut Engine, index: u32, expected: &str) -> Result<Duration, Box<dyn std::error::Error>>`。

- [ ] **RED：`select_u32_boundary_reaches_commit_path`、`select_out_of_range_echoes_without_commit`**。
```rust
let event = KeyEvent::Select(65_536u32); // 旧 u16 编译失败是本组 RED
assert_eq!(virtual_select(65_535, 65_537).commit.as_deref(), Some("原创甲"));
assert_eq!(virtual_select(65_536, 65_537).commit.as_deref(), Some("原创乙"));
assert!(virtual_select(u32::MAX, 65_537).commit.is_none());
assert_eq!(checked_index(65_536, 65_537), Some(65_536usize));
```
本 task 定义私有 `fn checked_index(index: u32, total: usize) -> Option<usize>`（生产 checked转换+range）；cfg(test) `fn virtual_select(index: u32, total: usize) -> Frame` 用两项稀疏候选 supplier 注入绝对索引，进入同一选择后的上屏分支，不生成65537词库；不导出产品 API。
- [ ] **运行 RED**：`(cd core && "$G" cargo test -p engine select_u32_boundary_reaches_commit_path)`；预期 Select 类型 u16/u32 不匹配；已有越界测试仍作为语义回归，不能只证明 cast 可编译。
- [ ] **实现**：Engine select 先 checked u32→usize 且<真实total，后续选择/部分上屏/finish_commit 算法不变；为稀疏测试只提取既有“取中选 Candidate 后提交”的私有 `fn select_candidate(&mut self, candidate: Candidate, sentences: &[Sentence]) -> Option<String>`，不另建候选排序路径。`virtual_select` 用原 sample Engine 和原创 owned Candidate 喂此分支，断言 index lookup 恰一次且没有截断。
Engine.Space 保持 select(0)；FFI 去窄化归 T3/T4。CLI 全表 candidates(0,usize::MAX)，去 selection 专属 u16 上限；保留 `Part.syllable: u16`、key_span 等音节/跨度类型。caller tests 改 checked u32，不用 `as` 静默截断。
- [ ] **GREEN**：`(cd core && "$G" cargo test -p engine)`；`(cd core && "$G" cargo test -p learning)`；`(cd core && "$G" cargo test -p cli)`；全部 PASS。另测试 checked_index(u32MAX,total小)拒绝；64位注入 total=u32MAX+1 报表示溢出由 T4负责，非现实内存分配。
- [ ] **提交**：`git add core/crates/engine/src/{types.rs,engine.rs} core/crates/engine/tests/{golden.rs,learning.rs} core/crates/cli/src/commands/bench_learning.rs core/crates/learning/tests/{engine_roundtrip.rs,data_safety.rs}`；`git commit -m "fix: widen absolute candidate selection to u32"`。

## Task 3：完整 cache、保守失效与唯一 publisher

**Files:**
- Modify: `core/crates/ffi/src/host.rs:131-254,303-309,383-540`。
- Modify: `core/crates/ffi/src/frame.rs`。
- Test: `core/crates/ffi/tests/host.rs`。
- Test injection: `core/crates/ffi/src/host.rs` 的cfg(test)用户ID/maintain outcome seam。
- 不新增另一host publisher模块，必要拆分只限store职责。
**Interfaces:** Consumes: T2 Select(u32)、既有 `FrameStore::publish<R>(..., resolve: R) -> *const LxFrame where R: Fn(&TextRef) -> Vec<u8>`；Produces: `LxHostInner.cached_candidate_snapshot: Option<Vec<Candidate>>`、`fn invalidate_candidates(&mut self)`、`fn ensure_candidates(&mut self) -> Result<(), LxStatus>`、`fn publish_frame(&mut self, engine_frame: &Frame, window_limit: u32) -> Result<*const LxFrame, LxStatus>`、`fn publish(&mut self) -> Result<*const LxFrame, LxStatus>`；全部私有。
`publish()` 给既有process/nav传 `min(page_size,45)`；T4 set_view给同一publisher传45，允许新highlight位于整个45窗。
新的精确view激活后用私有 `view_limit: u32` 保持45直到composition归零；旧kind7页动作仍按配置page_size算delta，不覆写为45对齐。
配置page_size=1的旧caller仍初始显示1项；同start/high的set_view可扩大展示窗但仍不推进generation，逻辑nav未变。

- [ ] **RED：`mutator_invalidates_before_user_id_rebuild`、`refresh_preserves_generation_and_cache`、`escape_resets_nav_but_keeps_last_commit`**。
```rust
assert_eq!(after_persist_error.generation, before.generation + 1);
assert_eq!(after_unchanged.generation, before.generation + 1);
assert_eq!(after_deferred.generation, before.generation + 1);
assert_eq!(refresh.generation, before.generation);
assert_eq!(materialization_count_after_two_queries, 1);
assert_eq!((after_escape.window_start, after_escape.highlight), (0, 0));
assert_eq!(engine.last_commit(), remembered.as_ref());
assert!(!resolved_old_user_id_after_mutator);
```
计数/resolver/maintain失败注入只cfg(test)，复用Engine Learner测试设施。
本task未有query入口：materialization_count断言调用两次ensure_candidates，T4再把同断言迁到公开query回归。
对每有效input、Reset即使空、persist成功/错误、maintain全部四结果逐项断言++恰一次。
旧borrow只能先复制，不能测试中解引用失效指针来“证明”。
- [ ] **运行 RED**：`(cd core && "$G" cargo test -p ffi mutator_invalidates_before_user_id_rebuild)`；`(cd core && "$G" cargo test -p ffi --test host)`；预期旧 persist不++/Unchanged不失效/导航残留失败。
- [ ] **实现**：mutator开始前丢完整 cache及 slice（T4新增后连入）、终止旧borrow，generation++一次；不得有限Frame compare或只看Merged。普通 input用 `Engine::keys()` 与 `segment_count()` 的前后组成快照判变化，Escape/Reset必0/0；persist/maintain保合法nav，不混同候选失效。
保持缓存来源是 engine.candidates(0,usize::MAX) 完整Vec，publisher从中取窗口、resolve在稳定段即时复制，不保存未来待resolve ID。候选total checked u32；旧状态guard：空0/0、越界start修到合法候选、high修在真实窗，不将合法尾start回拉45；保旧kind6/7 caller/步长含义，但其选择移动不再强制45-align覆写精确窗口。
key_event Select直接Some(KeyEvent::Select(index))；FFI Space当前合法highlight映射Select，Engine.Space不改。kind6 delta0/其余参数0是只读refresh，无handle调用、无++、无commit；原None0仍decode拒绝。process/nav/维护/refresh只有这一publisher，输入commit仅一次，nav/维护/refresh全部清commit。
- [ ] **GREEN**：`(cd core && "$G" cargo test -p ffi --test host)` 与 `... cargo test -p ffi mutator_`、`... cargo test -p ffi refresh_`；PASS。新增回归：有限前缀相同但全表尾变、维护导致空表、合法尾nav保留、旧high修窗内；更新旧panic测试为“out不写，旧borrow不可消费”，不能继续断言旧借用有效。
- [ ] **提交**：`git add core/crates/ffi/src/{host.rs,frame.rs} core/crates/ffi/tests/host.rs`；`git commit -m "fix: cache full candidates and invalidate before mutation"`。
T3 review额外核：每入口一次generation、组成变化与候选失效分离、cache弃在mutator前。
不能把“旧out没改写”推成“旧borrow仍可用”，新旧panic测试说明必须统一。
合法尾start保持exact；只对旧不合法publication状态guard修复，新请求拒绝归T4。

## Task 4：冻结 ABI、独立 slice store 与精确 set_view

**Files:**
- Create: `core/crates/ffi/src/slice.rs`。
- Test: `core/crates/ffi/tests/slice.rs`。
- Modify: `core/crates/ffi/src/abi.rs`。
- Modify: `core/crates/ffi/src/decode.rs`。
- Modify: `core/crates/ffi/src/lib.rs`。
- Modify: `core/crates/ffi/src/host.rs`。
- Test: `core/crates/ffi/tests/layout.rs` 与 `core/crates/ffi/tests/decode.rs`。
- Modify: `core/crates/ffi/cbindgen.toml`。
- Generate: `core/crates/ffi/include/lingxi_track_a.h`（Rust拥有）。
**Interfaces:** Consumes: T3 ensure_candidates/publish_frame；Produces: spec §3.1 三个 `#[repr(C)]` types 和两入口：
```rust
pub unsafe extern "C" fn lx_host_query_slice(host: *mut LxHost, request: *const LxSliceRequest, out_slice: *mut *const LxSliceResult) -> LxStatus;
pub unsafe extern "C" fn lx_host_set_view(host: *mut LxHost, request: *const LxViewRequest, out_frame: *mut *const LxFrame) -> LxStatus;
```
`SliceStore::new() -> Self`、`clear(&mut self)`、`publish<R>(&mut self, items: &[Candidate], generation: u64, session_id: u64, total: u32, start: u32, has_more: bool, resolve: R) -> Result<*const LxSliceResult, LxStatus> where R: Fn(&TextRef) -> Vec<u8>`；store拥有result/候选/text，不复用FrameStore。

- [ ] **RED：`slice_view_layout_exact`、`query_tail_is_exact`、`set_view_rejects_not_clamps`**。
```rust
assert_eq!((size_of::<LxSliceRequest>(), align_of::<LxSliceRequest>()), (32,8));
assert_eq!((size_of::<LxSliceResult>(), align_of::<LxSliceResult>()), (48,8));
assert_eq!((size_of::<LxViewRequest>(), align_of::<LxViewRequest>()), (32,8));
assert_eq!(offset_of!(LxSliceResult, items), 40);
assert_eq!((tail.actual_start,tail.count,tail.has_more), (total,0,0));
assert_eq!(bad_range_status, LxStatus::InvalidArgument);
assert_eq!(old_generation_status, LxStatus::StaleResult);
assert_eq!(same_view.generation, before_generation);
assert_eq!(changed_view.generation, before_generation + 1);
assert_eq!(changed_view.commit.len, 0);
```
逐字段offset按spec §3.1全测，仅此task引用完整表不在其他task重复。short-size只保证首u32可读；Null/out哨兵、version/flags/reserved、limits0/1/45/46、range/stale优先次序、u32MAX加法、total表示溢出逐例。
- [ ] **运行 RED**：`(cd core && "$G" cargo test -p ffi --test layout)`；`... cargo test -p ffi --test slice`；预期缺类型/函数；旧layout assertions全部保留，不能改旧常量来GREEN。
- [ ] **实现**：先size再完整读，结构→generation→range；只Ok写out，拒绝不改逻辑但旧borrow已终止。query start≤total/允许空尾、limit1..45、exact start、true hasMore；setView非空start<total/high∈[start,min(start+45,total))且候选可选择，空仅0/0；checked算术/usize范围，不clamp请求；同值不++、变化++一次保cache，publisher只输出commit空。
每个同handle入口都终止前一借用；即使None/short参数失败也不可跨调用持有。
入口可保物理buffer，但调用方有效期已结束；不得为测试继续解引用旧borrow。
SliceStore先拷完全部文本再回填指针，cache Static ID于mutator之前丢。
两extern均经既有ffi_guard；补query/view panic注入与out哨兵，不泄payload。
旧process SELECT也先用完整真实total校验index/checked usize，再进入T3mutator；越界InvalidArgument且不++，不再安全回显成功误导Swift。
Engine直调越界仍回显无commit，FFI拒绝规则与Engine行为明确分层。
set_view与SELECT遇total不能表达u32返回Internal，测试用计数注入，不申请巨Vec。
lib.rs reexport、cbindgen export显式新增两符号/三type；只Rust生成头。保LxHostConfig已有page_size校验/旧caller，不把新querylimit误改成64，不新增kind8/9/10或event reserved字段。
- [ ] **GREEN / ABI ready**：
```bash
(cd core && "$G" cargo test -p ffi)
(cd core && "$G" cbindgen --config crates/ffi/cbindgen.toml --crate ffi --output crates/ffi/include/lingxi_track_a.h)
(cd core && "$G" cargo build -p ffi --release)
nm -gU core/target/release/libffi.a | grep -E '_lx_host_(query_slice|set_view)$'
```
期望测试PASS、两个新符号均出现；头diff只有增量/借用注释，无旧字段/tag/status变化。先提交头再重新生成并 `git diff --exit-code -- core/crates/ffi/include/lingxi_track_a.h` 确认可复现。
- [ ] **提交**：`git add core/crates/ffi/src/{abi.rs,decode.rs,lib.rs,host.rs,slice.rs} core/crates/ffi/tests/{layout.rs,decode.rs,slice.rs} core/crates/ffi/cbindgen.toml core/crates/ffi/include/lingxi_track_a.h`；`git commit -m "feat: add exact candidate slice and view ABI"`。输出 ABI-ready commit 给 integration branch；Swift只读取该头。

## Task 5：稳定编号 metrics 与测绘共享列

**Files:**
- Create: `apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift`。
- Test: `apple/macos/Tests/PanelGeometryTests/StableNumberMetricsTests.swift`。
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`。
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:365-379,468-481`。
- 编号与正文测量边界分开，主题字体不改。
**Interfaces:** Consumes: 现 `CandidateNumberColumn.cellWidth(textWidth:numberColumn:) -> Double`、theme.font；Produces: `StableNumberMetrics: Equatable, Sendable { columnWidth: Double, usedFallback: Bool }`、`static func make(total: UInt32, digitAdvances: [Double], periodAdvance: Double, spacing: Double = 6, scale: Double, safeGlyphBound: Double?) -> StableNumberMetrics?`；`@MainActor static func measure(total: UInt32, font: NSFont, scale: Double) -> StableNumberMetrics?` 在同文件；`static func label(absolute: UInt32) -> String`。
供D1纯值测量的 `static func cellWidth(text: String, fontPostScriptName: String, fontSize: Double, numberMetrics: StableNumberMetrics) -> Double?` 属T5：CoreText按当前字体postscript/size量正文加W，不跨队列传NSFont/AppKit对象。
字体属性由主线程采成值；编号measure/draw的kern0/ligature0只作用编号，正文保现设置。

- [ ] **RED：`testAllDecimalLabelsFitStableColumn`、`testInvalidMetricsFallbackOrDisable`**。
```swift
let maxDigitAdvance = 8.25
let periodAdvance = 3.1
let decimalDigits = 3
let scale = 2.0
let m = try XCTUnwrap(StableNumberMetrics.make(total: 100, digitAdvances: Array(repeating: maxDigitAdvance, count: 10), periodAdvance: periodAdvance, spacing: 6, scale: scale, safeGlyphBound: nil))
XCTAssertEqual(m.columnWidth, ceil((Double(decimalDigits) * maxDigitAdvance + periodAdvance + 6) * scale) / scale)
for label in decimalLabels { XCTAssertLessThanOrEqual(measured(label) + 6, m.columnWidth) }
XCTAssertEqual(batchAtZero.columnWidth, batchAtNinety.columnWidth)
XCTAssertTrue(fallback.usedFallback)
XCTAssertNil(StableNumberMetrics.make(total: 100, digitAdvances: badDigits, periodAdvance: .nan, scale: 0, safeGlyphBound: nil))
XCTAssertEqual(StableNumberMetrics.label(absolute: 99), "100.")
```
测试decimalLabels含0…9、全部10…99、99/100、u32大total，scale1/1.5/2；测真实当前字体全部数字glyph并验证，不用假“9.00”。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter StableNumberMetricsTests`；预期新type缺失/旧batch列不稳定。本task纯target，但 SwiftPM可能链接可执行产物，复用T1已建旧archive，不擅绕链接。
- [ ] **实现**：d=digits(max(total,1))、a=max全部十数字advance、period真实`.`、spacing6；按spec公式ceil到scale。编号attributes同font/kern0/ligature0，测量与draw只持有同一metrics的W；正文attributes不变。
缺glyph/非有限度量用同font最大正水平bounding/advance上界safeGlyphBound替代a/s；scale仍需合法。无法有限安全上界返回nil，关闭新布局保L1且metadata warning；fallback改变layoutRevision由T8接入，不NaN→0。label以UInt64(absolute)+1避免u32溢出。删除当前batch widest-number用于新横排路径的分叉，保现字体。
- [ ] **GREEN**：同RED命令及 `swift test --package-path apple/macos --filter PanelGeometryTests`；PASS。测绘 integration assert text区域实际扣减==W、oversize整格clip、同revision切片前后W一致；99→100只有新candidate revision才重算。
- [ ] **提交**：`git add apple/macos/Sources/CandidatePanelController/{StableNumberMetrics.swift,CandidateGeometry.swift,CandidatePanelController.swift} apple/macos/Tests/PanelGeometryTests/StableNumberMetricsTests.swift`；`git commit -m "fix: share stable full-table candidate number metrics"`。

## Task 6：跨 slice 前向 RowChain 与完整 viewport

**Files:**
- Create: `apple/macos/Sources/CandidatePanelController/CandidateRowChain.swift`。
- Test: `apple/macos/Tests/PanelGeometryTests/CandidateRowChainTests.swift`。
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift`。
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`。
- RowChain/viewport均值模型，不持AppKit/FFI指针。
**Interfaces:** Consumes: T5 measured W生成的 `CandidateLayoutItem`、现 `horizontalRows` 贪心规则；Produces: `RowBatch { start: UInt32, total: UInt32, items: [CandidateLayoutItem], hasMore: Bool }`、`ConfirmedCandidateRow { start: UInt32, end: UInt32 }`、`CandidateViewport { start: UInt32, highlight: UInt32, rows: [ConfirmedCandidateRow], items: [CandidateLayoutItem] }`（均Equatable/Sendable）；`CandidateRowChain.init(candidateRevision: UInt64, layoutRevision: UInt64, availableWidth: Double, spacing: Double)`、`mutating func append(_ batch: RowBatch) throws`、`func row(containing index: UInt32) -> ConfirmedCandidateRow?`、`func viewport(start: UInt32, highlight: UInt32, expanded: Bool) -> CandidateViewport?`、`var nextUnread: UInt32`。

- [ ] **RED：`testBatchEndIsNotRowEnd`、`testUnknownAnchorRebuildsForward`、`testExpandedViewportContainsOnlyWholeRows`**。
```swift
XCTAssertNil(chain.row(containing: 44)) // 批前已有行[0,7)，本行[7,45)仅38项且hasMore=true
XCTAssertEqual(chain.nextUnread, 45)
XCTAssertNotNil(capacity45Chain.row(containing: 44)) // 从0放满45则capacity本身确认
XCTAssertEqual(completed.rows.map(\.start), referenceRows.map(\.start))
XCTAssertEqual(flattened, Array(0..<total)) // 不丢超宽lookahead，无重复
XCTAssertLessThanOrEqual(view.rows.count, 5)
XCTAssertLessThanOrEqual(view.items.count, 45)
XCTAssertEqual(view.start, view.rows.first!.start)
XCTAssertTrue(view.items.contains { $0.absoluteIndex == view.highlight })
```
case安排：先确认[0,7)，下一行从7跨第一个45批仍仅38项，续batch至capacity或lookahead确认。
另测从0起恰45窄项由capacity确认，不把它误判为未完行。
44项后超宽lookahead为下一行首；宽/窄/多字/oversize；目标在未知前缀。
五完整行累计46则仅前四，不补半行。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter CandidateRowChainTests`；预期type缺失/旧prefix45与贴底半行断言失败。
- [ ] **实现**：保存confirmed连续[start,end)与unfinished(start,nextUnread,width,length,items)及lookahead；未知anchor由同revision已知确认边界前向续流，否则0；禁止reverse greedy。nextUnread表示首次未消费项，续query不能重复rowstart；保留下一个超宽项不丢；只有lookahead/45容量/trueend确认行。
RowChain只metadata及未完成行/当前viewport文本，历史行不保全部CandidateItem；不重复Rust全表缓存。append验证批start==nextUnread、total稳定、索引连续/width有限，失败抛本task定义 `enum CandidateRowChainError: Error { case invalidBatch, invalidMetrics }`；未完成行不供导航，oversize独格clip。容量45只安全断行，正常变宽决定行长。
geometry增加 `CandidatePanelLayoutEngine.layout(viewport: CandidateViewport, preferences: CandidateLayoutPreferences, expanded: Bool, metrics: CandidateLayoutMetrics, origin: CGPoint = .zero) -> CandidatePanelLayout`，横排按viewport.rows从start依次布整格，不再rowWindow/fallbackRow贴底；原竖排layout保留，不改变绑定。保证high在actual cells非仅FFI45。
- [ ] **GREEN**：同RED及 `swift test --package-path apple/macos --filter PanelGeometryTests`；PASS；property fixture按不同batch切分（1/7/45）与一次完整前向参考同row边界；上/下rowstart往返，不断言同列。
- [ ] **提交**：`git add apple/macos/Sources/CandidatePanelController/{CandidateRowChain.swift,CandidateLayout.swift,CandidateGeometry.swift} apple/macos/Tests/PanelGeometryTests/CandidateRowChainTests.swift`；`git commit -m "feat: stream complete candidate rows across slices"`。
T6 review额外核：未确认尾行不用于导航；capacity确认与hasMore仍true可以同时成立。
批切分不改行链边界，lookahead在下一行复用而不是再次从rowstart查询。
历史只保边界，candidate文本仅保unfinished/current viewport，峰值计入T10。

## Task 7：拥有型 slice DTO 与真实 staticlib 后端

**Files:**
- Create: `apple/macos/Sources/RustHostBridge/CandidateSliceSnapshot.swift`。
- Test: `apple/macos/Tests/BridgeTests/CandidateSliceBridgeTests.swift`。
- Test: `apple/macos/Tests/FFIBridgeTests/CandidateSliceFFITests.swift`。
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`。
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`。
- Modify fake: `apple/macos/Tests/BridgeTests/BridgeTests.swift`。
- Modify: `apple/macos/Package.swift`。
- Read only: `core/crates/ffi/include/lingxi_track_a.h` 与 `apple/macos/Sources/CLingxiTrackA/include/lingxi_track_a_bridge.h`。
**Interfaces:** Consumes: T4两C函数/固定布局；Produces: `CandidateSliceSnapshot: Equatable, Sendable { generation: UInt64, sessionId: UInt64, total: UInt32, actualStart: UInt32, items: [CandidateItem], hasMore: Bool }`，显式同字段public init；HostBackend增加 `func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot`、`func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot`；bridge同签名同步throw门面，复用performOnQueue；`func withBackendTransaction<T>(_ body: (any HostBackend) throws -> T) rethrows -> T`。

- [ ] **RED：`testSliceCopiesAllBytesBeforeNextCall`、`testTransactionCannotInterleaveMaintenance`**。
```swift
XCTAssertEqual(snapshot.actualStart, 46)
XCTAssertEqual(snapshot.items.count, 1)
XCTAssertEqual(snapshot.items[0].text, copiedBeforeReset)
XCTAssertEqual(trace, ["query", "select", "maintain"])
XCTAssertEqual(snapshotAfterFailedNone, snapshotCopiedBeforeFailedNone)
XCTAssertThrowsError(try backend.querySlice(expectedGeneration: old, start: 0, limit: 1))
```
Fake复用既有HostBackend测试实现扩展新方法；真实FFI测试临时原创TSV/new empty learn dir，多次query→setView→None失败→persist→maintain→Reset→destroy之后只比较已复制值，不读旧指针。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter CandidateSliceBridgeTests`；预期缺DTO/后端methods。真实 `swift test --package-path apple/macos --filter CandidateSliceFFITests` 必须在T4 ABI-ready的release archive同分支已链接后运行。
- [ ] **实现**：RustFFIBackend构造size32/version1/flags0/reserved0请求，非Ok抛BridgeError，不消费旧out；解码slice size48/version1、count/items空表示、total/range/UTF8完整复制，遵循T4 result字段无额外flags。解码完成前禁止下一C调用；不保存pointer/StaticID。
backend事务在同queue同步完成；不加入async或新队列，桥内部重入复用原marker，外部HostExecutionContext只有最外层sync，不递归shared.sync。metadata/status有限分类不打印error detail/panic/文本。Rust session0只保字段，不以它替代本地activation/handle校验。
Package.swift增加FFIBridgeTests依赖RustHostBridgeFFI/CLingxiTrackA/HostSupport，T7记录header hash+archive hash+Rust commit用于T10 bundle。static缺符号在link/pack阻塞，不加dlsym fallback。
- [ ] **GREEN**：两RED命令及 `swift test --package-path apple/macos --filter BridgeTests`；PASS且真实FFI borrowing/copy测试通过。旧fake仍可覆盖普通process，不用默认空query实现掩盖能力缺失。
- [ ] **提交**：`git add apple/macos/Sources/RustHostBridge/{CandidateSliceSnapshot.swift,RustHostBridge.swift} apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift apple/macos/Tests/{BridgeTests,FFIBridgeTests} apple/macos/Package.swift`；`git commit -m "feat: bridge candidate slices with synchronous owned snapshots"`。

## Task 8：action、revision 与最终可见 geometry

**Files:**
- Create: `apple/macos/Sources/HostSupport/CandidateSelectionPayload.swift`。
- Create: `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`。
- Test: `apple/macos/Tests/NavigationTests/CandidateNavigationTests.swift`。
- Modify: `apple/macos/Sources/HostSupport/SemanticEvent.swift`。
- Modify: `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`。
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`。
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` 私有case防御。
- Test: `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift`。
- Modify: `apple/macos/Package.swift`；NavigationTests依赖InputController/CandidatePanelController/ClientSession。
**Interfaces:** Consumes: T5metrics/T6RowChain/T7slice与setView；Produces: Host私有 `SemanticEvent.candidateRow(delta: Int16, nowMs: UInt64)`、`.candidateSlot(slot: UInt8, nowMs: UInt64)`（不FFI编码）；`CandidateSelectionPayload: Equatable, Sendable { activation: UInt64, handleIdentity: UInt64, generation: UInt64, candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndex: UInt32 }`；`VisibleCandidateSnapshot: Equatable, Sendable { activation: UInt64, handleIdentity: UInt64, generation: UInt64, candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndices: [UInt32], highlight: UInt32 }`；两type显式同字段public init。
`CandidateNavigationResult { frame: FrameSnapshot, viewport: CandidateViewport }`（Equatable/Sendable）属T8，最终frame不是内部query/nav帧。
`CandidateNavigationCoordinator.init(bridge: RustHostBridge)`。
`func configure(availableWidth: Double, spacing: Double)`，输入变化调用invalidateLayout并重建T6RowChain；首次需先配置。
`func invalidateCandidates()` 与 `func invalidateLayout()` 分别推进本地revision且清链。
`private(set) var candidateRevision: UInt64`、`layoutRevision: UInt64`、`lastResult: CandidateNavigationResult?`；初始0/0/nil，hide清lastResult。
`func navigate(delta: Int16, snapshot: VisibleCandidateSnapshot, expanded: Bool, measure: (CandidateItem, UInt32) -> CandidateLayoutItem) throws -> CandidateNavigationResult?`。
`func reconcile(highlight: UInt32, snapshot: VisibleCandidateSnapshot, expanded: Bool, measure: (CandidateItem, UInt32) -> CandidateLayoutItem) throws -> CandidateNavigationResult?`。
均同D1队列；measure是用T5 CoreText纯值函数构造的闭包，不捕获@MainActor panel/theme/NSFont。
本task定义 `enum CandidateNavigationError: Error { case staleSnapshot, unavailableLayout, invalidSlice }`，承载协调器校验失败；C status沿T7 BridgeError传播。
T8测试next/previous取result.viewport，frame用于T9一次display接受；边界nil不等于透传。

- [ ] **RED：`testRowActionLandsAtTargetRowStart`、`testBoundaryAndStaleRowActionNeverWritesClient`、`testLegacyBindingsAndModifiersPreserved`**。
```swift
XCTAssertEqual(next.highlight, next.rows.first!.start)
XCTAssertEqual(previous.start, initial.start)
XCTAssertEqual(setViewCalls.last?.start, next.start) // 非45对齐
XCTAssertTrue(boundaryConsumed)
XCTAssertEqual(documentWriteCount, 0)
XCTAssertEqual(normalizeShiftEqual, .passthrough)
XCTAssertEqual(visible.absoluteIndices, layout.cells.map(\.absoluteIndex))
```
normalizer -/=变私有row，数字变slot0…8；竖排接缝将row恢复旧页含义不引新语义；方向/Tab仍逐项、Pg旧页、Fn/numericPad导航、Cmd/Ctrl/Option、Shift/Caps规则逐例。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter KeyEventNormalizerTests`；`... --filter CandidateNavigationTests`；预期旧movePage/绝对数字/无row协调器断言失败。
- [ ] **实现**：HostDispatch增 `candidateAction(SemanticEvent)` 私有路由，isFFIEncodable=false，RustFFIBackend.encode明确拒绝该私有case，不得编码新eventkind。协调器从query bootstrap拿total（kind6delta0 refresh不清cache），测当前W，按nextUnread推进至目标完整，再setView(start:rowStart,highlight:rowStart)。边界/已接管stale消费无状态，安全candidate-only refresh，不重放key。
mutator来源先candidateRevision++清链（含error），layout输入font/size/width/scale/方向/Wfallback变化layoutRevision++；nav仅rebase generation保链。同rev total固定，hide/client/activation/handle切换清链。未知high从已知边界前向；逐项/旧页动作产出high后reconcile到包含high的完整行首，经setView保证actualviewport可见，不使用legacy45align回盖。
Panel增加 `show(frame: FrameSnapshot, viewport: CandidateViewport, visible: VisibleCandidateSnapshot, numberMetrics: StableNumberMetrics, cursorRect: NSRect, targetScreen: NSScreen?) -> Void` 与 `var visibleSnapshot: VisibleCandidateSnapshot?`。
横排测绘使用同viewport/W，不自行重排prefix；主线程制作geometry副本供D1校验，D1不访问panel。
mouse/AX捕获当次visible生成payload；notification改payload，不再裸index，onSelect改 `(@MainActor (CandidateSelectionPayload) -> Void)?`。
`CandidatePanelSelection.payload(from userInfo: [AnyHashable: Any]?) -> CandidateSelectionPayload?` 同文件定义，删除bare absoluteIndex解析的产品选择路径。
现AX仅staticText、尚无press；本task在同文件增加私有 `@MainActor final class CandidateAccessibilityElement: NSAccessibilityElement`，持payload/onSelect，`override func accessibilityPerformPress() -> Bool` 发同payload。
键盘normalize时采同一visible快照而不是事后最新值；不假称已有AX选择闭环。
收展重算1/最多5整行且≤45，必要setView维持high可见；纯frame中high不可见不能假通过。payload产生接口 `VisibleCandidateSnapshot.payload(forSlot slot: UInt8) -> CandidateSelectionPayload?`、`payload(forAbsolute index: UInt32) -> CandidateSelectionPayload?` 属本task，只允许absoluteIndices里的项，Space用highlight取同payload。
- [ ] **GREEN**：上述两命令及 `swift test --package-path apple/macos --filter PanelGeometryTests`；PASS；无组成pass，首/尾消费，rowstart往返，跨45、oversize、展开/收起后actualIndices无漏重/high可见；私有action不能进bridge。
- [ ] **提交**：`git add apple/macos/Sources/HostSupport/{SemanticEvent.swift,CandidateSelectionPayload.swift} apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift apple/macos/Tests/{NavigationTests/CandidateNavigationTests.swift,KeyEventNormalizerTests/KeyEventNormalizerTests.swift} apple/macos/Package.swift apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`；`git commit -m "fix: navigate actual candidate rows and bind visible snapshots"`。

## Task 9：本地身份与选择不可交错事务/帧消费闭环

**Files:**
- Modify: `apple/macos/Sources/InputController/InputController.swift:175-176,215-219,235-290`。
- Modify: `apple/macos/Sources/ClientSession/ClientSession.swift`。
- Modify: `apple/macos/Sources/RustHostBridge/FrameGate.swift`。
- Test: `apple/macos/Tests/NavigationTests/CandidateSelectionTests.swift`。
- Create: `apple/macos/Tests/NavigationTests/MockTextInput.swift`。
- Reuse: `apple/macos/Tests/ClientSessionTests/MockTextInput.swift` 的IMKTextInput完整协议实现；新fake加marked/insert计数。
- 不引入第二commit gate或独立selection提交管线。
**Interfaces:** Consumes: T8 VisibleCandidateSnapshot/payload、T7 `withBackendTransaction`；Produces: InputController `@discardableResult public func selectCandidate(payload: CandidateSelectionPayload) -> Bool`（替换裸index公开入口）；`private func applyDisplay(frame: FrameSnapshot, client: (any IMKTextInput)?)` 与保留唯一 `private func apply(frame: FrameSnapshot, client: (any IMKTextInput)?)`；ClientSession `public private(set) var activationToken: UInt64` 激活每次++；FrameGate `mutating func acceptDisplay(_ frame: FrameSnapshot) -> Bool`（独立display世代记录，不重开commit闸门）。
测试注入同InputController的 `internal init!(server: IMKServer!, delegate: Any!, client: Any!, bridge: RustHostBridge?, panel: CandidatePanelController)`，生产初始化器仍现有公开override，不改变安装构造契约。
NavigationTests用唯一测试connection的临时IMKServer与MockTextInput/fake backend初始化真实控制器；不注册TIS、不安装、不切输入源。
如果IMKServer初始化受当前会话权限限制，记具体checkpoint，不用仅协调器测试宣称controller integration通过；T10受控宿主继续补齐。

- [ ] **RED：`testOldPayloadRejectedAfterLayoutOrActivationChange`、`testEveryVisibleSlotAndSpaceSelectSameGeometry`、`testSelectionQueryAndSelectAreAtomic`、`testDisplayRefreshDoesNotReplayCommit`**。
```swift
XCTAssertEqual(selectedIndices, visible.absoluteIndices.prefix(9).map { $0 })
XCTAssertEqual(spaceSelectedIndex, visible.highlight)
XCTAssertEqual(mouseSelectedIndex, axSelectedIndex)
XCTAssertEqual(trace, ["query", "select", "persist"])
XCTAssertEqual(oldPayloadCommitCount, 0)
XCTAssertEqual(navClient.markedCalls.count, 0)
XCTAssertEqual(navClient.insertCalls.count, 0)
XCTAssertEqual(finalClient.insertCalls.count, 1)
XCTAssertTrue(sameGenerationDisplayAccepted)
```
每slot有独立新fixture/activation避免前次commit改变后次输入；mouseAX旧payload经过generation/layout/candidate/activation/handle/client任一变化均拒绝，不用currentgen改写origin。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter CandidateSelectionTests`；预期裸数字0…8/Space首项/旧callback/marked text写入失败。真实接口fixture确认query count1后下一SELECT，无await或异步maintenance插入。
- [ ] **实现**：InputController安全policy先行，采client/activation/handle身份；同HostExecutionContext.sync内确认payload等于当前visible（所有revision字段及absolute存在），bridge.withBackendTransaction内query(expectedGeneration,index,1)，count==1且exactstart/gen/total合法后process(.select)，二者间不离闭包、不其他同handle调用。选择前query文本完成copy，但不apply、不gate；最终commit帧只经现FrameGate.shouldConsume一次，再唯一apply。
所有keyboard数字槽/Space、mouseAX同selectCandidate(payload:)；Space先由Swift映射highlight，Rust直接Space也T3映射highlight作一致防御，不改Engine.Space。stale/count异常消费旧选择，warningmetadata去重，refresh只candidate-only，不能replaycommit/keydown。
显示来源按普通input/nav/refresh/maintenance区分：display接受同gen新帧但不碰commit gate、不setMarkedText/insertText；普通input仍commit→marked→panel→persistHint。persistHint调用作为mutator先invalidate，失败也清链，随后显式refresh取新展示，忽略错误oldout。FrameGate保存原普通提交语义，acceptDisplay不得让陈旧帧重新通过shouldConsume。
激活token每次++、handleIdentity是本地新建序号非Rustsession0；弱client实际身份校验，hide/停用/切换清visible/rowChain使旧notification无效。Escape普通Engine事件保last_commit且FFInav0/0，新typing从0；Reset独立保既有停用顺序，不用Reset替代Esc。无额外Rustepoch/隐私/learning接口。
- [ ] **GREEN**：`swift test --package-path apple/macos --filter NavigationTests`；`... --filter BridgeTests`；`... --filter ClientSessionTests`；PASS。受控fakeclient验证导航、refresh、收展不写文档/只最终gate，stale拒绝，输入普通commit恰一次，安全input不渲染文本/不诊断/不持久化。
- [ ] **提交**：`git add apple/macos/Sources/InputController/InputController.swift apple/macos/Sources/ClientSession/ClientSession.swift apple/macos/Sources/RustHostBridge/FrameGate.swift apple/macos/Tests/NavigationTests/{CandidateSelectionTests.swift,MockTextInput.swift}`；`git commit -m "fix: close visible selection and candidate-only frame delivery"`。
T9 review额外核：origin payload全部字段原样进入校验；mouse/AX没有改取current generation的分支。
中间query/导航结果只能同步copy，最终commit frame只gate一次；同generation refresh只有展示通道。
所有selection入口均落唯一process/apply提交链，测试fakeclient与真实InputController接缝一致。

## Task 10：配套包身份、受控真实 E2E 与性能交付门

**Files:**
- Create: `apple/macos/Scripts/verify-navigation-bundle.sh`。
- Test: `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift`。
- Modify: `apple/macos/Scripts/build-input-method.sh`。
- Modify Rust harness: `core/crates/ffi/tests/navigation_perf.rs`、`core/crates/engine/tests/navigation_perf.rs`、`core/tools/experiments/candidate_navigation_perf.py`。
- Modify Swift harness: `apple/macos/Tests/NavigationPerformanceTests/NavigationPerformanceTests.swift`。
- Record: `core/tools/experiments/candidate-navigation-after.json`。
- Record: `apple/macos/Tests/NavigationPerformanceTests/after.json`（Package.swift exclude）。
- Local only: `.local/nav-e2e/`；不提交PNG/候选文本/用户路径。
- 两lane分别适配自己的after探针，不跨写。
**Interfaces:** Consumes: T1预算/同条件harness、T4 ABI-ready header+archive、T9 final管线；Produces: shell `verify-navigation-bundle.sh --bundle PATH --manifest PATH` exit0/非0，`Contents/Resources/navigation-build.json`（commit/header/archive/executable/seed/NOTICE SHA、tools/OS/build metadata，无用户路径）与功能/预算 gate verdict。

- [ ] **RED：`testOldArchiveMissingSymbolsIsRejectedBeforeReplacement`、`testManifestRejectsMismatchedHeaderOrExecutable`**。
```swift
XCTAssertNotEqual(checkOldArchive.exitCode, 0)
XCTAssertEqual(installedPackageHashAfterRejectedBuild, previousPackageHash)
XCTAssertNotEqual(checkAlteredManifest.exitCode, 0)
XCTAssertEqual(checkMatchedBundle.exitCode, 0)
```
用临时scratch archive/假bundle测试check，不替换真实installed；旧staticlib缺两个符号应链接或打包检查失败，不启动后才发现，不回退45路径。
- [ ] **运行 RED**：`swift test --package-path apple/macos --filter BundleCompatibilityTests`；预期旧脚本无symbol/identity门；新脚本缺失本轮可作RED，随后必须增加行为性tamper负例。
- [ ] **实现**：build-input-method.sh在任何--install替换前校验新archive符号、头/库/源码commit一致，生成带SHA manifest，Swift可执行必须真实链接；`--no-build`也验证manifest不能复用未知旧binary。保现bundle/layout/TIS/签名/seed许可检查，不强塞dlsym，不动旧可用L1包，失败metadata error并非panic。
脚本 `verify` 检查新两符号（archive/build阶段）、manifest中header/库/可执行hash与codesign；不会把仅进程launch当候选正确。允许安装之前人工确认新bundle、路径、输入源操作，未获权限/签名/seed依赖即具体blocking checkpoint，不能宣称自动完成。
- [ ] **GREEN / 全分支门**：
```bash
(cd core && "$G" cargo fmt --all --check)
(cd core && "$G" cargo clippy --all-targets --all-features -- -D warnings)
(cd core && "$G" cargo test --workspace)
(cd core && "$G" cargo llvm-cov --workspace --fail-under-lines 80)
(cd core && "$G" cargo build -p ffi --release)
swift test --package-path apple/macos
bash apple/macos/Scripts/build-input-method.sh --dist .local/nav-e2e/dist
bash apple/macos/Scripts/verify-navigation-bundle.sh --bundle .local/nav-e2e/dist/Lingxi.app --manifest .local/nav-e2e/dist/Lingxi.app/Contents/Resources/navigation-build.json
```
cbindgen重新生成后diff0、旧ABI保持，Cargo全部串行4GiB、Swift6严格并发PASS；审查旧45align/tail fallback/有限Frame比较/局部编号列/裸index通知/Space首项/导航marked写入均已删或严格隔离legacycaller，没有第二publisher。将每组RED/GREEN名称/命令/结果/commit保存在所属lane metadata报告。
- [ ] **after 复跑**：原T1命令加phase after和冻结budget，不重测改阈值；Rust/Swift分别输出同负载JSON，runner `--phase after --rust-report .local/nav-perf/rust.json --swift-report .local/nav-perf/swift.json --budget core/tools/experiments/candidate-navigation-budget.json` 返回0才过性能门。分别报告warm/coldquery、setView/nav、首次/维护后rebuild、unknown-prefix、收展、cache/slice/RowChain retained峰值/RSS；Engine p99≤5ms、同节奏端到端≤10ms且warm不退化/cold-prefix-memory不超冻结值。真实E2E测得节奏的输入周期另验，不将10ms当通用UI指标。
- [ ] **人工控制 E2E**：新指纹bundle确认运行binary hash与新manifest匹配后，仅TextEdit/Terminal/Xcode/浏览器各自创建新scratch文档输入原创短键序列；拍仅面板几何metadata/受控区域。每app检验=/−实际rowstart、边界消费、Esc后0/0重输、]/[收展、Shift+=交还、箭头/Tab/Pg旧绑定、全部可见1…9/Space/mouse/AX选同项、切client/hide旧payload零提交、安全输入用fakepolicy不真密码。无权限/AX/安装权、IME框架应用拒绝测试时记具体人工待办，不launch即PASS。
`]` 回归验证新包收展，用户原报告复现/installed未知仍单列pending，不能以回归通过代替根因证明；SCIM本次基线/完整nativeB/D独立开放，不拖本子也不伪称通过。E2E任何本子必需case/预算失败ship-blocked，报告父，不能搬线程/AI或篡改spec。
- [ ] **提交与交付**：两lane分别 `git add` 本task Files列明的自己harness/report/script/test，`git commit -m "test: verify navigation bundle identity and delivery gates"`；整branch reviewer由父指定Agent，父核 staged tree/clean commit和功能/E2E/预算证据，用户确认交付门后才 `git merge --ff-only <integration-branch>`。不提交.local，不提前合main。

## 计划自审与执行移交

- Spec覆盖：§1/§2→T1/T2/T10（范围/证据等级/未知安装与]）；§3→T4/T7/T10；§4→T3/T8/T9；§5→T6/T8；§6→T5；§7→T2/T4/T8/T9；§8→T3/T8/T9/T10；§9→T1/T4/T5/T6/T9/T10；§10→Global Constraints/依赖图/T10。
- ReviewFocus归属：R1 T3、R2 T6、R3 T5、R4 T9、R5 T8/T9，均有明确测试名与断言；同值导航不++、失败borrow终止、sameGen显示刷新在T4/T7/T9，不遗漏。
- 类型/所有权：T2定义Select(u32)→T3消费；T4定义C types→T7拥有DTO；T5metrics→T6测量item；T6viewport/T7snapshot→T8可见payload→T9事务；新函数均由本task Interfaces/实现步骤定义，未定义类型不得在实施中凭空替换。
- 状态与比例：这是任务/签名/测试断言计划，不是产品body；本次未执行RED/GREEN、baseline、GUI或header生成。
- baseline数字尚未知是T1前置门，不填写伪数值；无法冻结明确阻塞T2以后性能改动。
- T1 baseline由Agent先完成；预算冻结前只允许测量harness，不启动两lane产品优化。
- T2–T4 Rust lane每task各自RED/GREEN/review/commit，T5–T6 Swift lane同样；两lane共享Cargo锁而不是各自锁。
- T4 ready后父在临时integration branch接入该commit供T7构建；Rust agent不修改apple，Swift agent不复制手写Rust头。
- T7 DTO/真后端先于T8/T9动作消费；测试fake也实现新接口，不静默默认成功。
- T10 wholebranch reviewer只据真实commit与证据，不用agent总结替代检查。
- 文档作者交付时只两份授权文档修改；plan新增、spec只状态同步，baseline/日期和已批设计均保留。
- 阻塞分类：当前文档无已发现不可调和设计矛盾；未来seed/guard内存/构建权限/AX/受控安装/预算冻结是需实证满足的checkpoint，非本稿宣称已满足。原]根因、SCIM与完整native矩阵不借本次关闭。
- 执行方法保留用户指定：父编排验收，Agent实现/大量读取/测试，Swift/Rust disjoint双线；先请用户审阅确认本书面计划，未批准不实施。本次文档作者不stage/commit，由父读计划自审后再定点修正或提交。
