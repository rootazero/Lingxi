# iOS 输入法与键盘布局选择设计

## 目的

在 iOS「中文输入」设置中，提供清晰的「全拼 → 26 键 / 九宫格」选择。用户不应依赖空格键长按才能发现九宫格，也不应在设置页看到九宫格时误以为输入法家族状态丢失。

当前 `IOSConfiguration.inputScheme` 同时承担输入法与键盘布局语义：全拼、双拼方案和九宫格都落在该值上；`.nineKey.inputMethod` 为 `nil`，而设置页将 nil 回显为全拼。键盘长按菜单可切换所有 runtime scheme 并保存共享配置，但入口不明显。

## 目标与非目标

- 在「中文输入」的输入法类型下方，仅全拼时显示「键盘布局」控件：26 键、九宫格。
- 持久化模型分别表达输入法家族和键盘布局，统一映射到现有 `IOSInputScheme` runtime 值。
- 旧配置迁移保留九宫格选择；设置页和键盘长按入口修改同一份配置事实。
- 保持 Rust scheme 数值 0–8、协议 key、FFI 结构与引擎行为不变。
- 不改 macOS 设置、Rust 引擎、双拼布局支持或其他输入体验。

## 方案比较

1. 沿用 `inputScheme`，把 `.quanpin` / `.nineKey` 映射成 26 键 / 九宫格。改动较少，但输入法家族和布局仍耦合；现有 `withInputMethod(.quanpin)` 会重置九宫格，继续产生状态分支。
2. **拆分持久化输入法家族与键盘布局（选定）**。配置语义与 UI 层级一致，快捷 scheme 菜单也可更新相同字段；代价是配置 schema 迁移和更广的契约测试。
3. 只改键盘长按菜单。无法提供用户要求的设置路径，因此不采用。

## 配置与迁移

- schema v3 将 `inputMethod`（`quanpin` / `shuangpin`）、`keyboardLayout`（`qwerty26` / `nineKey`）和 `shuangpinScheme` 作为持久字段；解码要求有效的 `inputMethod` 与 `keyboardLayout`，缺失的 `shuangpinScheme` 沿用 `.xiaohe` 默认，未知值报配置错误。
- `IOSConfiguration.inputScheme` 保留为派生 runtime projection，不再作为家族/布局的权威状态；schema v3 只编码 `inputMethod`、`keyboardLayout`、`shuangpinScheme`，不冗余编码 `inputScheme`。映射规则：全拼 + 26 键 → `.quanpin`；全拼 + 九宫格 → `.nineKey`；双拼 → 当前 `shuangpinScheme` 对应的 runtime scheme。
- 切换到双拼时保留已选键盘布局，双拼 runtime 忽略该布局；回到全拼时恢复用户之前选择。布局控件只在全拼下显示。
- `withScheme` 作为键盘快捷菜单入口同步更新家族与布局：`.nineKey` 表示全拼 + 九宫格，`.quanpin` 表示全拼 + 26 键，任一双拼 scheme 表示双拼并更新 `shuangpinScheme`；双拼时保留上次布局偏好。
- schema 1/2 迁移：legacy `ninekey` 且 family 字段缺失或为 null → 全拼 + 九宫格；`quanpin` → 全拼 + 26 键；双拼 scheme → 双拼 + 26 键并保留对应 `shuangpinScheme`。旧配置中显式有效 `inputMethod` 优先，并为缺失 layout 的情况采用 26 键默认；非法 `inputMethod` 仍视为配置错误，不静默回退。schema v3 的 family/layout 字段为权威值；解码不读取 runtime `inputScheme` 字段。
- schema 3 不承诺旧版 iOS 回读；旧版严格拒绝未知 schema。macOS 使用独立配置模型，本次不改变其配置或设置。

## 设置与运行时行为

设置顺序：

```text
中文输入
  输入法类型  [全拼 | 双拼 | 五笔（暂未开放）]
  键盘布局    [26 键 | 九宫格]       // 仅全拼显示
  双拼方案    [现有方案列表]          // 仅双拼显示
```

选择控件通过 `SettingsModel` 保存；成功反馈使用简短状态，不重复说明键盘下次启用时加载。键盘内现有长按方案菜单保留，并通过同一配置模型更新选择，防止设置显示与当前键盘 runtime scheme 分离。键盘布局段控件提供清晰的 VoiceOver 名称和选项标签。

设置状态与诊断只呈现面向用户的摘要：不显示 App Group / Simulator 的绝对路径、Rust owner 或 dictionaryInfo 实现细节、许可证资源探测过程或缺失文件名。保留必要状态，例如「官方下载 · 基础词库与领域词库可用 · 学习存储可用 · CEFR 数据未提供」和「许可证信息暂不可用」；异常仍应说明当前功能不可用，但不展开内部路径或实现原因。其他设置文案不在本次重写范围。


## 验收

- 配置单测覆盖 family/layout 到 runtime scheme 的双向映射、切换时布局保留、双拼方案更新、schema 1/2 legacy 迁移和 schema 3 编码/解码。
- 设置测试覆盖布局控件注册顺序、仅全拼显示、两种布局保存/回显，以及双拼方案现有行为不回归。
- 键盘测试覆盖长按选择九宫格/26 键后共享配置、当前 runtime scheme 与后续激活结果一致；Rust FFI 编码 0–8 不变。
- 按项目约束从 `apple/ios` 包目录运行聚焦测试；不从仓库根运行测试。

## 设计取舍

新 schema 使配置字段表达清楚且避免重复权威值，但旧版 iOS app/extension 不会读取 schema v3。迁移只向前；本变更不增加旧版回滚兼容层。Rust runtime 仍使用现有 scheme，因此后续增加更多布局时需在配置模型映射处扩展，而无需改变 Rust 协议。
