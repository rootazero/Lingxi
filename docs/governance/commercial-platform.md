# 商业与平台（暂不生效）

> **本文件已从 `CLAUDE.md` 迁出**（2026-10-20 修订）。当前灵犀项目不做商业化设计，本文件内容仅作历史与设计意图保留参考；CLAUDE.md 不引用、不链接。

---

## 商业与平台（迁自 `CLAUDE.md` §2）

- 只支持现代苹果生态：macOS 与 iOS 16+；Swift 6 严格并发；不背历史包袱。
- 单仓库，当前整体私有、未来整体开源；Rust 代码继续 MIT OR Apache-2.0。官方签名发行、更新支持和 Lingxi Cloud 负责商业化，不以闭源 UI 或目录分界作为商业边界。
- 三档：买断版（本地引擎 + 原生 UI + 端侧 AI）；Pro 订阅（云端意图预测、知识代理、云端语音）；cloud（自带 API 密钥）。
- 买断版端侧 L2 / L3 首选 Apple Foundation Models（macOS 26 / iOS 26+），经 `LanguageModelProvider` 抽象接入；不支持的设备退化为 L1。最低系统不因 AI 提高，AI 能力按设备可用性分层（2026-09-23 修订）。
- 详见 `Lingxi_Architecture_Notes.md`。

---

**备注**：宪法层（`CLAUDE.md`、`AGENTS.md`、`core/CLAUDE.md`）在灵犀项目不开展商业化设计期间不会再引用本文件。恢复商业化设计时需先复审本文与对应 spec，再决定是否回引。
