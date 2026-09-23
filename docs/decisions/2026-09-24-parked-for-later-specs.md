# 2026-09-24 停放给后续 spec 的裁决项

来源：2026-09-23 方向修订终审（`../superpowers/specs/2026-09-23-lingxi-direction-revision-design.md` §11 之外的三条建议）。这些不是已定的决定，而是**必须由指定子项目的 brainstorm 在第一轮回答**的问题；宪法 §9 的顺序不因它们改变，不在其他子项目里偷跑。每条裁决后在本文件追加「裁决」行并注明 spec 出处。

| # | 归属 spec | 待裁决 | 为什么现在不定 |
|---|---|---|---|
| P1 | iOS 键盘扩展（私有，§9 第 6 项） | **AI 动态热区与 Track A 的关系**：热区放大依赖「按键级下一字概率」（引擎 spec §2 v2 候选），它要在触控命中判定前拿到；触控路由属 Track A 同步路径，而宪法 §1 规定 AI 永不进入 Track A 同步路径。要定：热区概率是 L1 引擎的同步产物（词图前缀统计，属 Track A）还是 L2 的异步产物（带 generation、迟到即弃、只影响下一击键）；两者对引擎 API 与 iOS 触控路由的要求不同 | 依赖 iOS 触控路由与引擎 v2 接口的设计，都还没有 spec |
| P2 | `lingxi-ai`（公开，§9 第 3 项） | **公开文档的术语表**：L1 / L2 / L3、Track A / B / C、Generation、Intent、Continuation、Edit Transaction、Provider 目前只在私有宪法与架构笔记里有定义；`lingxi-core/` 公开文档提到它们时无处可引。要定：术语表放在 lingxi-ai spec 的一节还是 `lingxi-core/docs/` 独立文件，以及引擎 spec §13 已引用的「Track A」「generation」回指哪里 | 术语随 lingxi-ai 设计定型，提前写会被改 |
| P3 | `lingxi-ai`（公开，§9 第 3 项） | **Scheduler 在「不调系统 API」下如何拿到时间**：宪法 §6 规定全部 Rust crate 不调系统 API、`tokio` 不进任何 crate，而 §6a 第 2 条要求 Scheduler 做 50–500ms 的 debounce 与取消。候选：(a) 宿主经 C ABI 注入单调时间戳（`process(event, now_ms)` 或独立 `tick(now_ms)`），Scheduler 纯粹按注入的时间推进，定时器由 Swift 持有；(b) Scheduler 只输出「下次唤醒需要的延迟」，宿主负责计时并回调；(c) 允许 `std::time::Instant`（不是网络也不是平台 API，但会破坏「宿主换成 CLI 一行不改」的可复现测试）。倾向 (a)+(b) 组合：时间是事件的一部分，Scheduler 是纯状态机，测试可用假时钟逐帧推进 | 与 `lingxi-ffi` 的事件结构耦合；分期 4 的落盘防抖（引擎 spec §8.3「on_commit 后防抖 2 秒」）先遇到同一个问题，**分期 4 的裁决即为先例**，lingxi-ai 沿用而不另起一套 |

追加规则：裁决后在下方追加一行 `- P<n> 裁决（YYYY-MM-DD）：<结论> — <spec 路径与节号>`。

- P3 裁决（2026-09-24）：Rust 层不读时钟、不起线程；时间一律由宿主注入。引擎分期 4 用逻辑 tick（每次上屏加一）做衰减与落盘节奏，宿主看到 `Frame.persist_hint` 调 `Engine::persist()`；lingxi-ai 需要毫秒时由宿主把 `now_ms` 作为事件的一部分传入，Scheduler 是纯状态机，定时器由 Swift 持有 — 宪法 §6「时间由宿主注入」；引擎 spec `lingxi-core/docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` §5.2、§8.3（2026-09-24 修订（分期 4））
