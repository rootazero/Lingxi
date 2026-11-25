# Statistics Wiring Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 macOS「设置 → 统计」按需显示可靠的实时或已保存数据，恢复独立 CEFR 资源连线，不增加普通输入开销。

**Architecture:** 沿用现有 Rust 统计存储、C ABI 和 Swift bridge。两条写入线各自持有隔离 worktree：线 1 改 macOS 桥与设置生命周期，线 2 改 Rust 查询与开发词库分发；在 `statistics-wiring` 集成后链接和验证。

**Tech Stack:** Rust workspace、cbindgen、SwiftPM/AppKit/XCTest、Python unittest。

**Spec:** [2026-11-24-statistics-wiring-design.md](../specs/2026-11-24-statistics-wiring-design.md)

## Global Constraints

- 普通按键不新增锁、I/O、定时器、后台线程、候选排序或全表扫描。保留真实上屏和实际展示候选的统计定义、隐私禁用、计数合并和持久化格式。
- 旧 ABI 结构布局与入口语义保留；新查询不 flush、不创建宿主、不重置输入日期、不混合实时与历史。
- 任何实现、编译和写入只在新建 worktree 中；不切换、不写、不合回 `main`，不发布或安装。测试只用合成数据和已公开词表。
- 契约与整合由 GPT Sol/Kimi 3.1 Pro；机械改动和回归测试优先 GPT Luna/MiniMax Flash/DeepSeek Flash。真实网络/限流立即报告并换可用模型；低成本模型最多三次不解决即升级，疑难完成后降回匹配档。Opus 只用于低档无法解决的核心架构难点。
- 线 2 每次启动 Cargo 前打印可用内存；Linux 读 `/proc/meminfo` 的 `MemAvailable`；macOS 以 `vm_stat` 页大小乘 `free + speculative + inactive` 与 `memory_pressure -Q` 给出的可用比例换算值较小者作为估计。低于 4 GiB 或无法取得可靠采样时等待并重新检查，不启动 Cargo；`cbindgen --crate ffi` 也用同一门槛。父会话运行最终 Cargo 批次时同样执行此门槛。不并发运行多个大构建。

## Review Focus

1. 旧宿主在日界后仍保有前日输入缓存：查询以请求日汇总，后续上屏不被查询改日。→ Rust ABI 测试。
2. 只损坏一份或并发附加半行：完整栏目可用，尾行不计，原文件不变。→ Rust 存储测试。
3. 快速切换栏目或关闭重开：隐藏时不读取，晚到任务不盖掉新页面。→ macOS 导航测试。
4. 活动宿主仅一栏可信：保留这栏实时值，不跨来源拼接。→ macOS 导航测试。
5. 已安装发行无等级或磁盘旁有未登记同名词表：总体保留，等级提示缺失。→ Swift 资源选择测试；开发发行测试断言真实 NOTICE 依赖。

## 并行顺序和文件边界

| 交付 | 独占写入路径 | 编译与整合 |
| --- | --- | --- |
| 线 2 · 任务 1 | `core/crates/statistics/src/{types,storage,levels,lib}.rs`、`core/crates/ffi/src/{host,abi}.rs`、`core/crates/ffi/src/host/tests/statistics_tests.rs`、`core/crates/ffi/cbindgen.toml`、`core/crates/ffi/include/lingxi_track_a.h` | Rust 回归合成一次；先集成此提交，Swift 才链接 |
| 线 1 · 任务 2 | `apple/macos/Sources/{RustHostBridge,RustHostBridgeFFI,InputController}/` 中下列文件及其 Swift 测试 | 根据冻结契约与线 2 同时实现，不在缺新版头/库时反复编译；集成后跑测试 |
| 线 2 · 任务 3 | `distribution/dev_local_channel.py`、`distribution/test_release.py` | 与 Swift 构建互不抢资源；任务 1 集成后继续即可，不更改 Rust 契约 |

由父会话检查每个交付的文件边界、测试、提交树；子线不自行合并。线 2 的任务 1 提交先进入隔离集成分支 `statistics-wiring`，再接线 1，以及线 2 的任务 3。不要把这个集成分支当成 Git `main`。发现实现必须改冻结契约，先通知父会话协调两条线，不分别发明接口。

### Task 1: Rust 只读查询和一次扫描的 CEFR 汇总（线 2）

**Interfaces:**

```rust
pub struct StatisticsAvailability { pub usage: bool, pub vocabulary: bool }
impl StatisticsStore {
    pub fn open_read_only(directory: &Path, levels: Option<&Path>) -> Self;
    pub fn snapshot_availability(&self) -> StatisticsAvailability;
}
// Existing LxStatisticsSummary (v1) remains unchanged; bits are only in sections_out.
pub const LX_STATISTICS_SECTION_USAGE: u32 = 1;
pub const LX_STATISTICS_SECTION_VOCABULARY: u32 = 2;
pub unsafe extern "C" fn lx_host_statistics_at(host: *mut LxHost, day: u32,
    out: *mut LxStatisticsSummary, sections_out: *mut u32) -> LxStatus;
pub unsafe extern "C" fn lx_statistics_read_saved(learn_dir: LxBytes, levels_path: LxBytes,
    day: u32, out: *mut LxStatisticsSummary, sections_out: *mut u32) -> LxStatus;
```

- [ ] **回归用例：** 在 `core/crates/statistics/src/storage.rs` 写 `read_only_missing_directory_does_not_create_it`（两个栏位可信、累计零、目录仍不存在）；`read_only_partial_and_unterminated_log`（usage 写入 `20261123\t4\t1\t0\t1\n20261124\t9\t1\t0\t1`，vocabulary 路径建为目录：仅 usage 可信且累计汉字为 4；只读前后文件字节与目录条目相同）；`live_and_saved_parsers_keep_complete_rows_after_corrupt_rows`（跳过完整坏行，使用最后一份完整词汇快照，结果一致）。在 `core/crates/statistics/src/levels.rs` 验证 `A1 alpha`、`A1 apple`、`C2 alpha` 去重后 A1 总数为 2；只有 `alpha` 曝光三次时 `seen=familiar=1`，零接触的 B2 仍显示参考词量；表外词只计英语总览。
- [ ] **ABI 用例：** 在 `core/crates/ffi/src/host/tests/statistics_tests.rs` 写 `statistics_at_reads_cold_and_unsaved_without_changing_input_day`（冷宿主按显式日期读取已有日志；以 `20261122` 录入，再以 `20261123` 查询，今日为 0；随后不设日期再录入时仍计入 22 日；历史不含未落盘值），`saved_statistics_reports_sections_and_rejects_invalid_arguments`（一份错误仅返回另一栏 bit；无资源不阻断累计；空 learn path、空 out/mask、无效日期 `20260230`、错误 size/version 均 `InvalidArgument`）。沿用现有 fixture 的临时目录与严格 ABI 测试布局。
- [ ] **RED：** 经内存门槛执行下文 Rust 单元命令，预期新接口未定义或新增断言失败；不要把筛选到 0 测试当红灯。
- [ ] **存储与汇总：** 共享行读取器与解析逻辑，读至换行后解析，略过坏行；`NotFound` 表示缺日志，非 `NotFound` 的读错只取消该栏可信状态。只读实例不设置可写目录；活宿主在已有初始化时记录两栏是否完整，内存回退宿主/无法初始化的目录不宣称历史完整。数据读错不改变现有记录和写盘生命周期。`LevelTable` 解析去重后预计算总数；`StatisticsStore::summary` 一次扫词汇，累加词汇总览与匹配等级。只在查询使用可用状态，不加按键分支。除已经存在的统计文件，不探测其它学习文件。
- [ ] **ABI：** 复用 `read_optional_path`、`statistics_windows`、`ffi_guard` 及唯一 packer，新入口先验证公历日期与 out 头和指针；旧入口仍按 `statistics_day` 及原可用标志返回。在新入口中 `available = mask != 0`，未可信栏值清零，CEFR `levels_available` 只在词汇可信且有效词表时置位（不得泄露半读计数）。仅新历史入口接收调用方解析好的可选等级路径。生成 Track A 头，不手写生成文件；核对新增两个符号、两个常量，旧 layout 不变。
- [ ] **GREEN/提交：** 经内存门槛运行 `cargo test -p statistics -p ffi --lib`，确保新增及旧统计 ABI 测试通过；`cargo fmt --all --check`。在仓库根运行 `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h`（同样过内存门槛）。仅提交任务 1 的路径：`fix(statistics): expose reliable live and saved snapshots`。

### Task 2: Swift 查询桥及设置页刷新（线 1）

**Consumes:** 任务 1 的新入口、标志和 v1 结构。**Produces:**

```swift
// HostBackend and RustHostBridge (existing statistics() stays for callers/tests)
func statistics(on day: UInt32) throws -> StatisticsSnapshot
// RustFFIBackend: does not create a backend instance
public static func savedStatistics(learnDirectory: URL, levelsURL: URL?, on day: UInt32) throws -> StatisticsSnapshot
// StatisticsSnapshot: existing init remains a convenience for both sections
public init(usageAvailable: Bool, vocabularyAvailable: Bool, levelsAvailable: Bool,
            usage: UsageSummary = UsageSummary(), vocabulary: VocabularySummary = VocabularySummary())
```

- [ ] **回归用例：** 在 `apple/macos/Tests/NavigationTests/StatisticsPageViewTests.swift` 和该 target 的 Preferences 导航用例加测试，使用可注入的实时/历史查询、日期及目录，不接生产用户文件。`testStatisticsQueriesOnlyWhenShownAndRefreshesAfterLeavingOrClosing`（构建/非统计页为 0 次；进入、切回、重开各增 1）；`testLateHistoricalResultCannotReplaceNewerLiveSnapshot`（暂停旧任务，重进获得实时 42，旧任务结束后仍 42）；`testPartialLiveStatisticsDoesNotReadHistory`（单栏可用就不取历史，不渲染另一栏伪零）；`testStatisticsShowsSavedOnlyAndSmallHanCountWithoutBookEstimate`（历史 123 汉字、仅已保存文案、无 500 字/本折算）；`testSavedStatisticsIgnoresUnregisteredLevelTable`（临时配置根的未登记同名等级文件不成为兜底输入）；同 fixture 改为已安装清单登记且有效时可选中等级文件，对照确认没有活动宿主仍能显示总体和有效 CEFR。 在 `apple/macos/Tests/FFIBridgeTests/StatisticsFFITests.swift` 覆盖两接口在同一日志 fixture 的 Swift 解码、`usageAvailable`/`vocabularyAvailable` 部分状态。在 `apple/macos/Tests/TrackBTests/StatisticsIntegrationTests.swift` 覆盖 setter 失败同日重试、宿主替换时缓存失效。RED 在新库到位后验证；若先编译需要新版头，等待集成，不建假 ABI。
- [ ] **桥：** `apple/macos/Sources/RustHostBridge/{RustHostBridge,StatisticsSnapshot}.swift` 增加日期化查询和可信栏位；旧构造器向新构造器传相同的两个 bool，`available` 表示任一可信。`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` 复用 Lx 出参初始化和解码；查询走已有串行桥；历史入口只接收配置 learn 目录和已选等级 `URL`，不创建第二宿主。`apple/macos/Sources/InputController/InputController.swift` 只在 setter 成功后缓存统计日期；在现有宿主 reload/recreate 边界清缓存，不增加独立的时钟查询。
- [ ] **页面：** `apple/macos/Sources/InputController/PreferencesWindowController.swift` 用单一持久统计容器替换 `:1213-1217` 一次性渲染。接入选中、实际显示与关闭注入刷新，去重 sidebar delegate 与程序化 `select` 的双调用；可见转换或重开刷新一次，在离开/关闭时取消并失效旧结果。显示时从当前 bridge 以 `StatisticsDate.now().today` 取实时；有任一栏可信就不取历史。没有可用实时值时，在系统按需任务中以 `DictionaryInstallation(root:…).hostResources()` 选等级并读取历史。把现有 `learningDataStatus` 目录统计移到同一次按需任务，不再在设置窗口初始化时扫盘。进入按需任务前提取配置根 `URL` 和日期，不跨 actor 持有 AppKit 视图、活动宿主或配置 store；等级选取失败按无等级继续读取历史。在 MainActor 上校验刷新身份再渲染。保留正常 AppKit 展示路径，测试直接注入完成顺序，不靠 sleep。
- [ ] **渲染：** `apple/macos/Sources/InputController/StatisticsPageView.swift` 保留原栏目与可访问性标识；显示「正在读取统计…」「尚未记录」「仅含已保存数据」或栏目不可用，不用全 0 代替失败。CEFR 缺失独立提示。累计总览直接显示汉字数，书籍参考选不大于累计的最大值（《道德经》约 5,000 字、《论语》约 16,000 字，仅 UI 参考）；不足 5,000 字不折算。
- [ ] **交付/提交：** 用 `git diff --check` 检查且只提交线 1 路径：`fix(macos): refresh statistics from live or read-only data`；注明编译依赖任务 1。集成后的 Swift 命令见任务 4，若失败由线 1 修复，不以未编译视为验收通过。

### Task 3: 开发词库发行接入等级和许可（线 2）

**Interface:** 保留 `make_release(repo: Path, root: Path, release_id: str, base_url: str) -> dict`；`official-levels` 为 `levels`，`levels-notice` 为 `license`。

- [ ] **RED：** 在 `distribution/test_release.py` 增加 `test_dev_release_includes_levels_with_source_notice`，用合成 `core/data/out` 和 `core/data/levels` fixture；生成后验证 `official-levels` 在默认资源集，依赖 `levels-notice`，二者发出的字节、长度和 SHA-256 与原文件匹配。运行 `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s distribution -p test_release.py`，预期缺 `official-levels`。
- [ ] **接线：** `distribution/dev_local_channel.py` 复用现有清单构建、摘要和拷贝流程。`levels-en.tsv` 与 `NOTICE-levels-en.txt` 从 `core/data/levels/` 复制；仅开发 manifest 声明 CEFR 词表、添加至默认资源，许可字段指向原 NOTICE（CEFR-J/Octanove），不声明全局必需的新客户端 capability。保持旧发行可选，不把资源放入 App bundle，不改生产清单。
- [ ] **GREEN/提交：** `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s distribution -p 'test_*.py'`；记录真实运行与 skip，`git diff --check` 后只提交两个 distribution 路径：`fix(distribution): include CEFR levels in development releases`。

### Task 4: 隔离集成、验证、独立复审（父会话）

- [ ] **集成：** 在 `/Volumes/TBU/Workspace/Lingxi-statistics` 验证当前分支为 `statistics-wiring`，核验子提交的范围和测试报告。先引入任务 1，随后接入任务 2、3。不要改 `main`、推送或删除任何 worktree。合并修复留在隔离分支。
- [ ] **一次 Rust 批次：** 在仓库根依次 `cargo fmt --all --check`、`cargo test --workspace -- --test-threads=1`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo build --release -p ffi`，每条先过内存门槛，不并行起大构建。若离线词库测试需要真实只读 fixture，只将必要 fixture 复制到隔离 worktree 的 ignored 路径，并记录，禁止改主工作区；如测试受环境阻塞，分别记录具体失败与未验证部分。
- [ ] **一次 Swift 批次：** `nm -gU core/target/release/libffi.a` 确认新两个符号。`export LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a"`；`swift test --package-path apple/macos --filter 'Statistics|Preferences'`，然后 `swift test --package-path apple/macos --skip-build` 复用同一次编译；不得用主工作区旧 FFI archive。检查实有统计测试执行，回报通过数/失败数与跳过数；实体 GUI 未走就明确只做了 AppKit 导航测试。另确认测试不会注入真实用户统计。
- [ ] **独立复审：** GPT Sol 或 Kimi 3.1 Pro 检查整个隔离分支 diff：ABI 兼容、loader 遇到缺失/损坏/部分写入的行为、隐私/串行队列、真实页面刷新、CEFR 来源和普通按键/persist 无新工作。对实质问题修复并重跑相应门禁；没有正式性能采集不报 P95 达标。
- [ ] **确认提交：** `git diff --check b58de231..HEAD`、`git status --short --branch`、`git log --oneline b58de231..HEAD`；确认 `main` 指针保持本任务开始时的值（仅读 ref）。向用户报告孤立分支和提交、验证结果、尚未覆盖的实机或发行验证；无发布、安装或推送。
