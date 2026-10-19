# AppKit cooperating host adapter 收尾报告

日期：2026-10-19

## 范围与结果

仅在 `/Volumes/TBU4/Workspace/Lingxi-appkit-host-adapter`、分支 `feat/appkit-cooperating-host` 工作。新增交付：

- `apple/macos/Sources/HostSupport/AppKitL3TextViewCapability.swift`
- `apple/macos/Tests/HostSupportTests/AppKitL3TextViewCapabilityTests.swift`
- 本报告

未修改主工作树、`docs/`、既有公开 capability API、Rust 源码或普通 IMK 路径。

## 实现与修复

adapter 是 `@MainActor` 的进程内显式合作宿主实现，不探测/强转普通 IMK client。

保留以下约束：

- 文档身份由宿主注入，必须为非全零的 32-byte `documentID`；session/activation 必须有效，revision 耗尽时 fail-closed。
- `exactText(in:)` 校验 UTF-16 范围和代理对边界，非空范围只接受 `attributedSubstring(forProposedRange:actualRange:)` 的 exact actualRange、长度及逐 UTF-16 单元匹配；不以 Swift 的规范等价字符串比较替代精确比较。
- snapshot 包含宿主文档身份、revision、前后文 SHA-256，以及光标/空选区/周边摘要。真实 text/storage 字符编辑通知推进 revision；两类通知可能对同一编辑分别推进，revision 表示单调失效序列而非编辑次数。
- 唯一文本写入调用为 `NSTextView.performValidatedReplacement(in:with:)`（Objective-C `performValidatedReplacementInRange:withAttributedString:`），一次整句替换。无 AX、无 IMK Void `insertText`，无逐 edit 写入。
- 范围、expectedText、snapshot、光标、编辑能力、存储身份、原生撤销能力等前置拒绝均返回 nil，不执行文本写入；UndoManager checkpoint 后再次核验。宿主 delegate 拒绝 validated replacement 时同样零写入。
- 使用真实 UndoManager 原生文本 undo；见证先登记，原生文本 undo 后回调，并复核恢复文本摘要。回调仅在原生 undo 中执行一次，redo 不伪造重复回调。MainActor API 和 `MainActor.assumeIsolated` 的同步 undo 桥保持不变。
- 写后核验整文/句文本、revision、前后文和光标；宿主违反串行协议导致写后不一致时撤销能力，不执行第二次文本写入来假装回滚。

初次目标测试为 10 项中 1 项失败：`testHostNativeEventGroupingAndRefusalPreservePriorUndoHistory`。定位实验确认，`groupsByEvent == true` 时显式 `beginUndoGrouping()` 另起自动外层组；拒绝后移除见证仍留下空自动组，下一次 undo 只消费该空组。取消 delegate 拒绝策略不能修复，已撤销该实验改动。

修复：同步替换区间暂设 `groupsByEvent = false`，仅创建显式原生组，在 defer 恢复宿主原策略。测试补充成功/拒绝后 groupingLevel 为 0、宿主策略恢复、拒绝后 snapshot 不变及既有 undo 可用的断言。代价是该同步区间暂时管理共享 UndoManager 的分组策略，故仍要求独占 MainActor 编辑契约、无未知开放组、delegate 不重入编辑/切换 UndoManager；不是对任意第三方宿主的无条件原子保证。

## 实际验证

环境：macOS 27.0.1（26A434）、arm64；Apple Swift 6.4（swiftlang-6.4.0.34.1），package 使用 Swift 6 language mode。

最初直接运行指定 test/build 均被 worktree 缺失 `core/target/release/libffi.a` 阻塞。随后仅在本 worktree 构建忽略的本地产物，无源码改动、无主工作树归档复用：

```sh
cd /Volumes/TBU4/Workspace/Lingxi-appkit-host-adapter/core
/tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi --release --offline
```

双锁和内存 guard 通过（6.5 GiB），构建退出 0；既有 Rust `keyboard_witness` dead_code 警告未修改。

修复后先通过一次目标测试，再清理 Swift 生成物完整重编译验证：

| 命令（从本 worktree 根运行） | 实际结果 |
| --- | --- |
| `swift package --package-path apple/macos clean` | 退出 0 |
| `swift test --package-path apple/macos --filter AppKitL3TextViewCapabilityTests` | 退出 0；10 tests，0 failures；测试约 0.059s，干净构建约 21.65s |
| `swift build --package-path apple/macos` | 退出 0；Build complete，约 0.61s |
| `git diff --check` | 退出 0 |
| `swift test --package-path apple/macos --filter HostSupportTests` | 退出 0；65 tests，0 failures（包含上述 10 项） |
| `swift test --package-path apple/macos --filter TrackCTests` | 退出 0；25 tests，0 failures |

目标测试覆盖成功写入、真实摘要、UTF-16/代理对越界、陈旧 revision/光标/选区/expectedText、伪造摘要、规范等价但编码不同文本、delegate 拒绝零写入、真实 native undo/redo、异长替换与独立撤销组、事件分组、禁用 undo、开放撤销组、存储替换、无效文档身份和编辑通知推进 revision。

Swift 干净编译未出现 adapter/tests 自身警告或 Swift 6 编译错误；其它既有目标仍有弃用、未使用变量、并发隔离等警告，不在本次范围。SwiftPM 对其它 target 输出的 0 tests 不计入目标测试通过数量。

## 边界与未做事项

- 本 adapter 只服务于显式合作宿主直接持有的进程内 NSTextView。进程内 registry 的 ObjectIdentifier 不能跨进程使用，不能把普通 IMK client 当成 NSTextView，也不能声称普通系统输入法客户端已支持 L3 原子纠错。
- 跨进程 IMK 仍需机构宿主集成 HostSupport，并另行设计/接入本机可信 XPC：身份和生命周期绑定、快照/原子写确认及原生 undo 回传必须来自真实宿主；本次未实现 XPC、未注册普通 IMK client。既有 `IMKL3AtomicTextClient.supportsAtomicReplacementAndNativeUndo == false` 与普通 IMK probe `.unavailable` 未改变。
- 宿主需在文档换代时撤销旧绑定并重建 adapter，所有外部程序化编辑必须遵守 AppKit 编辑通知契约；不支持绕过通知的任意 storage 写入或 delegate 重入变更。对协议违规只 fail-closed，不提供强制回滚保证。
- 未运行完整 Swift 测试套件、Rust 测试套件、安装输入法/跨进程 IMK 手工验收、长期运行/性能测试；未覆盖任意第三方 delegate、redo 历史在所有拒绝场景下的保留、不同 macOS 版本的行为。
- 未合并至 main、未推送、未修改 docs 或其它无关警告。
