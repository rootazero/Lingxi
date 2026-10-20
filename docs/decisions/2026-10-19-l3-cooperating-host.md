# 2026-10-19 L3 合作宿主能力边界

状态：已确认，依据用户选择。

## 决定

Lingxi 的 L3 自动纠错采用 **Cooperating Host Capability** 边界。输入法只在目标应用显式提供、可验证的宿主能力时开启 L3；普通 macOS IMK 客户端继续提供 L1 与已授权的 cloud L2，L3 保持关闭。iOS 键盘扩展 v1 不提交 L3。

合作宿主必须提供一组真实事实与操作：

- 文档 identity、revision、当前 cursor/document anchors；
- 对指定 UTF-16 整句范围的 attributedSubstring 精确回读；
- 在 expected text/digest/anchors 仍匹配时，一次性完成整句 replacement；
- 明确成功/失败结果，失败保证零 mutation；
- 将本次 replacement 注册到目标应用原生 undo group，并在原生 undo callback 后向输入法回传事实。

Rust `ProducedSpanLedger`、`ProducedSpanProof`、`validate_l3_result` 和 `mark_replaced` 继续是唯一权限与 proof authority。Swift/provider 不得制造 document identity、revision、absolute range、proof 或成功回执。cloud L3 provider 只返回受限 `typo_only` 相对 edits。

## 边界与理由

公开 `IMKTextInput` 只提供 `insertText`（Void）、selection、marked text、长度和 attributedSubstring 等输入法接口，没有目标应用文档 revision、atomic success/failure 或目标应用 `NSUndoManager` 的公开契约。用 session/client token 哈希、输入法本地序号或输入法自己的 UndoManager 填补这些字段会把未验证事实伪装成 proof，违反隐私与 Rust 权威约束。

因此，普通 IMK 客户端必须 fail-closed。机构自有应用可以实现 Lingxi Host Capability SDK/协议，把真实文本系统事实通过宿主适配器传入；其能力未通过 probe、回读、写入确认或 undo 回调时，L3 admission 关闭，原文保持不变。

## 交付范围

本决定允许先交付：

1. 任意受支持 IMK 客户端的完整 L1；
2. 经过独立 cloud scope、Keychain、origin、脱敏、隐私和取消门禁的 L2；
3. 合作宿主中的 cloud L3 完整回路：sentence ledger → unique scheduler/provider → Rust validator → host atomic receipt → `mark_replaced` → native undo callback。

它不允许把普通 IMK 的 `insertText(replacementRange:)` + 回读称为 atomic replacement，也不允许以测试 mock 作为生产宿主能力证明。

## 验收

- 合作宿主必须有不依赖真实应用的协议测试，以及至少一个真实 AppKit text system adapter 的集成测试；
- provider/FFI 测试确认 API key 不进入 Rust、wire、日志、测试输出；
- 普通 IMK probe 明确返回 unavailable；
- build script 生成并签名可安装 `Lingxi.app`，并在安装前通过 Rust archive、header、manifest、signature 和 clean-tree gates；
- 真实机构宿主安装后才可开启 cloud L3 admission。
