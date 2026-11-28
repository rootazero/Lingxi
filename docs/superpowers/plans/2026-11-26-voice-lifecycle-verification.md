# 语音会话生命周期重构验证

- 隔离分支：`refactor/voice-architecture`。实施范围 `d7caa3db..13683750`，验证的源码提交为 `1368375092bfccef7662b85a1b9d94f9f12bdfc8`。`main` 保持在 `f46f1d2e727fcd640dc9aa75303f75e1128fe6c1`，未合入、未推送。
- 先集成 Rust（`c8fedd8e`、`7931b674`），再集成 Apple 宿主和诊断（`ab218ec6`、`27c4ac72`、`1cdcc4d7`、`420571d5`）。整支审查后的修复为 `8656b22d`、`1512f19f`、`cac4edb2`、`13683750`。
- Rust 重复 Finish 接受更新的序号，但不刷新首次截止时间，也不重发效果或预览；旧序号仍按现有规则拒绝。`SessionBusy`、C ABI、wire 格式和键盘学习边界不变。
- Apple 的 stop/cancel 绑定到具体 take。新意图立即撤销旧轮发布资格，只在旧采音和识别确认释放后开麦，不等旧轮精炼。2 秒超时不算释放，迟到释放也不会自动开麦。iOS 另须确认 AVAudioSession 已停用，已有停用失败可在下一次显式 Start 时重试。
- 首帧诊断只记录从请求开始采音到首个实际入队的非空 PCM、首个有效预览的相对毫秒数，未观察到时记为 `not_observed`；不记录会话身份、音频或文本内容。

## 集成门

以下门均在上述干净源码提交上通过。

| 门 | 实测结果 |
| --- | --- |
| 范围与 ABI | `git diff --check` 通过。Rust voice ABI 实现与头文件、两端 `CLingxiVoice` 和共享 wire codec 无变更。 |
| Rust 格式与静态检查 | `cargo fmt --all -- --check` 和 `cargo clippy --locked -p ai -p ffi --all-targets -- -D warnings` 通过。所有 Cargo 命令均经过 `apple/Scripts/cargo-guarded.sh`。 |
| Rust 测试 | `ai --tests`：470 项通过（37 个测试目标）；`ffi --test voice_abi`：11 项通过。 |
| 原生 FFI 归档 | `cargo build --locked -p ffi` 通过。`core/target/debug/libffi.a` SHA-256：`1508855a8b0f41e48923caa93e75494feb7d23ffb4cb678dfd9ef4ce2a8c5340`。用 Rust 工具链的 `llvm-nm` 验证 `lx_voice_create`、`lx_voice_destroy`、`lx_voice_process`、`lx_voice_deliver` 四个导出。 |
| macOS SwiftPM | `Voice\|Speech\|AudioCapture`：253 项 Swift Testing、5 项 XCTest 通过，3 项 opt-in Apple Speech 现场测试跳过。使用上述归档的字节一致副本；`realVoiceHostNeverLearnsIntoKeyboardEngine()` 通过。 |
| 共享 SwiftPM | `VoicePrivacyContractTests\|VoiceValidationBudgetTests`：10 项通过。 |
| iOS 宿主 SwiftPM（在 macOS 运行） | `IOSVoice\|IOSMainAppVoice`：150 项通过（119 + 11 + 20），启用 `LINGXI_IOS_NATIVE_FFI_TESTS` 并链接同一份原生归档。这不是在 iOS 上运行宿主。 |
| iOS Simulator | `apple/ios/Scripts/build-ios.sh --simulator --destination 6615E15D-BBF0-4CE3-9475-1D246B6ABD84` 构建通过（Xcode 27.2，Release arm64，未签名）。`vtool` 确认主 App `Lingxi.app` 和内嵌 `LingxiKeyboard.appex` 均为 `IOSSIMULATOR`。 |

原始日志在隔离工作树 `.superpowers/sdd/2026-11-26-voice-lifecycle/integration-1368375092bfccef7662b85a1b9d94f9f12bdfc8/`。Xcode 自带的 `nm` 无法读取当前 Rust 工具链的 `compiler_builtins` 位码，因此符号门改用随 Rust 安装的 `llvm-nm`。macOS 测试复用校验和匹配的 ONNX 缓存，使用本机临时目录中的 FFI 归档副本；没有改变 manifest 或 TLS 配置。

## 回归和独立审查

- Rust：`repeated_finish_keeps_the_first_deadline` 和 `voice_repeated_finish_preserves_first_wake` 在旧实现实测失败，修复后通过。
- macOS：回放经热键监视器、输入管线和浮层验证排空、精炼、待发布三个阶段。旧实现会丢失已松键后的新按键；修复后新按键撤销旧轮尚未写入的发布，松键仍能结束新轮，自动按键重复不被当成新意图。录制中无 final/failure 的流关闭报告 `speech_stream_ended`；已收尾时保留 Rust deadline。
- iOS：原生 FFI 回放覆盖 1,999/2,000 ms 边界，证明已封存的识别结果不因迟到计时器而丢失精炼机会；同一宿主和跨宿主都不能绕过未证明的音频会话释放。两平台移除可无限增长的取消标记；未派发的扩展语音任务不触发 Speech 取消。Simulator 构建补足了 SwiftPM 不覆盖的键盘扩展调用点。
- 首帧：两端 `testReadinessUsesBoundHookAndFirstAcceptedNonemptyPCM` 在禁用成功入队通知的负对照中失败，恢复后通过。
- 整支最终独立审查针对 `1368375092bfccef7662b85a1b9d94f9f12bdfc8` 通过，前一轮的五项阻塞均已解决。审查员核对源码和回归证据；最终测试和构建由集成会话另行执行。

## 未验收

未测试实体麦克风和 Apple Speech 现场识别、实体 Fn/Globe、外部应用选区/插入或 iOS 真机。模拟器构建不代表这些行为已验证，也不代表签名、安装、发布或端到端性能已验收。
