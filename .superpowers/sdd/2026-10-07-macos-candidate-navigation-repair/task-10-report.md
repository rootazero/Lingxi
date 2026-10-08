# Task 10 报告 — 候选导航 bundle 身份与交付门禁

实现提交：`b43e144 test: verify navigation bundle identity and delivery gates`
报告提交：`28fb8c6 docs: add T10 task report`

## 概要

交付了三项 T10 交付物：

1. `apple/macos/Scripts/verify-navigation-bundle.sh` — 可重复 bundle 验证入口
2. `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift` — 16 个 bundle 兼容性测试（含两个计划指名测试）
3. `apple/macos/Scripts/build-input-method.sh` — 新增 archive 符号门禁、可执行文件符号检查、manifest 生成、安装后二次校验

---

## 交付文件

| 文件 | 状态 |
|---|---|
| `apple/macos/Scripts/verify-navigation-bundle.sh` | 新增（exec bit 已设） |
| `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift` | 新增 |
| `apple/macos/Scripts/build-input-method.sh` | 修改（保留现有布局 / TIS / 签名 / seed 许可检查） |

---

## 验证结果

### verifier 四类场景（task-10-verifier-cases.log）

| 场景 | 退出码 | 结果 |
|---|---|---|
| 真实 Rust libffi.a（`strings` 整行精确匹配 `_符号`） | 0 | PASS |
| archive 不存在（`/nonexistent/libffi.a`） | 3 | BLOCKED（资源门禁） |
| bundle 不存在（`/nonexistent/Lingxi.app`） | 3 | BLOCKED（资源门禁） |
| 缺少 `--manifest`（用法错误） | 2 | 用法错误 |

### BundleCompatibilityTests（16 个测试，全绿）

log: `task-10-green-bundlecompat-3.log`

```
Executed 16 tests, with 0 failures (0 unexpected) in 27.974 seconds
```

计划指名测试：

- `testOldArchiveMissingSymbolsIsRejectedBeforeReplacement` — **passed**
- `testManifestRejectsMismatchedHeaderOrExecutable` — **passed**

其余 14 个测试全部通过，含：

- `testArchiveSymbolCheckSurvivesLargeStringTables`（40k 填充符号 >1MB 归档，5 轮循环，`grep -q` SIGPIPE 回归覆盖）
- `testRealRustArchiveContainsNavigationSymbolsWhenPresent`（真实 libffi.a 在场时通过，不在场时 XCTSkip 明确标注资源门禁）

### 红测证据

log: `task-10-red-bundlecompat.log`

verifier 移开前（`verify-navigation-bundle.sh` 不存在）：

```
Executed 14 tests, with 29 failures (8 unexpected)
```

9 个测试以 rc=127（`No such file or directory`）失败；5 个提交树接口测试通过（无需 verifier）。

### 关键 BUG 发现与修复

`grep -q` 在 `pipefail` 下提前退出导致 `strings` 收到 SIGPIPE，在大归档（>1MB）上 20/20 误判缺符号。
修复：`strings -a "$1" | grep -Fx "_$SYM" >/dev/null`（`grep -Fx` + `>/dev/null` 替换 `-q`）。
`testArchiveSymbolCheckSurvivesLargeStringTables` 覆盖了此回归。

### 回归测试（各 suite 单独运行，guard 下）

| Suite | 通过 | 失败 | Skip | log |
|---|---|---|---|---|
| NavigationTests | 54 | 0 | 0 | task-10-regression-NavigationTests.log |
| ClientSessionTests | 9 | 0 | 0 | task-10-regression-ClientSessionTests.log |
| KeyEventNormalizerTests | 40 | 0 | 0 | task-10-regression-KeyEventNormalizerTests.log |
| PanelGeometryTests | 107 | 0 | 0 | task-10-regression-PanelGeometryTests.log |

### 全量 swift test

log: `task-10-swift-full.log`

```
262 passed, 0 failed, 3 skipped
```

跳过（资源 / 环境门禁，不是代码失败）：

- `testSyntheticLayoutMeasurement` — `仅显式 gated synthetic-layout`
- `testRealFFINavigationMeasurement` — `仅显式 gated measurement`
- `testOwnedSliceSurvivesSubsequentCalls` — `需要 LINGXI_T7_DICT`

### Rust 门禁

| 命令 | 退出码 | 备注 |
|---|---|---|
| `cargo fmt --check` | 0 | 通过 |
| `cargo clippy --all-targets --all-features -- -D warnings` | 101 | **仅 `crates/ffi/tests/navigation_perf.rs` 5 处**（pre-existing；T10 未引入新代码，不修改） |
| `cargo test --workspace` | 0 | 963 passed, 0 failed, 3 ignored |
| `cargo build -p ffi --release` | 0 | libffi.a sha256: `2fb268c2219b71acf6bc23a7df280ace77e36acc3f545eaf2e4334d3b92221c8` |
| `cargo llvm-cov --workspace --fail-under-lines 80` | N/A | `cargo-llvm-cov` 未安装，跳过 |

clippy 失败根因：`navigation_perf.rs:509,532,601,650,654` — unneeded_return / is_multiple_of / too_many_arguments(8/7) / 2x assertions_on_constants。均为 T1 提交 `6417cb4` 引入的冻结性能探针代码，T10 未接触、不修改（避免改变 after 阶段 provenance）。该门禁在本分支**未通过**，如实记录，不声称通过。

### Perf after-gate

**未运行**（资源 / provenance 门禁）。

现有 integration artifacts（`.local/nav-perf/{rust.json,swift.json,audit.json}`）是 baseline-phase 报告（`audit.json status=BLOCKED t1_complete=False`），包含 `compare_without_legal_budget.ok=False`、多条 `contract_blockers`。
T10 未产出 after-phase 报告（`candidate-navigation-after.json` 和 `after.json` 均不存在）。
不重建 native E2E baseline，不声称 perf gate 通过。

### 真实 bundle 构建

**资源门禁 BLOCKED**。

```
error: 缺少 seed.lx: .../core/data/out/seed.lx。请先在 core/ 运行 make seed
```

`core/data/` 目录在所有工作树中均不存在，`make seed` 需要 `data/raw/`（语料流水线）。
build-input-method.sh 中的新增检查均未到达，预期路径正确（archive 符号检查 → swift 构建 → 组装 → manifest → 签名 → verify）。

### 手工 IMK / native E2E

**未执行**（无安装的 bundle，无签名权限，seed 缺失）。
`jump-46 / bracket / double-submit` 等原生场景尚属未完成项，同 T9 报告中的记录一致。

---

## libffi.a 溯源

`core/target/release/libffi.a` 复用自 integration worktree（HEAD `00d8689`，与 t10 HEAD 相同）。
sha256: `2fb268c2219b71acf6bc23a7df280ace77e36acc3f545eaf2e4334d3b92221c8`（与 integration 同）。
记录于 `.local/t10/reused-libffi.sha256`；非 t10 自行首次构建，但 t10 下 `cargo build -p ffi --release`（guard，rc0）产出相同 hash，可确认一致。

---

## git diff --check

退出码 0，无尾空白。

---

## 资源 / 环境门禁汇总

| 门禁 | 原因 |
|---|---|
| cargo 重建 libffi.a | 多次尝试内存不足 (<4GiB 可用)，复用 integration 同 HEAD 产物 |
| cargo llvm-cov | cargo-llvm-cov 未安装 |
| seed.lx / make seed | core/data/ 缺失，需要语料流水线 |
| 真实 bundle 构建（.dist） | 依赖 seed.lx，见上 |
| perf after-gate | 无 after-phase artifacts，baseline audit BLOCKED |
| 手工 IMK / native E2E | 需要已安装的已签名 bundle + AX 权限 |

资源门禁均属外部条件限制，非代码失败。

---

## 未完成项（继承自 T9，T10 不声称解决）

- `]` 原始根因 / 安装构建匹配 / SCIM / 全 native B/D 仍在 pending
- 手工 TextEdit / Terminal / Xcode / 浏览器 E2E 场景（jump-46、bracket、double-submit 等）
- T5 条件：hasMore → UInt32.max 保守列（T5→T7 过渡，需真实 total 替换）

---

## manifest 格式（`navigation-build.json` schema: `lingxi.navigation-build/1`）

三类事实明确分离：

| 顶层键 | 内容 |
|---|---|
| `committedTree` | commit / tree / dirty / ffiHeaderPath / ffiHeaderSha256 / requiredSymbols |
| `generated` | configuration / ffiArchiveSha256 / executableBuiltSha256 / executableUnsignedSha256 / executableArchs / seedSha256 / noticeSha256 / infoPlistSha256 |
| `producer` | script / swift / rustc / clang / macOS / macOSBuild / hostArch / symbolCheck |
| `nonCodeArtifacts` | note + excludedFromBundle（baseline.json / after.json / rust.json / swift.json / audit.json / *.png / .local/**） |

`baseline.json`、性能报告与截图明确声明为非代码资源，不得入包。
