# 2026-09-23 方向修订决定

详见 `../superpowers/specs/2026-09-23-lingxi-direction-revision-design.md`。输入：`../research/架构定位.md`、`../research/AI定位.md`。

| # | 分岔 | 决定 | 一句话理由 |
|---|---|---|---|
| D1 | AI 编排运行时与网络栈归属 | Rust 编排、Swift 传输：编排运行时是 `lingxi-core` 的公开 crate `lingxi-ai`，不联网；模型实现与网络传输由 Swift 闭源实现 Provider 接口经 FFI 回调 | 隐私逻辑可审计，整个 Rust 层保持不联网，云端协议私有 |
| D2 | FFI 机制 | 手写 C ABI 单一边界（cbindgen）：粗粒度 `process(event) → Frame`、固定布局 struct、UTF-8 切片、opaque handle、`deliver(generation, bytes)` 推回 | 一种机制、边界最窄、与 Generation 天然匹配；UniFFI 废止 |
| D3 | 语音 | 识别是平台提供方（`SpeechProvider`），Rust 只管听写文本之后的意图与表达、语音会话状态机、上屏事务 | iOS 扩展无麦克风权限，识别必然在平台侧；与 D1 同一原则 |
| D4 | 子项目顺序 | 引擎分期 4 学习 → `lingxi-ffi` + macOS 薄宿主（只接 Track A）→ `lingxi-ai` + Apple FM 提供方 → 引擎分期 5 → macOS 语音 → iOS | 提供方都在 Swift，AI 层离不开宿主验证；引擎从未在真实宿主里跑过；作废 2026-09-21「AI + 语音先于任何宿主」 |

参考分工：L1 传统引擎参考 librime（BSD-3，只学设计）；L2 / L3 AI 引擎参考 qingjian（GPL，只学设计、不依赖不复制）：`qingjian-neural` 字级 LM 重打分 ≈ `SentenceScorer`，`qingjian-predict` 请求序号 + 防抖 ≈ Generation，`Predictor` 接缝 ≈ Provider 抽象。
