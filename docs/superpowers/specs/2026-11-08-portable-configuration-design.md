# 全平台 config.json 契约

**状态：** 2026-11-08 用户确认。与 iOS 键盘修复在同一 worktree 实施。

**2026-11-09 修订：** 用户确认 iOS / macOS 均从系统版本 26 开始支持，不兼容 26 之前的系统。此限制不改变配置文件 `version: 1` 或已确认的字段迁移契约；不新增旧系统兼容路径。

**2026-11-09 审查澄清：** macOS 方案控件记录用户的显式选择，未选择方案时 Apply 只修改简拼，不能回写显示用全拼兜底值；显式选择当前显示的全拼也应替换原字符串。iOS 候选设置页以原生分组页脚显示现有读写诊断，失败恢复开关且不覆盖原文件。

## 1. 目标与范围（PRD）

同一份 `config.json` 可在平台之间转移并由各端读取、修改、保存，不因某平台缺少能力而丢失配置。统一格式不等于自动同步或所有平台立即支持所有功能。当前实现覆盖 macOS 与 iOS；未来平台遵守本契约。

## 2. 统一数据契约

- 以现有 macOS 格式为基准：`version: 1`、`inputScheme`、`showPinyinInCandidates`、`cloudApiKey`；其余 macOS 字段名、类型和默认值不变。
- `version` 缺失取 1；`inputScheme` 缺失取 `quanpin`；`showPinyinInCandidates` 缺失取 `false`；`cloudApiKey` 为可选字符串。
- iOS 旧 `schemaVersion` / `scheme` 为只读迁移别名；两种键并存时统一字段优先。两端下一次成功保存只输出统一字段并移除旧别名。不因读取而自动改写文件。
- 新版本号、损坏 JSON、已知字段类型错误不应被静默覆盖。L1 继续使用本地默认配置并报告问题。
- `inputScheme` 的持久化字符串与运行时能力分离。macOS 支持现有 8 种方案；iOS 当前仅使用 `quanpin` / `xiaohe`。不支持的字符串在运行时回落全拼，保存其他设置时保留原字符串；只有用户主动选择方案才替换它。
- 所有未识别字段（包括嵌套对象、数组与 null）在保存时原样按 JSON 值保留；不要求保留空白或对象键顺序。
- 已明确废弃的 macOS AI 配置键继续按现有迁移规则移除，不以“保留未知字段”为由复活。清除 API key 等可选字段也不能被旧文件重新合并回来。

## 3. 架构与系统边界

JSON 文件契约是跨平台事实源；平台保留自己的类型化运行时视图及存储适配器。复用 Foundation JSONDecoder / JSONSerialization 与现有原子保存入口，不引依赖、不搬运 macOS HostSupport 的 AI 或 UI 代码到 iOS，不修改 Rust/FFI。

保存时读取现有对象并验证版本，移除本平台拥有的字段及明确迁移键，再合并本次类型化配置的编码结果。macOS 写入权限收敛为 0600；iOS 保持现有 0600 原子替换。凭据仍只在 config.json，不进日志或 Keychain。

路径和平台授权仍由平台持有；复制配置不授予 iOS Full Access、云端发送或 L3 自动替换能力。当前 iOS 仍不发 AI 网络请求。

## 4. 本次键盘行为补充

- iPhone 不在自绘区域再添加 Globe / abc；系统拥有的底栏不由 Lingxi 重画。空格普通点击保持 Space，长按与 VoiceOver 方案选择仍可达。
- 候选栏拼音开关位于 iOS“候选窗口”，沿用统一 `showPinyinInCandidates`，默认关闭。仅控制候选栏的 panel echo（包括其可访问元素），不更改宿主 markedText、Rust frame、选词或 raw Enter。
- 支持 UIKit `.go`，采用与 Search 一致的空内容自动禁用门；组合中的 Enter 仍交给 Rust，空闲且可用时只插入一次换行触发宿主 action。
- 原生截图为目标，不将 hostless canvas、单元测试或移除两个按钮等同于像素级验收；未实现的系统 Emoji 功能不能放假按钮。

## 5. 取舍与验收

保留两个轻量运行时视图而非强行共享全部 Swift 类型，避免平台依赖倒灌；代价是每个新增共有字段都要有跨端契约测试。不实现文件锁/同步冲突解决，本次处理正常单次保存与平台间文件转移；并发写入后写覆盖的问题不在本次范围。

必须覆盖：旧 iOS 字段迁移；统一字段优先；空/部分配置默认值；未知版本拒绝覆盖；macOS/iOS 未知字段保存；不支持方案的无损保存与用户主动改选；已弃用键删除；API key 清除；候选拼音设置真实控件持久化及渲染/辅助功能；Go 禁用、启用及组合收尾。

验证命令：`swift test --package-path apple/ios --enable-code-coverage`；macOS HostSupportTests；iOS Xcode 设置与键盘测试。所有测试使用临时文件/原始 sample 词库，不读写真实用户 config.json。真实宿主 Safari、系统底栏、设备与像素叠图验收单独列出，未经实测不宣称完成。
