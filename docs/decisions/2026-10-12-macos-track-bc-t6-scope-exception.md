# 2026-10-12 Track B/C Task 6 范围例外与假设（Lead 裁决，未询问用户，记为假设）

1. **文件**：除 plan 列出的文件外，新增 `apple/macos/Tests/TrackBTests/TrackBHarness.swift` 与同内容的 `apple/macos/Tests/FrameGateTests/TrackBHarness.swift`（SwiftPM 测试 target 之间不能共享源文件）。`RustHostBridge.swift` / `RustFFIBackend.swift` / `CandidateNavigationCoordinator.swift` 本任务无需修改，未动。
2. **InputController.swift 行数**：接入前已 1067 行（>800 上限，既有基线）；Track B 接入只增加翻译 metadata、续写接受事务与只显示的发布面，未重构既有代码。协调逻辑全部在 `TrackBCoordinator.swift`。拆分 InputController 留待单独重构任务。
3. **AI 默认关闭**：`ConfigChanged.local_enabled/continuation_enabled` 取 `UserDefaults` 键 `LingxiAITrackBLocalEnabled` / `LingxiAITrackBContinuationEnabled`，缺省 false。真实 Apple Foundation Models 实机运行属需单独授权事项，授权前安装版不发起任何模型调用；`cloud_policy` 恒 Disabled。
4. **平台回执 outcome**：IMK `insertText` 不返回平台结果，OwnCommit 与续写上屏的 `L1Commit` 一律报 `Unknown`、proof=None（不伪造 Success/自产 proof）。C 的可改写 ownership 证明留 Task 7。
5. **UserNavigate**：`display_index` 取帧的绝对 `highlight`，`stable_id=None`（Swift 不持有 rank ID 映射）；Rust 侧对导航只做撤销 cohort。
6. **ContextChanged**：本任务不提供上下文源，context 保持空。
7. **续写接受的 marked range 证明**：Swift 只写非 Committed 段为 marked text，因此以 `expected_preedit` 去掉已选前缀（`expected_commit` 去掉 `candidate.text`）作为应有 marked text，要求面板当前帧 marked text 与之逐字相等且会话 marked range 为 `{0, UTF-16 长度}`；不能证明即只关闭续写、不接受。
8. **续写区位置**：光标行上方（候选面板在下方），越界翻到下方；不进入候选 AX/编号/命中映射。
9. **expected_commit 超限 → anchor=None 但 rank 可安装**：由 Rust ffi wake 单测覆盖；样例词库无法在 Swift 端构造 >4096 bytes 的已选前缀，本任务 Swift 测试未覆盖。
若用户否决，可调整。

## 补充：独立复核处置（2026-10-13）

- H1 已修：`geometry_revision` 改由协调器为每次成功发布自持（从 1 递增）；`TrackBPublication` 只报告实际展示帧 generation。夹具不再替协调器补非零值，RED 已复现后修复。
- M1 已修：横排 install 前要求面板测量与协调器已存测量一致，否则不 install。install 后发布失败仍终态关闭 cohort；面板可能保持隐藏直到下一次按键重绘（未自动重绘，记为残余）。
- M2 已修：接受前读应用侧 `client.markedRange()`，`location != NSNotFound` 且长度等于应有 marked text 的 UTF-16 长度；写入以该范围为 `replacementRange`。
- M3 已修（**改变 Track A 落盘时机，Lead 假设**）：组成中收到的 `persist_hint` 延迟到组成结束（preedit 为空）或停用时落盘，避免 persist 推进 host generation 使已发出的 Track B frame_generation 过期。
- M4 已修：协调器对 Rust/codec 拒收计数并 `os.Logger` 记录错误（只含状态/阶段与静态说明，不含用户文本）。
- M5 部分补齐：新增每个协调器事件都被 Rust 接受、续写上屏回执被接受、早到 Timer 重排、停用撤销、续写面板 token 动作测试。Swift 侧 Mismatch 与 IMK 级 Space/数字路由仍无自动化（无 IMK 夹具；Mismatch 在公开 ABI 下不可构造，由 Rust 白盒覆盖）。
- L4 已修：续写上屏回执推进 generation。
- 未修：L1（InputController 拆分）、L2（`revoke()` 未在 deinit 调用，仅资源占用至 deadline）、L3（install 后 setView 失败时面板未刷新）、L5（拒绝/Mismatch 后 `setMarkedText("")` 只清已结束组成的 UI，不写入文本，视为符合「零平台写」）。
