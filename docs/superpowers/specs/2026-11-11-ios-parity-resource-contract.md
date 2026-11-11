# iOS 设置对齐：共享词库与词汇等级资源

**2026-11-11 修订** — 补充 [设置对齐计划](../plans/2026-11-09-ios-settings-parity.md) Task 7/8 与 [资源契约](../../architecture/platform-boundary.md)。

## 构建和授权

- 完整生产包的唯一共享输入：`core/data/out/{base.lx,domain.lx,NOTICE-base.txt,NOTICE-domain.txt,english-words.tsv,emoji-annotations.tsv,NOTICE-emoji.txt}`，以及已跟踪的 `core/data/levels/{levels-en.tsv,NOTICE-levels-en.txt}`。英文沿用 v2、Emoji 沿用 v1。英文同时打包 `core/assets/licenses/{esdb,cspell-software-terms,typos}/LICENSE` 原文（文件名区别三个来源）。不生成替代词表，不新增数据来源。
- 现有 `prepare-ios-resources.sh` 是唯一 iOS staging 入口；延用 `Dictionaries` folder resource 与 `dictionary-manifest.json`。完整构建缺/空/错误格式输入应失败，不得冒充完整包；先验输入再替换已 staging 文件。现有 `--dictionary` 保留显式测试/轻量语义（complete=false），不能继承以前完整包的资源。manifest 记录完整文件集合的大小和 SHA-256；生产 bundle gate 对照每个权威文件验证来源和包内字节。历史 archive/资源审计 receipts 不改；本契约只定义新 staging 的生产输入和当前 bundle gate。
- 主 App 查找嵌入的键盘扩展 bundle；不在 App 内复制第二份。About/词库诊断可显示真实随包 NOTICE/许可；路径存在仅表示已打包，不能当作 native 解析成功或功能已启用。
- **2026-11-11 复审补充：** 完整 staging 和包校验不能把通过头部/列形状的输入当作 Rust 可读。通过现有离线 `lingxi` CLI 增加通用词库验证入口，复用实际 base/domain、English 和 Emoji 加载器（不改引擎热路径或 ABI）；CEFR 保留等级表结构校验。完整 lane 先通过受保护的 `--locked --offline` Cargo 构建本机工具；直接执行 staging 或 bundle 检查缺工具时明确失败并给出构建入口，不自动下载。显式轻量 lane 和 archive-free tooling 测试不引入 Cargo 运行依赖。生产 checker 保持 `python3 -I`，只从确切的仓库脚本路径载入 helper。签名设备归档在报告成功前检查实际嵌入资源的同一来源/哈希契约及签名。

## 运行语义

- `IOSResourcePaths` 统一发现键盘词库目录；键盘 host 与主 App transient statistics host 都将发现的路径交给现有 v5 `IOSRustHostConfiguration` / `RustFFIEngine`。不改 Rust ABI，不在 Swift 实现 TSV 查询、排名或学习引擎。
- English/Emoji 候选使用用户偏好和各自真实可读文件；无文件时关闭该层，不影响中文 L1。内容解析沿用 Rust index，异常或不可用层不产生假候选。CEFR 必须独立于 English 候选开关：既有 FFI 以 `english_path` 的同级 `levels-en.tsv` 为定位约定；当有合法可读的等级文件但英文词表缺失时，允许该绝对位置充当定位参数，但 English 候选仍关闭。不创建假的 English 文件；学习租约、隐私和统计不可用语义维持不变。
- 设置明确区分已打包资源、用户偏好与统计层可用性，不承诺下一次激活前配置会热更新。

## 验证

测试先行：生产 staging 与 bundle 校验须拒绝缺件、空文件、格式不符、哈希/体积/来源漂移；检查轻量模式不会留下旧完整层。以合法小 fixture 证明两个实际工厂接线与真实 Rust 中文、英文、Emoji 候选/偏好；证明英文关闭、英文文件缺失但同目录有等级文件、无学习存储三个统计分支。保留 F10 配置版本信号和 F1 租约。生产包另测实际资源身份；fixture 不能代替发布验证。
