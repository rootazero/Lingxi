# T7 owned Swift candidate slice bridge

日期：2026-10-08

## 交付

- Rust ABI 来源：`core/crates/ffi/include/lingxi_track_a.h`，SHA-256 `d5cd6fea08b3ee5d107a7db333dbed179be2b68dc2947f6ca419babd193747f8`。
- Rust T4 实现：集成分支中的 T4 C1 修复提交为 `2023772`；Swift T7 提交为 `b25be34`，集成提交为 `0ea58ba2ebb82b566e19888020b4b98ba50ef8f2`。
- 集成树重新通过 guard 构建 `cargo build -p ffi --release`；实际 archive SHA-256 为 `a5bb4eeb2c2657b25615cdc5892640bc9b5d0c3ed13984a221fcfd240d76f950`。
- archive 字符串检查包含 `_lx_host_query_slice` 与 `_lx_host_set_view`。Apple `nm` 无法读取该 Rust LLVM 22 archive，错误为 `Unknown attribute kind (105) (Producer: 'LLVM22.1.2-rust-1.96.0-stable' Reader: 'LLVM APPLE_1_2100.3.34.2_0')`；因此符号证据采用链接构建与 `strings`，没有把 `nm` 失败误报成代码失败。

## Swift 边界

`CandidateSliceSnapshot` 只保存 generation、sessionId、total、actualStart、owned `CandidateItem` 数组和 hasMore。`RustFFIBackend.querySlice` / `setView` 使用生成头中的 `LxSliceRequest`、`LxViewRequest`、`LxSliceResult`，严格填写 size/version/flags/reserved0；成功后在下一次任何同 handle 调用前复制候选文本、keySpan、kind、source 和元数据。没有保存 Rust 指针，也没有对 Static source 做特殊指针保留。

`HostBackend` 和 `RustHostBridge` 增加同步 `querySlice`、`setView` 门面，并保留计划要求的 `withBackendTransaction`。所有调用复用既有宿主串行队列与 re-entry marker；事务内不创建新队列或异步任务。

## 验证

在集成树 `/Volumes/TBU4/Workspace/Lingxi-macos-candidate-navigation-repair` 中，所有命令均经过 `/tmp/lingxi-cargo-guard.sh`：

- `cargo build -p ffi --release`：通过，guard 可回收内存估算 6.31 GiB。
- `cargo test -p ffi --test decode --test layout --test slice`：36/36 通过（decode 12、layout 14、slice 10）。
- `swift test --package-path apple/macos --filter BridgeTests`：33/33 通过。
- `CandidateSliceBridgeTests`：4/4 通过，覆盖 owned copy、失败调用后既有副本、事务连续性和 stale 错误传播。
- `CandidateSliceFFITests`：编译并注册成功，但 1 个真实 FFI 测试因未提供合规的 `LINGXI_T7_DICT` 环境变量而跳过。没有把跳过记录为真实 FFI 通过；需要原创临时 `.lx` 词库后再补跑该门。
- `git diff --check`：通过。

T7 验证时 SwiftPM 报告独立冻结性能基线 `apple/macos/Tests/NavigationPerformanceTests/baseline.json` 尚未出现在 T7 工作树；随后该资源由提交 `e7650cb` 以独立 baseline commit `0288915` 集成。T7 没有伪造或放宽测试契约。
