# 辅助码词库与按需下载 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用户可在设置页下载并单选辅助码表，首次安装只自动下载必需词库，辅助码链路的已知缺陷全部修复。

**Architecture:** 码表由脚本从固定版本的万象源表生成，沿用现有文本格式和不可变发布清单。各平台按“必需 + 想要 + 依赖”计算应安装集合，并共用一组 JSON 样例约束结果。引擎只改词语取码匹配，FFI 只改五笔缺席时的处理，两者的结构和签名都不变。

**Tech Stack:** Rust（core、Windows）、Swift（macOS、iOS）、Kotlin 与 C JNI（Android）、C++20（fcitx5）、TypeScript（nsh）、Python 3 标准库。

**Spec:** `docs/superpowers/specs/2026-12-22-auxiliary-code-tables-design.md`

## Global Constraints

- 所有改动只在 `.worktrees/aux-code-tables` 的 `feat/aux-code-tables` 分支进行，不推送、不发布。
- 不改 L1 排序、L2、L3、L4，不升级码表格式，不新增第三方依赖。
- 键盘输入路径不得联网，也不得读取码表文件。
- 选中的码表缺失或损坏时，不得换成另一张表；普通拼音照常，回车仍上屏原始拼音。
- 只有 `builtin-strokes`、`wanxiang`、`moqi` 可进入官方发布。其余七套只能本地生成，`source_kind=user_import`，ID 加 `local-` 前缀，不得进入仓库或测试夹具。
- 必需集合：`default_resource_ids` 及全部依赖，加上清单中全部 `metadata` 与 `license`。
- 写入顺序：资源文件、校验记录、想要列表。删除时顺序相反。
- 渠道地址要求 HTTPS，仅本机回环地址可用 HTTP。客户端不内置令牌。
- 每项缺陷先提交能失败的测试输出，再修复。未在目标平台运行的测试不得写成“通过”。

## Review Focus

- 旧版本升级且没有 `optional-resources.json`：已装的五笔、扩展和码表仍然可用（Task 5）。
- `optional-resources.json` 损坏：按已安装内容重建，不让基础词库失效（Task 5）。
- 下载可选表时正处于拼音组合中：组合和候选不变，切换后旧辅助段失效（Task 7）。
- 两次快速点击“下载”，或下载时触发自动更新：只执行一个操作，不留下半套文件（Task 6）。
- 用户导入的表与官方表同 ID：两张表都能显示，选择不串表（Task 7）。

## 写计划时核实到的补充决定

这些细节设计文档未写明，由计划确定：

1. **拆段规则要严格匹配。** 每段须整体匹配 `[^a-z]*[a-z]{2}`，否则计入报告。若只取末尾两位字母，虎码会得到 43,171 条，其中 13 条是错误数据；严格规则得到 43,158 条，与设计一致。
2. **笔画元数据要瘦身。** 现有 `aux-strokes-manifest.json` 含逐字来源，不适合列入首次下载。打包时另外输出只含展示和校验字段的 `aux-strokes-metadata.json`，发布使用后者。发布工具限制每份元数据不超过 64 KiB。
3. **发布新规则只在构建和推广时检查。** `verify_release` 继续接受旧版本，否则已发布版本和 `synthetic-v1/v2` 会失效。新规则使用新夹具 `synthetic-v3`。
4. **合并两个 Apple 码表库。** `AuxiliaryTableLibrary.swift`（447 行）与 `IOSAuxiliaryTableLibrary.swift`（392 行）职责相同，合并到 `LingxiDictionaryStorage`，后续修复只写一次。
5. **被新版本移除的表仍留在想要列表。** 计算时与当前清单取交集，这样回退后可以恢复。

## File Structure

| 文件 | 职责 |
| --- | --- |
| Create `core/tools/auxiliary/build_wanxiang.py`、`test_build_wanxiang.py` | 源表转换、授权登记、发布与本地两种输出 |
| Modify `core/tools/auxiliary/package_strokes.py`、`verify_manifest.py` | 瘦身元数据；停止要求 `compatibility` |
| Create `core/assets/licenses/moqi/` | 墨奇上游 MIT 文本与来源说明 |
| Create `distribution/fixtures/resource-scope/cases.json`、`distribution/fixtures/synthetic-v3/` | 各平台共用的集合样例与新发布夹具 |
| Modify `distribution/release.py`、`distribution/dev_local_channel.py` | 发布门禁与本地渠道 |
| Modify `core/crates/engine/src/auxiliary/index.rs`、`core/crates/ffi/src/host.rs` | 多码匹配；五笔缺席 |
| Create `apple/shared/Sources/LingxiDictionaryStorage/DictionaryResourceScope.swift` | 集合计算与想要列表读写 |
| Create `apple/shared/Sources/LingxiDictionaryStorage/AuxiliaryTableLibrary.swift` | 合并后的码表库 |
| Create `platform-only/windows/src/resource_scope.rs` | Windows 集合计算与想要列表 |
| Create `platform-only/android/app/src/main/java/dev/lingxi/android/ResourceScope.kt` | Android 集合计算与想要列表 |
| Create `platform-only/linux/fcitx5/src/auxiliary.h` | 扫描并校验手动放入的码表 |

---

### Task 1: 码表生成器

**Files:**
- Create: `core/tools/auxiliary/build_wanxiang.py`, `core/tools/auxiliary/test_build_wanxiang.py`, `core/assets/licenses/moqi/{LICENSE,SOURCE.md}`
- Modify: `core/tools/auxiliary/{package_strokes.py,verify_manifest.py,auxiliary-table-manifest.schema.json,README.md}`, `core/Makefile`, `.github/workflows/ci.yml`

**Interfaces:**
- Produces: `parse_cell(cell: str) -> tuple[set[str], list[str]]`（合法码、无效段）；`build(source: Path, output: Path, mode: Literal["release", "local"]) -> dict`（报告）；`SCHEMES`（下表）。
- Produces（release）：`core/data/out/auxiliary/<id>.tsv`、`<id>-metadata.json`、`NOTICE-<id>.txt`。
- Produces（local）：`<output>/local-<id>/{table.tsv,manifest.json}`。
- 命令：`build_wanxiang.py --source CSV --output DIR --mode release|local`。

| 列 | id | 记录数 | 无效段 | 状态 | TSV SHA-256 |
| --- | --- | ---: | ---: | --- | --- |
| 万象 | `wanxiang` | 46206 | 0 | 可发布 | `9bfa52ef0bc70dfa6a9cde38a2bead1a857a9f34e25cdd4887b41285c6dfb733` |
| 墨奇 | `moqi` | 46102 | 0 | 可发布 | `e05537513edb370f52df6dd63703a5a0d3139dd845209082bdb0e3e9110ce454` |
| 野鹤 | `yehe` | 46554 | 4 | 待授权 | `84c98a5ea99617f6130923d942411e4303e836723cc24e4e477de6c3a146d470` |
| 自然码 | `ziranma` | 55965 | 1 | 待授权 | `c1ba4d3652309078b7332e13a00611cee832d433aecc411690e2c75edc8ebbe2` |
| 虎码首末 | `tiger` | 43158 | 13 | 待授权 | `df848c8a666cff213479890d1cf5ffcf6faf8db4081ba7a53cf9d39cfa8cdc47` |
| 五笔前2 | `wubi-prefix2` | 40815 | 0 | 待授权 | `7c31237b98c48c1a7eb963123948583e9b09b30479de64d3c45c5a8cb5f44906` |
| 汉心码 | `hanxin` | 8329 | 0 | 待授权 | `331b2ecf029b3f9a3196027233d5e01a98827c59c0309c97df1c0adba8570cf6` |
| 首右 | `shouyou` | 20888 | 2 | 待授权 | `0146c3057a40153c92bd89374f56953d18a8934d40fa93d22bf849938327a082` |
| 首右Plus | `shouyou-plus` | 8070 | 0 | 待授权 | `949703da7e0d1f7113f8a3d4b2d06937dbaa5decb9397f3ac1eff2f3276657d6` |

摘要对应的字节：按 `(文字, 码)` 码点排序，每行 `文字\t码\n`，UTF-8，无表头。

- [ ] **Step 1: 写失败测试**

```python
def test_parse_cell_is_strict(self):
    self.assertEqual(parse_cell("甲乙 qa｜丙丁wb|ec"), ({"qa", "wb", "ec"}, []))
    self.assertEqual(parse_cell("丙 xyz"), (set(), ["丙 xyz"]))
    self.assertEqual(parse_cell("丁戊 q;xyzw"), (set(), ["丁戊 q;xyzw"]))

def test_wrong_source_digest_is_rejected(self): ...      # ValueError，且输出目录未创建
def test_release_mode_emits_only_cleared_schemes(self): ...  # 恰为 {"wanxiang", "moqi"}
def test_local_mode_marks_user_imports(self): ...        # 九套，ID 均以 local- 开头，source_kind == "user_import"
def test_unregistered_invalid_segment_fails(self): ...   # 无效段数与登记不符时 ValueError
def test_real_source_matches_pinned_tables(self): ...    # LINGXI_WANXIANG_CSV 未设置则 skip；逐表核对上表三列
```

单元测试用临时 CSV，并替换登记的摘要和数量，不提交待授权数据。

- [ ] **Step 2: 确认失败**

Run: `cd core/tools/auxiliary && python3 -m unittest -v test_build_wanxiang`
Expected: FAIL，`No module named 'build_wanxiang'`

- [ ] **Step 3: 实现生成器**

源文件摘要固定为 `7c53eb354fc1fc4fb7a7b87a9aea0c6204346234ed70bb36375957f80c8c7131`。元数据字段与 `verify_manifest.REQUIRED_FIELDS` 一致，但不含 `compatibility`；`word_rule` 为 `first_last`。写到临时目录，全部校验后再改名到目标目录。墨奇许可证从上游仓库原文复制，`SOURCE.md` 记录仓库和提交号。

- [ ] **Step 4: 调整现有元数据工具**

`verify_manifest.py` 从 `REQUIRED_FIELDS` 移除 `compatibility`，遇到旧字段时忽略。`package_strokes.py` 新增 `aux-strokes-metadata.json`，只含 `REQUIRED_FIELDS` 和 `source_urls`；审计用的完整清单保持不变。测试断言它小于 64 KiB，且不含 `characters` 与 `regional_differences`。

- [ ] **Step 5: 接入 Makefile 与 CI**

新增 `make auxiliary-wanxiang WANXIANG_CSV=... AUX_MODE=release|local`。在 `dictionary-contract` 任务中新增步骤，在 `core/tools/auxiliary` 运行 `python3 -m unittest -v`。

- [ ] **Step 6: 用真实源表验证**

Run: `cd core/tools/auxiliary && LINGXI_WANXIANG_CSV=/Volumes/TBU4/Github/rime-wanxiang/custom/aux_code.csv python3 -m unittest -v`
Expected: 全部 PASS，`test_real_source_matches_pinned_tables` 未被跳过。随后以 release 模式生成到 `core/data/out/auxiliary/`，确认 `git status` 不出现产物。

- [ ] **Step 7: Commit** `feat(auxiliary): 从固定版本的万象源表生成码表`

### Task 2: 性能基线与多码词语匹配

**Files:**
- Modify: `core/crates/engine/src/auxiliary/index.rs`, `core/crates/engine/tests/{auxiliary.rs,auxiliary_latency.rs}`
- Create: `docs/reviews/2026-12-22-auxiliary-performance.md`

**Interfaces:**
- Consumes: Task 1 的 `core/data/out/auxiliary/{wanxiang,moqi}.tsv`。
- Produces: `AuxiliaryIndex` 的公开签名不变。

- [ ] **Step 1: 扩展延迟测试**

`auxiliary_latency.rs` 从 `LINGXI_AUX_TABLE`（绝对路径）和 `LINGXI_AUX_RULE`（`first_last` 或 `stroke`）读取码表；未设置时保持现状。另外输出解析耗时 `aux_parse`、单次 `any_code_starts_with` 耗时 `aux_lookup`（每个样本循环 1000 次后取均值），以及不启用辅助码时的 `l1_disabled`。

- [ ] **Step 2: 记录修改前基线**

Run: `LINGXI_L1_RESOURCES=/Volumes/TBU/Workspace/Lingxi/core/data/out LINGXI_AUX_TABLE=$PWD/core/data/out/auxiliary/moqi.tsv LINGXI_AUX_RULE=first_last cargo test -p engine --release --test auxiliary_latency -- --ignored --nocapture`

运行三次，把 P50、P95、P99、机器型号和提交号写入性能文档。最大的可发布表是万象，用它再跑一次解析耗时，并用 `/usr/bin/time -l` 记录内存。

- [ ] **Step 3: 写失败测试**

```rust
#[test]
fn first_last_matches_every_code_of_the_first_and_last_character() {
    let index = AuxiliaryIndex::parse("甲\tab\n甲\tcd\n乙\tef\n乙\tgh\n", AuxiliaryWordRule::FirstLast).unwrap();
    for code in ["ae", "ag", "ce", "cg"] {
        assert!(index.any_code_starts_with("甲乙", code.as_bytes()));
        assert_eq!(index.matching_code("甲乙", code.as_bytes()).as_deref(), Some(code));
    }
    assert!(index.any_code_starts_with("甲乙", b"c"));
    assert_eq!(index.matching_code("甲乙", b"c").as_deref(), Some("ce"));
    assert_eq!(index.first_code("甲乙").as_deref(), Some("ae"));
    assert!(!index.any_code_starts_with("甲乙", b"ax"));
    assert!(!index.any_code_starts_with("甲乙", b"aea"));
    assert!(!index.any_code_starts_with("甲丙乙", b"ae")); // 中间字缺码仍不派生
}

#[test]
fn stroke_rule_keeps_using_the_canonical_first_code() { /* 同一张表用 Stroke：只匹配 "ae" */ }
```

Run: `cargo test -p engine --test auxiliary`
Expected: 新的 `first_last` 测试 FAIL（`ag` 不匹配），其余 PASS。

- [ ] **Step 4: 实现**

`FirstLast` 单独走 `fn first_last_match(&self, text: &str, prefix: &[u8]) -> Option<[u8; 2]>`：前缀超过两位即返回 `None`；确认每个字都是有码汉字；首字、末字各取首位字母满足前缀的最小码。码已排序，直接顺序查找，不分配内存、不生成组合。显式词条仍优先。

- [ ] **Step 5: 验证**

Run: `cargo test -p engine && cargo clippy -p engine --all-targets -- -D warnings`
Expected: PASS。重跑 Step 2，`auxiliary_handle` 与 `aux_lookup` 的 P95 增幅不超过 5%。若解析 P95 超过 50 ms，在文档中记录并向用户提出预编译方案，本计划不实现。

- [ ] **Step 6: Commit** `fix(auxiliary): 首末规则匹配多码汉字的任一码`

### Task 3: 未下载五笔时仍可创建会话

**Files:**
- Modify: `core/crates/ffi/src/host.rs:1034-1061`, `core/crates/ffi/tests/versioned.rs`

**Interfaces:**
- Produces: 清单含五笔但宿主未传入五笔资源时，`lx_host_create*` 与 reload 返回 `Ok`，`lx_host_wubi86_ready` 得到 0，`lx_host_set_scheme(host, 9)` 返回 `NotFound`。

- [ ] **Step 1: 写失败测试**

```rust
#[test] fn undownloaded_wubi_leaves_pinyin_usable()
// 清单含 wubi86；无文件、无校验记录、无 sidecar。创建 == Ok，输入 "ni" 有候选，ready == 0，切换方案 9 == NotFound。
#[test] fn undownloaded_auxiliary_and_excluded_extension_do_not_block_creation()
// 清单含 auxiliary 与第二个 extension，均无文件；extension 以 LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION 传入。创建 == Ok。
#[test] fn supplied_wubi_with_missing_receipt_is_rejected()
// 传入五笔 sidecar 但缺校验记录。结果 == InvalidArgument。
```

Run: `cargo test -p ffi --test versioned`
Expected: 第一个测试 FAIL，得到 `InvalidArgument`。

- [ ] **Step 2: 实现**

仅在 `selected_wubi` 为 `Some` 时调用 `wubi86_resource()`。顺序很重要：缺校验记录时该函数会先返回错误，只改后面的 `match` 不够。

- [ ] **Step 3: 验证** `cargo test -p ffi -p dict`，再运行 CI 中的 cbindgen 命令。Expected: PASS，头文件无差异。
- [ ] **Step 4: Commit** `fix(ffi): 未下载五笔时不再阻止拼音会话`

### Task 4: 发布门禁、共用样例与本地渠道

**Files:**
- Create: `distribution/fixtures/resource-scope/cases.json`, `distribution/fixtures/synthetic-v3/`
- Modify: `distribution/{release.py,test_release.py,test_packaging.py,dev_local_channel.py}`

**Interfaces:**
- Produces: `validate_publication(manifest: dict, directory: Path) -> None`，由 `build_release` 和 `promote_channel` 调用。
- Produces: `cases.json`，每项为 `{name, manifest: {default_resource_ids, resources: [{id, kind, dependencies}]}, wanted, required, optional, expected}`，三个输出数组按 ID 排序。
- Produces: `synthetic-v3`，包含合成的 `builtin-strokes`、`wanxiang`、`moqi`，元数据由 Task 1 的代码生成，均不在默认集合中。

- [ ] **Step 1: 写样例**

必须包含：无想要项；想要一张表；可选资源带依赖；未知想要 ID 被忽略；旧清单把 `builtin-strokes` 设为默认时它属于必需；五笔为可选；未下载表的元数据和许可证仍为必需。

- [ ] **Step 2: 写失败测试**

```python
def test_optional_kinds_cannot_be_default(self): ...        # auxiliary、wubi86 各一次 → ValueError
def test_defaults_are_pinned(self): ...                     # 默认与依赖中的扩展只能是 official-domain
def test_unaudited_auxiliary_cannot_be_published(self): ... # user_supplied、blocked、缺元数据、缺许可证依赖 → ValueError
def test_auxiliary_metadata_is_bounded(self): ...           # 64 KiB + 1 → ValueError
def test_legacy_release_still_verifies(self): ...           # verify_release(synthetic-v2/release) 成功
def test_scope_cases_are_self_consistent(self): ...         # 用 Python 参考实现核对 cases.json
```

`test_packaging.py` 的禁用名单加入 `wanxiang.tsv`、`moqi.tsv`、`table.tsv`。现有测试 recipe 移除默认项 `builtin-strokes`。

Run: `cd distribution && python3 -m unittest -v`
Expected: 新门禁测试 FAIL。

- [ ] **Step 3: 实现门禁**，并从该目录导入 `core/tools/auxiliary/verify_manifest.py` 的 `validate`，不重复写字段规则。若打包名单测试显示某平台的检查漏掉新文件名，同时修正对应脚本。
- [ ] **Step 4: 扩展本地渠道**。`FILES` 加入万象、墨奇及其元数据和 NOTICE；笔画产物存在时一并加入，缺失时打印提示。它们都不进入默认集合。
- [ ] **Step 5: 验证** 同 Step 2 命令，Expected: PASS。
- [ ] **Step 6: Commit** `feat(distribution): 固定首次下载范围并拦截未授权码表`

### Task 5: Apple 存储层的应安装集合

**Files:**
- Create: `apple/shared/Sources/LingxiDictionaryStorage/DictionaryResourceScope.swift`, `apple/shared/Tests/LingxiDictionaryDistributionTests/DictionaryResourceScopeTests.swift`
- Modify: `apple/shared/Sources/LingxiDictionaryStorage/{DictionaryInstallation.swift,DictionaryHostResources.swift}`

**Interfaces:**
- Consumes: Task 4 的 `cases.json` 与 `synthetic-v3`。
- Produces:

```swift
extension DictionaryRelease {
    public func closure(of ids: Set<String>) -> Set<String>
    public var requiredResourceIDs: Set<String> { get }
    public var optionalResources: [DictionaryResource] { get }   // extension、auxiliary、wubi86 中的非必需项
    public func expectedResourceIDs(wanted: Set<String>) -> Set<String>
}
extension DictionaryInstallation {
    public func wantedResourceIDs() throws -> Set<String>        // 只读；文件缺失或损坏时由已安装内容推出
    public func recordWantedResourceIDs(_ ids: Set<String>) throws
    public func removeOptionalResource(_ id: String) throws
}
// prepare 增加参数 resourceIDs: Set<String>；isComplete 增加参数 expecting: Set<String>
```

- [ ] **Step 1: 写失败测试**

```swift
@Test func scopeMatchesSharedCases() throws
@Test func missingWantedFileAdoptsVerifiedInstalledOptionals() throws
@Test func malformedWantedFileIsRebuiltWithoutLosingBase() throws
@Test func unknownWantedSchemaIsNotOverwritten() throws          // schema_version 2 → 抛错，文件字节不变
@Test func releaseWithoutOptionalFilesIsComplete() throws
@Test func removingOptionalKeepsSharedDependencies() throws
@Test func interruptedRemovalCanBeRetried() throws               // 已移出列表但文件仍在；再次调用成功
@Test func rollbackAllowsMissingWantedOptional() throws
@Test func undownloadedExtensionIsNotDiagnosed() throws          // hostResources 诊断为空，且该扩展列入排除项
```

Run: `swift test --package-path apple/shared --filter DictionaryResourceScope`
Expected: 编译失败，缺少上述接口。

- [ ] **Step 2: 实现**

`prepare`、`preflight`、`finalize`、`bindReceipts`、`needsReceiptBackfill`、`backfillReceipts`、`rollback`、`isComplete` 都只处理应安装集合。同版本补装沿用 `stagedResources`，无需新增第二条发布路径。`removeOptionalResource` 先改列表，再删校验记录和文件，只删除不再被其他应安装资源依赖的部分。键盘扩展进程只调用只读接口。

- [ ] **Step 3: 验证** `swift test --package-path apple/shared`。Expected: 新旧测试全部 PASS。
- [ ] **Step 4: Commit** `feat(apple): 词库完整性只要求必需和已选资源`

### Task 6: Apple 按需下载服务

**Files:**
- Modify: `apple/shared/Sources/LingxiDictionaryDistribution/DictionaryUpdateService.swift`, `apple/macos/Sources/HostSupport/DictionaryUpdateCoordinator.swift`, `apple/ios/LingxiApp/IOSDictionaryUpdateCoordinator.swift`
- Test: `apple/shared/Tests/LingxiDictionaryDistributionTests/DictionaryServiceTests.swift`

**Interfaces:**
- Consumes: Task 5 的全部接口。
- Produces:

```swift
public struct DictionaryOptionalResourceState: Equatable, Sendable, Identifiable {
    public enum Phase: Equatable, Sendable { case notDownloaded, downloading, installed, failed(String) }
    public let id: String, kind: String, byteLength: Int64, phase: Phase
}
// DictionaryUpdateSnapshot 增加 optionalResources: [DictionaryOptionalResourceState]、droppedResourceIDs: [String]
public func downloadOptional(_ id: String) async
public func removeOptional(_ id: String, activeIDs: Set<String>) throws   // id 在 activeIDs 中时抛错
```

两个 coordinator 各自提供同名转发方法。

- [ ] **Step 1: 写失败测试**

```swift
@Test func firstRunRequestsOnlyRequiredResources() async throws     // 核对 HTTP 夹具的请求路径
@Test func downloadingMoqiRequestsOnlyItsTable() async throws
@Test func failedOptionalDownloadKeepsReleaseUsableAndRetries() async throws  // 中断、摘要错误、写入失败
@Test func concurrentOptionalDownloadsRunOnce() async throws
@Test func optionalDownloadAndAutomaticUpdateAreSerialized() async throws  // 两者先后完成，staging 目录为空，moqi 仍在应安装集合
@Test func automaticUpdatePausesWhenWantedTableIsDropped() async throws  // droppedResourceIDs == ["moqi"]；手动安装可继续
@Test func removingActiveTableIsRejected() async throws
@Test func updateSizeCountsExpectedResourcesOnly() async throws
```

Run: `swift test --package-path apple/shared --filter DictionaryService`
Expected: 编译失败，缺少接口。

- [ ] **Step 2: 实现**

`performInstall` 只遍历应安装集合中缺失或损坏的资源。`downloadOptional` 使用当前已安装清单中的 URL，不要求先检查更新；经同一个 `operation` 串行执行；不得清掉已准备好的版本更新。文件和校验记录提交后才更新想要列表。

- [ ] **Step 3: 验证** `swift test --package-path apple/shared`。Expected: PASS。
- [ ] **Step 4: Commit** `feat(apple): 单独下载和删除可选词库`

### Task 7: Apple 码表库合并与运行时选择

**Files:**
- Create: `apple/shared/Sources/LingxiDictionaryStorage/AuxiliaryTableLibrary.swift`
- Delete: `apple/macos/Sources/HostSupport/AuxiliaryTableLibrary.swift`, `apple/ios/Sources/LingxiIOSShared/IOSAuxiliaryTableLibrary.swift`
- Modify: `apple/macos/Sources/RustHostBridge/AuxiliaryBridge.swift`, `apple/macos/Sources/HostSupport/AuxiliaryCodeSettings.swift`, `apple/macos/Sources/InputController/InputController.swift`, `apple/ios/Sources/LingxiIOSShared/{IOSAuxiliarySettings.swift,AppGroupStore.swift}`, `apple/ios/Sources/LingxiIOSRustBridge/IOSRustEngine.swift`
- Test: `AuxiliaryTableLibraryTests.swift`、`IOSAuxiliaryTableLibraryTests.swift`、`AuxiliaryRuntimeBridgeTests.swift`、`IOSAuxiliaryTests.swift`

**Interfaces:**
- Produces:

```swift
public enum AuxiliaryTableOrigin: String, Codable, Sendable { case official, imported }
public struct AuxiliaryTableReference: Hashable, Codable, Sendable { public let origin: AuxiliaryTableOrigin; public let id: String
    public static let defaultTable = Self(origin: .official, id: "builtin-strokes") }
public enum AuxiliaryTableResolution { case available(AuxiliaryTableLibraryItem), unavailable(AuxiliaryTableReference, reason: String) }
public func resolve(_ reference: AuxiliaryTableReference?) throws -> AuxiliaryTableResolution   // nil → defaultTable
// 桥接只保留一个入口：
func applyAuxiliaryRuntime(config: AuxiliaryConfig, table: AuxiliaryTableResolution) throws
```

- [ ] **Step 1: 逐项比较两个旧实现**，把行为差异（`provenance`、枚举名、旧目录迁移、锁）写进提交说明，两边测试的覆盖都要保留。
- [ ] **Step 2: 写失败测试**

```swift
func testMissingSelectionIsReportedNotReplaced()        // 选 moqi 后删除文件；另有 wanxiang → .unavailable(moqi)
func testDefaultTableNotInstalledIsUnavailable()        // 未装笔画、已装墨奇、无选择 → .unavailable(builtin-strokes)
func testOfficialAndImportedTablesWithSameIDStayDistinct()
func testLegacyStateFileKeepsItsSelection()             // 旧 State(activeTableID:)、iOS "catalog:<id>" 和 legacy tablePath
func testManifestRuleOverridesLegacySettingRule()
func testManifestWithoutOrWithCompatibilityDecodes()
func testUnavailableTableUnloadsOldCodesAndKeepsComposition()
func testInstallingUnselectedTableDuringCompositionKeepsFrame()  // 组合、候选与 generation 不变
func testSwitchingTableDuringCompositionClearsAuxiliarySegmentOnly()
```

Run: `swift test --package-path apple/macos --filter Auxiliary`；`swift test --package-path apple/ios --filter Auxiliary`
Expected: 缺失表测试 FAIL（旧代码退回另一张表），或因新接口缺失而编译失败。先在旧接口上运行第一个测试并保存失败输出。

- [ ] **Step 3: 实现并删除旧代码**：两个旧库、安装包内置码表读取、`builtinPath`、写死的 `.stroke` 与 `.none`、`compatibility` 枚举和写入。`builtin-strokes` 字面量只留在 `defaultTable` 中。
- [ ] **Step 4: 验证** 运行三个 Swift 包的完整测试，并执行 `rg -n '"builtin-strokes"' apple/*/Sources apple/ios/LingxiApp`。Expected: 测试 PASS，字面量只有一处。
- [ ] **Step 5: Commit** `refactor(apple): 合并码表库并停止静默换表`

### Task 8: macOS 与 iOS 设置页

**Files:**
- Create: `apple/macos/Sources/InputController/AuxiliaryTableListView.swift`, `apple/shared/Sources/LingxiDictionaryDistribution/AuxiliaryTableRow.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`, `apple/ios/LingxiApp/{AuxiliarySettingsViewController.swift,SettingsModel.swift}`
- Test: `apple/shared/Tests/LingxiDictionaryDistributionTests/AuxiliaryTableRowTests.swift`、`NavigationTests`、`LingxiIOSAppTests/SettingsTests.swift`

**Interfaces:**
- Consumes: Task 6 的状态，Task 7 的 `AuxiliaryTableReference` 与 resolution。
- Produces: `AuxiliaryTableRow`（`reference`、`title`、`detail`、`canSelect`、`action: .download | .retry | .remove | nil`、`licenseURL`）与 `static func rows(release:items:states:selected:) -> [AuxiliaryTableRow]`。两个平台只负责渲染。

- [ ] **Step 1: 写失败测试**

`rows` 的断言：未下载行不可选且操作为下载；使用中的行没有删除操作；失败行显示原因并可重试；元数据无效的行不可下载；选中表缺失时仍保留该行；官方行有许可证地址。标题与记录数在下载前后一致。

- [ ] **Step 2: 实现 rows 与两端列表**。macOS 新视图独立成文件，并从 3102 行的设置控制器中删除辅助词库弹出菜单、兼容性菜单和“使用内置笔画”按钮。五笔与其他可选扩展复用同样的下载状态。
- [ ] **Step 3: 验证** 完整 Swift 测试；用 `dev_local_channel.py` 启动本地渠道，构建 macOS App 并实测下载、切换、失败重试和删除；iOS 在模拟器检查浅色、深色和最大动态字体。保存截图。安装到系统输入法目录前先征得用户同意。
- [ ] **Step 4: Commit** `feat(apple): 在词库页下载并切换辅助码表`

### Task 9: Windows

**Files:**
- Create: `platform-only/windows/src/resource_scope.rs`
- Modify: `platform-only/windows/src/{distribution.rs,dictionary_updates.rs,resources.rs,ffi_host.rs,dictionary_library.rs,offline_settings.rs,lib.rs}`, `platform-only/windows/tsf/src/dictionary.rs`, `nsh/desktop/{Preferences.tsx,DictionaryUpdatesView.tsx,native.ts,src/lib.rs}`
- Test: `platform-only/windows/tests/{distribution.rs,distribution_http.rs,dictionary_library.rs}`, `nsh/desktop/Preferences.test.tsx`

**Interfaces:**
- Consumes: `cases.json`、`synthetic-v3`。
- Produces: `ReleaseManifest::{required_ids, expected_ids}`，语义同 Task 5；`Installation::{wanted, record_wanted, remove_optional}`；`DictionaryUpdater::{download_optional(&self, id: &str), remove_optional(&self, id: &str)}`；`ResourcePaths.auxiliary_errors: BTreeMap<String, String>`。

- [ ] **Step 1: 写失败测试**

```rust
fn generated_auxiliary_metadata_is_accepted()        // 直接使用 synthetic-v3 的生成器元数据
fn invalid_auxiliary_table_disables_only_itself()
fn scope_matches_shared_cases()
fn first_run_requests_only_required_resources()
fn optional_download_adds_one_table_and_retries_after_failure()
fn missing_wanted_file_adopts_installed_optionals()
fn dropped_wanted_table_pauses_automatic_update()
fn missing_selected_table_is_reported_not_replaced()
```

Run: `cargo test --manifest-path platform-only/windows/Cargo.toml --test distribution --test distribution_http --test dictionary_library`
Expected: 元数据测试 FAIL，`Missing audited auxiliary metadata`。若 crate 不能在 macOS 编译，在 Windows 测试机运行并保存输出。

- [ ] **Step 2: 实现**。`AuxiliaryManifest` 改用生成器的下划线字段名，`word_rule` 用 `none | first_last | stroke` 枚举。`prepare`、`verify`、下载和回退只处理应安装集合；同版本补装逐个改名提交。TSF 进程可能短暂占用文件，删除失败时保留该表并提示重试。
- [ ] **Step 3: 设置页**。显示元数据名称、条数、大小和出处；提供下载、重试、单选、删除；移除兼容性选项。
- [ ] **Step 4: 验证** Step 1 命令、`cargo check --manifest-path nsh/desktop/Cargo.toml`、在 `nsh/desktop` 运行 `nsh test`。Expected: PASS。再到 Windows 测试机构建安装，并在 TSF 中输入 `hao;kk`。
- [ ] **Step 5: Commit** `feat(windows): 按需下载辅助码并修复元数据解析`

### Task 10: Android

**Files:**
- Create: `platform-only/android/app/src/main/java/dev/lingxi/android/ResourceScope.kt`, `app/src/test/java/dev/lingxi/android/ResourceScopeTest.kt`
- Modify: 同目录的 `DictionaryInstall.kt`、`DistributionReceipt.kt`、`LingxiStore.kt`、`RustSession.kt`、`SettingsActivity.kt`、`KeyboardLayout.kt`、`LingxiInputMethodService.kt`；`app/src/main/cpp/lingxi_jni.c`

**Interfaces:**
- Consumes: `cases.json`、`synthetic-v3`；现有 `lx_host_set_auxiliary_config`、`lx_host_load_auxiliary_table`、`lx_host_auxiliary_view`。
- Produces: `NativeIme.setAuxiliary(handle: Long, enabled: Boolean, trigger: Int, tablePath: ByteArray?, rule: Int): Int`；`InputFrame` 末尾新增 `auxiliaryActive: Boolean`、`auxiliaryAvailable: Boolean`、`auxiliaryCode: String`；`DictionaryInstall.downloadOptional(id: String)` 与 `removeOptional(id: String)`。

- [ ] **Step 1: 写失败测试**

集合样例全部通过；`auxiliary` 路径为 `auxiliary/official/<release>/<filename>`；首次安装只打开必需资源；补装失败时当前版本仍可打开；想要列表缺失时由旧安装推出；旧安装中位于 `assets/` 的文件仍按校验记录识别；辅助码可用且正在组合时才显示触发键。

Run（在有 Android SDK 的机器）：`cd platform-only/android && ./gradlew :app:testDebugUnitTest`
Expected: FAIL，缺少接口。

- [ ] **Step 2: 实现安装与 JNI**。同时更新 `lingxi_jni.c` 中 `InputFrame` 构造函数签名和参数。关闭辅助码或码表不可用时传 `null` 卸载旧表。
- [ ] **Step 3: 实现设置与键盘**。设置页提供开关、下载、单选和删除，复用 `LingxiStore` 的原子写入。组合期间显示触发键，候选栏拼音后显示辅助段。
- [ ] **Step 4: 验证** 单元测试加 `:app:assembleDebug`。本机没有 Android SDK；若没有可用机器，只对 JNI 文件做语法检查，并在交付中标记“未构建、未测试”。
- [ ] **Step 5: Commit** `feat(android): 接入辅助码输入与按需下载`

### Task 11: Linux（fcitx5）

**Files:**
- Create: `platform-only/linux/fcitx5/src/auxiliary.h`
- Modify: `platform-only/linux/fcitx5/src/{keymap.h,paths.h,engine.h,engine.cpp}`, `platform-only/linux/fcitx5/{test/unit_tests.cpp,test/e2e,README.md}`

**Interfaces:**
- Produces: `Composition` 新增 `uint32_t auxiliaryTrigger = 0`（0 表示不可用）；`Paths::auxiliaryTables` 为 `<root>/dict/auxiliary/imported/tables`；`std::vector<AuxiliaryTable> scanAuxiliaryTables(const std::filesystem::path &)`，其中 `AuxiliaryTable{id, displayName, path, rule}`。

- [ ] **Step 1: 写失败测试**

```cpp
Composition c{.active = true, .candidateCount = 3, .auxiliaryTrigger = ';'};
CHECK(decide({.sym = ';'}, c) == KeyDecision::engine(EngineEvent::Char, ';'));
c.auxiliaryTrigger = 0;
CHECK(decide({.sym = ';'}, c).action == KeyAction::CommitThenPass);
c.active = false; c.auxiliaryTrigger = ';';
CHECK(decide({.sym = ';'}, c).action == KeyAction::Pass);
```

按 `unit_tests.cpp` 现有断言风格改写。扫描测试覆盖：有效表、目录名与 ID 不符、符号链接、缺元数据、未知规则。

Run: `cd platform-only/linux/fcitx5 && cmake -B build && cmake --build build && ctest --test-dir build`
Expected: 编译失败，缺少 `auxiliaryTrigger`。

- [ ] **Step 2: 实现**。`json_line.h` 只解析扁平对象，不能读取含 `record_counts` 的元数据；若 Fcitx5 开发环境没有现成 JSON 依赖，就为它补上嵌套值跳过，不引入新库。配置项为 `AuxiliaryEnabled`、`AuxiliaryTrigger`、`AuxiliaryTable`。每帧从 `lx_host_auxiliary_view` 的 `LX_AUXILIARY_AVAILABLE` 与 `LX_AUXILIARY_ACTIVE` 更新触发键；`setConfig` 和 `reloadConfig` 立即重新加载；码表缺失时卸载旧表，并在输入面板提示。
- [ ] **Step 3: 验证** 在 Debian 测试机编译、运行 `ctest` 和 e2e，输入 `hao;kk` 后选词。Expected: PASS，`;` 不上屏。
- [ ] **Step 4: Commit** `feat(linux): fcitx5 支持辅助码`

### Task 12: 清理、文档与完整验证

**Files:**
- Modify: `docs/reference/FEATURE_LOCATOR.md`、`CLAUDE.md`、`AGENTS.md`、`docs/architecture/platform-boundary.md`、`distribution/repository/README.md`、两份 2026-11-13 设计、`core/tools/auxiliary/README.md`
- Create: `docs/reviews/2026-12-22-auxiliary-code-tables-validation.md`

- [ ] **Step 1: 清理** 执行 `rg -n "AuxiliaryCompatibility|使用内置笔画|builtinPath" apple platform-only nsh core`。Expected: 无结果。读取端的“忽略旧字段”测试可以保留 JSON 字段名。
- [ ] **Step 2: 更新文档** 内容按设计第 11 节，并写明 Linux 仍需手动放置词库。
- [ ] **Step 3: 完整验证**

```bash
cargo fmt --all --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test --workspace
(cd distribution && python3 -m unittest -v) && (cd core/tools/auxiliary && python3 -m unittest -v)
(set -e; for p in shared macos ios; do swift test --package-path "apple/$p"; done)
```

Expected: 全部 PASS。若有基线 `de0f9f61` 上已存在的失败，在同一机器复现后单独列出，不算作通过。

- [ ] **Step 4: 写验证报告** 逐平台列出已运行、未运行和原因；附五项缺陷修复前后的输出，以及 Task 2 的性能对比。
- [ ] **Step 5: 刷新图谱** 使用 graphify 不带 AI 的更新命令。
- [ ] **Step 6: Commit** `docs(auxiliary): 更新功能定位与验证记录`

## 执行顺序与外部条件

- 顺序：1 → 2 → 3 → 4 → 5 → 6 → 7 → 8；9、10、11 只依赖 1–4，可在 Task 4 后任意时间进行；12 最后。
- Task 8 安装 macOS 输入法前需要用户同意。
- Task 9、10、11 的实机验证分别需要 Windows 测试机、Android SDK 环境和 Debian 测试机的连接方式。
- 正式发布笔画表需要重新下载官方原始文件，本机目前没有这些输入。缺少它不影响万象与墨奇的开发和测试。
