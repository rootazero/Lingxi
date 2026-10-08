# Task 8 report: actual candidate rows and visible snapshots

日期：2026-10-08

## 交付

- commit：`e637db6aee49acb0d2f81e8256f2878f9a96cfa8 fix: navigate actual candidate rows and bind visible snapshots`
- T8 worktree：`/Volumes/TBU4/Workspace/Lingxi-nav-t8`
- 基线：`975cffe docs: record task 7 bridge verification`
- 工作区在提交后保持 clean；`git diff --check` 通过。
- `CandidateSelectionPayload` 与 `VisibleCandidateSnapshot` 只从当前可见 absolute index 构造 payload。
- `CandidateNavigationCoordinator` 使用 T7 的 `querySlice` / `setView`，通过 T6 `CandidateRowChain` 和真实纯值 measurement 构造行；目标行首直接作为 `setView.start`，不按 45 对齐。
- `InputController` 的横排导航只更新 frame、viewport 和 panel；选择仍暂时经过现有 `process(.select)`，原子 query→select 与客户端事务闸门明确留给 T9。
- `SemanticEvent.candidateRow` / `.candidateSlot` 是宿主私有事件；`RustFFIBackend.process` 对不可编码事件显式返回 `invalidEvent`，不会发出 Rust C event。
- 更新了数字键、`-` / `=` 事件测试，并新增 `NavigationTests`。

## 验证

所有重型命令均通过 `/tmp/lingxi-cargo-guard.sh`，执行时可回收内存门禁通过。

- `swift test --package-path apple/macos --filter KeyEventNormalizerTests`：40/40 通过。
- `swift test --package-path apple/macos --filter CandidateNavigationTests`：10/10 通过。
- `swift test --package-path apple/macos --filter PanelGeometryTests`：107/107 通过。
- `git diff --check`：通过。
- SwiftPM 仍报告已知 warning：此 worktree 不含单独冻结的 `NavigationPerformanceTests/baseline.json`，因此 `Package.swift` 的 exclude 路径提示 missing；这不影响上述测试目标。

T8 只验证纯值协调器、宿主路由和 panel 接缝。真实 IMK 文档写入、原子选择事务、客户端身份校验和完整 native E2E 属于后续 T9/T10；此报告不将它们宣称为完成。
