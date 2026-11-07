# 跨平台边界与构建契约

> 这是 `CLAUDE.md` 与 `AGENTS.md` 中“共享引擎 / platform-only”规则的执行细则。若本文件与代码冲突，先修正本文件与对应 spec，再改代码。

## 不可变边界

- `core/` 是唯一共享语言引擎、词库格式、学习数据模型和 C ABI；macOS、iOS、CLI 都从同一份 Rust 源码与 `core/data/out` 词库构建。平台宿主不得复制或重写 Rust 引擎逻辑。
- 平台 UI、生命周期、输入代理、权限、资源装载和签名属于平台适配；不得进入 `core/`。macOS 与 iOS 不共享 UI 或事件路由。
- `apple/ios/**` 与 `apple/macos/**` 是 `platform-only` 边界；平台专属引擎适配、构建辅助和特殊资源入口必须留在对应目录/target。共享 target 不得编译这些模块，平台 target 通过 FFI 调用公共 ABI。

## 资源契约

- 完整 L1 词库的唯一输入是 `core/data/out/base.lx` + `core/data/out/domain.lx`，对应 NOTICE 文件随包分发。`seed.lx` 只允许作为显式轻量/测试 fallback，不得冒充完整词库。
- macOS 与 iOS 的资源脚本可以复制文件到各自 bundle，但不得生成不同语义的词库或修改 `.lx` 内容；构建 gate 必须校验来源、SHA-256、文件大小和 bundle 嵌入结果。
- iOS 键盘扩展在资源不可用时必须明确失败并保留可诊断信息，不能静默切到空引擎；学习目录不可用只关闭学习，不关闭 L1。

## 构建与签名

- simulator CI lane：复用共享 Rust simulator archive，使用 `CODE_SIGNING_ALLOWED=NO`；interactive simulator lane 使用 Xcode 本地签名，供键盘宿主连接验证。
- device/archive lane：必须显式提供 Apple signing identity、team/profile 或 `xcodebuild` 等价签名参数；未提供时只能报告“未执行”，不得伪造已签名结果。
- 资源 staging 在 Xcode 构建前由受审计脚本完成；不得未经审查加入 Xcode shell-script build phase 或外部网络依赖。

## 变更检查

```text
Rust/core 改动：确认 macOS、iOS、CLI ABI/行为仍共享；
Swift/UI/签名/资源 staging 改动：限定在对应 platform-only 目录；
词库改动：从 core/data/out 重新生成并更新 provenance；
构建改动：同时验证 unsigned simulator 与（有签名输入时）device/archive lane。
```
