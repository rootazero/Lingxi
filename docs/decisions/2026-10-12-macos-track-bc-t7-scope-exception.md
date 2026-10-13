# 2026-10-12 Track B/C Task 7 范围例外与假设（Lead 裁决，未询问用户，记为假设）

1. **文件**：除 plan 列出的文件外，修改 `apple/macos/Sources/InputController/TrackBCoordinator.swift`（`TrackBConfig.cloudPolicy`、公开 `configRevision`、`idleStamp()`、共享 effect 路由 `route(_:)`、C 请求取消钩子 `rewriteCancelled`），新增 `apple/macos/Tests/TrackCTests/TrackCHarness.swift`。理由：C 与 B 共用同一 Rust Scheduler、身份与 Timer，不能另起第二套身份/调度；由 B 协调器统一执行共享 effect。
2. **云端策略**（2026-10-13 起被 `docs/decisions/2026-10-13-macos-track-c-wokey-cloud.md` 与契约 §13 取代：已接入 Cloud 策略）：只有 Disabled（缺省）与 MockOnly（`defaults write <bundle> LingxiAITrackCPolicy mock`）。MockOnly 由本地确定性 Provider 回显脱敏文本，不触网。正式 Wokey 发送端（`CloudRewriteTransport`）已实现并由 URLProtocol stub 测试（`cloud-ai.invalid`、内存 key），但生产未接入，需用户另行授权。
3. **C 依赖本地 AI 开关**：Rust `begin_preview` 要求 `local_enabled`（T2 既有语义），故 C 预览需同时开启 `LingxiAITrackBLocalEnabled`。未改 Rust。
4. **全部目标 copy-only**：Swift 不生成自产 `CommitProof`（G4 TextEdit Apply 实测前禁用），Rust 因此恒给 CopyOnly；结果预览只提供「复制」/「关闭」。复制不是文档上屏，不发 `L1Commit`；`ApplyResult.outcome` 表示剪贴板写入结果。OwnedApply 许可在 Swift 侧抛 `disabled`。
5. **发送文本不再二次脱敏**：`CloudRewriteTransport` 原样发送用户确认过的 `RewriteSend.redacted`（旧 `makeRequest` 会再跑一次 redact，可能与用户看到的不一致）；旧 `CloudAIService` 保留供既有测试，不再被调用。
6. **旁路删除**：InputController 中旧 `Task.detached` + 通知回调 + 弹窗旁路全部删除；菜单改为「AI 改写所选文本…」，走 Rust 预览 → 用户确认 → Rust 消费 confirm_nonce → 发送端闸门同段 resume。
7. **选区证明**（已被下方「补充」取代为两侧各 16 个单元）：有界读取选区及两侧各 2 个 UTF-16 单元，要求两端为字形簇边界（不拆代理对/ZWJ）、UTF-8 ≤4096 且 UTF-16 ≤4000；不读全文、不按文本搜索位置。
若用户否决，可调整。

## 补充：独立复核处置（2026-10-13）

- M1/M2 已修：生产选区证明改为两侧各 16 个 UTF-16 单元的有界窗口，取不到上下文即失败；`UTF16RangeProof` 新增 `documentLength` 与 `insufficientContext`——窗口在文档内部被截断时，紧邻选区的字形簇必须完整落在窗口内，否则拒绝（截断窗口 ZWJ 用例先 RED 后 GREEN）。
- M3 已修（测试时钟暴露的时序脆弱点）：最后闸门失败时的 Cancel 原先另采样 `clock()`；生产中同一单调时钟不会倒退，但当调用方传入的 `now_ms` 晚于 `clock()`（测试冻结时钟）时，Cancel 会被 Rust 当作时间倒退静默丢弃。现同段沿用 `now_ms`；测试断言发送端收到取消且迟到结果被丢弃。
- M4 部分补齐：发送端内独立求值闸门（两次检查之间状态变化）用例、按错误类型断言、复制不发 `L1Commit`（记录型桥接）用例。「日志无 key」只由「传输层不写日志、错误描述不含 key」间接保证，未做日志捕获测试；「真实平台回执」在 copy-only 下不存在可测路径。
- L1 已修：闸门读取超上限选区不读文本。L2 已修：取消隐私确认即 `discardPreview()`（Rust 侧 preview 原文仍留到下次 invalidate）。L3 已修：transport 释放时 `invalidateAndCancel`。L4 已修：脱敏后同样做容量检查并给准确提示。deliver 拒收改为计数。
- 未修：L5（InputController 拆分、4096/4000 常量三处重复、旧 `CloudAIService.makeRequest/adjust` 仅测试使用待删除、`revoke()` 不取消在途 C 请求——接入真实 transport 前补）。
