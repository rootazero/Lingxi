# 合作 AppKit 宿主 SDK

`apple/macos` Swift package 提供公开 library product **`LingxiHostSupport`**，模块名为 **`HostSupport`**，面向机构自有 AppKit 应用的进程内集成。要求 Swift 6、macOS 26+，沿用本包平台要求。

## 依赖与导入

本地 package 接入示例（路径按实际仓库位置调整）：

```swift
// Package.swift
.package(name: "LingxiHost", path: "/path/to/Lingxi/apple/macos")
// 宿主 target 的 dependencies：
.product(name: "LingxiHostSupport", package: "LingxiHost")
```

宿主代码使用 `import HostSupport`，不是 `import LingxiHostSupport`。该 product 只导出 `HostSupport`，不包含 `InputController`、IMK server 或 Rust FFI；原可执行产品 `LingxiHost` 不变。

## 真实 NSTextView adapter

`LingxiL3HostCapability` 是公开的 `@MainActor` 协议，可自行实现；标准 AppKit 文本视图可直接使用已有的 `AppKitL3TextViewCapability`：

```swift
import AppKit
import HostSupport

@MainActor
func bindCapability(textView: NSTextView, client: AnyObject,
                    documentID: Data, revision: UInt64,
                    session: UInt64, activation: UInt64) -> AppKitL3TextViewCapability {
    let capability = AppKitL3TextViewCapability(
        textView: textView, documentID: documentID, initialRevision: revision,
        session: session, activation: activation)
    LingxiL3HostCapabilityRegistry.shared.register(capability, for: client)
    return capability
}
```

- `textView` 必须是真实编辑文档的 `NSTextView`，宿主保有其生命周期、delegate 和原生 `UndoManager`，启用编辑与 `allowsUndo`。不要以镜像视图、模拟文本或输入法自己的撤销管理器代替。
- **宿主注入**文档身份与初始 revision：`documentID` 必须恰好 32 bytes 且非全零，在同一文档生命周期内稳定；`revision` 为单调 `UInt64`，初始值小于 `UInt64.max`。`session` 与 `activation` 必须为宿主真实的非零会话标识，不能把普通 IMK 临时 token 冒充文档身份。
- adapter 根据真实 AppKit 编辑通知推进 revision，并生成 host-only SHA256 前后文/光标锚点。所有编辑在 MainActor 上遵循 NSTextView 编辑协议；程序化编辑也须发送 `didChangeText()`，不得绕过通知直接修改存储。revision 不保证每次编辑恰好加一，达到上限后能力不可用。
- L3 请求须在原生撤销组关闭、无 marked text、撤销注册可用时进行。delegate 不得在 `shouldChange` / `didChange` 中重入编辑或更换 UndoManager。adapter 提供精确 UTF-16 回读、整句 compare/replace 与真实原生 undo 回调；宿主不能跳过快照/预期文本校验。
- 自行实现协议时，须保留同样的精确回读、快照复核、失败零变异与原生撤销保证；不能满足时返回 unavailable / `nil`。文档身份、revision、范围和 proof 只留本机，不发送给网络 Provider。

## 会话绑定与边界

**宿主应用须自行把 capability 与实际输入会话绑定。** registry 只按当前进程内 client 对象的精确身份查找，不跨进程共享；必须注册实际交给同进程输入集成使用的那个对象。退出、停用、切换文档或 activation/session 换代时先调用 `LingxiL3HostCapabilityRegistry.shared.unregister(for: client)`，再以新身份/会话重建 adapter 与绑定。仅导入 product 或在另一个应用进程注册，不会自动接通系统 IMK 输入法。

普通 IMK client 未显式提供/注册 capability、绑定不匹配或能力不可用时，**L3 unavailable，保持 fail-closed**；L1 与已授权 L2 行为不变。不用 `insertText`、AX 或伪造 undo 补救原子写。

本 SDK 不提供商业鉴权、XPC、attestation 或跨进程代理；registry 注册不是权限证明，也不替代现有 L3 admission / proof 门禁。SDK 不颁发 Rust ledger 权限，不改变 CloudL2 / L3 proof 逻辑。
