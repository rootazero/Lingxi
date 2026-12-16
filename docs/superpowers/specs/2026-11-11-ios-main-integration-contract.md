# iOS parity 与最新 main 的整合契约

## 2026-11-11 修订

用户已明确要求提交、合并 main、清理分支，并在 main 上 xcodebuild / Device Hub 验证。整合保留 main 的原生分类导航、键盘控制和本机上下文评分，不以选择整份 ours/theirs 丢弃任一侧有效功能。

- iPhone 使用 main 已有的原生分类列表与 push 导航；iPad 保留双栏分类/详情。实际详情使用 parity 的完整 79-ID 功能 owner，而非旧版占位页。Scene 必须向实际导航根注入现有 SettingsModel 和 MainAppVoiceCoordinator，不新建第二套配置/运行时。
- 键盘同时保留 main 的空格“拼/双”标签、原生操作和方案选择，以及 parity 的 AI 候选身份、隐私标点、原子单字段修改和统计日期注入。方案修改以同一原子 mutate 保留磁盘其他字段，不再 load→save；活跃键盘只更新已实际应用的方案，其余设置仍在下次激活读取，不能让 Swift 活跃快照假称 native learning policy 已热更新。
- schemaVersion 2 与 v1 迁移、未来/损坏配置拒绝覆盖，继续遵循已批准 parity 配置契约。main 的 ziranma 此前是不可用的透传值，现在属于真实支持的八方案，不再假称其运行时回退全拼。未知方案不被静默改成已支持值；失败保存保留原文件。旧版占位 UI/二方案测试须迁移到实际功能 owner，不保留已经失真的断言。
- main 新增的本机数字评分 DTO/codec 随已有纯 wire contracts 移入 LingxiAIShared；宏观宿主 AIRequestStamp、AIL2ResultDelivery 及 package-only 构造仍留 macOS AIHostBridge。保留 Local preview 12 / Cloud 8 的独立限制；不让 iOS 或共享模块依赖 macOS 模型实现，不扩大 Cloud 数据范围。
- main 的新增 Rust / 工具输入使此前 current receipt 不能作为整合树来源证明。必须从整合后源码重新 guarded/locked/offline 构建并生成新 receipt，旧验收/coverage/provenance 不改写或复用为新树的证明。

取舍：保留更完整的功能详情与严格 schema 拒绝策略，而不是恢复旧占位页及未知方案静默回退。代价是 main 的早期测试要按已落地的八方案/新配置契约更新，原始报告仍单独保留。设备、权限、真实服务与性能验收仍独立，不由合并或模拟器通过替代。
