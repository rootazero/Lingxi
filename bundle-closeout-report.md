# T10 Bundle Closeout — 修复交付报告

**工作树**：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`
**分支**：`impl/macos-nav-bundle-closeout`
**基线 HEAD**：`2e75b99 docs: finalize task 10 delivery report`
**报告生成时间**：2026-10-09
**提交（待 push）**：`fix: preserve verified navigation bundle identity on replacement`

## 1. 范围与约束

仅修改三个文件（m00003 严格限定）：
- `apple/macos/Scripts/build-input-method.sh`（255 → 340 行，+95）
- `apple/macos/Scripts/verify-navigation-bundle.sh`（354 → 446 行，+98）
- `apple/macos/Tests/NavigationTests/BundleCompatibilityTests.swift`（523 → 725 行，+214）

约束（来自 m00003 / m00104，全部满足）：
- 不动 main / 集成树 / 其他工作树；不动 task-10 公共报告；不动真实 `~/Library/Input Methods`
- 不下载 seed / GPL；测试 stub 留在 `.local/test-fixtures/`，生产 `core/target/release/libffi.a` 路径不污染
- 保留原始 seed / license / 签名 / TIS 门禁；`--no-sign` 仍受 `EXECUTABLE -ot ARCHIVE` 与 `assert_ar_archive` / `assert_macho_executable` 约束
- `--no-build` 必须提供 `--manifest PATH`（先前正常 build 产出），receipt 核验 commit / tree / header / archive / binary 全部真实匹配；mtime 与现场 emit 的 manifest 均不收

## 2. 四个缺陷的修复

| 编号 | 缺陷 | 修复 |
|---|---|---|
| 1 | `rm -rf` 在 cp 前，失败则旧 L1 包被毁 | snapshot 旧包 → staged copy → pre-swap verify → atomic mv → post-swap verify → 任一步失败从 snapshot 恢复；`rm -rf TARGET` 不再调用，`mv` 本身即原子 rename |
| 2 | `require_header` 仅 `-f`，空 header 真空 PASS | 非空 + `header_symbols` 解析出 lx_* + 必须含 `lx_host_query_slice` / `lx_host_set_view` 两个 nav 锚点 |
| 3 | `strings` 文本伪 ar / `nm` 文本伪 Mach-O 滑过 | `assert_ar_archive`（`file -b` 必含 "current ar archive"）+ `assert_macho_executable`（必含 "Mach-O"），在 `check_archive_symbols` / `check_executable_symbols` 入口先做结构校验 |
| 4 | `--no-build` 无 receipt 证明 | 新增 `--manifest PATH` 与 `--check-receipt` 模式：`require_header` + `check_receipt` 验证 manifest 的 commit / tree 与 git repo 一致、header sha256 与 commit 内文件一致、archive 与 executable sha256 一致；dirty=true 拒绝；未知旧 binary 必拒 |

未引入新退出码（保持 0 / 1 / 2 / 3）；`--manifest` 作为最小必需旗标加入，不预设未批准的 `--require-signature` 行为。

## 3. 测试覆盖

`BundleCompatibilityTests.swift` 新增 10 个测试方法（总数 26 = 16 旧 + 10 新）：

门禁 b) / c)（验证器拒绝伪造 / 空头 / 伪 archive / 伪 Mach-O）：
- `testVerifierRejectsEmptyHeaderInCheckArchive`
- `testVerifierRejectsHeaderWithoutAnyLxSymbols`
- `testVerifierRejectsHeaderMissingRequiredNavigationSymbols`
- `testVerifierRejectsPlainTextMasqueradingAsArchive`（断言"不是 ar 归档"）
- `testVerifierRejectsPlainTextMasqueradingAsExecutable`（断言"Mach-O"）

门禁 d)（--no-build receipt 身份）：
- `testNoBuildRefusesWithoutPriorManifest`
- `testNoBuildAcceptsPriorManifestWhenArtifactsMatch`
- `testNoBuildRejectsBinaryMismatchedToPriorManifest`
- `testNoBuildRejectsArchiveMismatchedToPriorManifest`
- `testNoBuildRejectsHeaderMismatchedToPriorManifest`

`makeFakeBuildTree` 加 `git init`（`init` 是 Swift 保留字故用 `initResult`）并写 `.gitignore` 排除 `core/target/release/libffi.a`；`emitManifest` helper 配合 tree root / header-in-tree 路径产出可被 receipt 模式识别的真 manifest。

既有 `testNoBuildRefusesStaleOrMissingExecutable` 的 wrong-symbols 子用例更新：emit 一个与坏 exe hash 匹配的 manifest，让 receipt check 通过、把责任明确落到 verifier 的 symbol check。

## 4. 静态核查

- `bash -n` 两个脚本：通过
- `swiftc -parse` 测试文件：通过
- `git diff --check`：clean
- `git status` 仅 modified 三个目标文件 + untracked `.local/` 与本报告
- `core/target/release/libffi.a` 路径已清空，stub 移至 `.local/test-fixtures/stub-libffi.a`（gitignored）

## 5. 未完成 / 留给后续

- **`swift test --filter BundleCompatibilityTests` 未运行**：`/tmp/lingxi-cargo-guard.sh` 在 4 GiB 门禁上被 BLOCKED（实测 3.90 GiB，purge / sudo purge 均无权限），按 m00205 指示「不反复等待 / 睡眠 / 升级到调用 sudo」不重试。**本任务不以 GREEN 称 GREEN**——所有改动可静态复核，需在 guard 内存恢复或调低阈值后由编排者或后续 agent 跑一次全量验证。
- 真实 `core/target/release/libffi.a` 仍需 `cargo build -p ffi --release`（guard 4 GiB）后生成；`testRealRustArchiveContainsNavigationSymbolsWhenPresent` 维持资源门禁 skip。
- 全量真实 bundle / 真实安装不在本任务范围（m00003 / m00104 明确）。
