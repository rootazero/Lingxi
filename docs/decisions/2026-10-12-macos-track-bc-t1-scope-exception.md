# macOS Track B/C T1 范围例外裁决

日期：2026-10-12

## 裁决

批准 T1 的最小范围例外：在原九个允许文件之外，允许修改：

`core/crates/ai/src/runtime/voice.rs`

修改严格限定为：为新增的 `SchedulerEffect::TrackBC(TrackBCEffect)` 增加既有 `append_scheduler_effects` 穷尽匹配的兼容分支，并继续忽略该 Track B/C effect。它不得转换为 `VoiceEffect`，不得进入 VoiceStats，不得改变既有八种 `SchedulerEffect` 的语义。

## 边界

- 不借此例外实现 T2 的 `process_track_bc` / `deliver_track_bc`、registry、provider、网络、FFI/ABI、Swift 或 UI。
- 不修改其他 voice 调度逻辑。
- 旧 `ai`/voice 测试与格式检查仍必须通过。
- 该例外不豁免 T1 其它验收项：typed records、20 events/15 effects、enum/wire values、identity/nonce/reserved 校验、snapshot/anchor capacity、UTF-16 proof、provider result、预算、public surface、真实 RED→GREEN 证据和独立复核。
- 此裁决修订实施范围，不改变已批准产品 spec 与 G0 contract 的语义；实施计划的 T1 文件表需在后续提交中同步标注该例外。

状态：已获用户批准。T1 可恢复实施，但尚未完成验收。
