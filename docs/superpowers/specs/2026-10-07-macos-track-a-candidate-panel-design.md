# macOS Track A 候选窗布局与快捷键修订设计

- 日期：2026-10-07
- 状态：设计稿，待用户书面审阅
- 范围：macOS Track A 候选窗的横竖布局、候选窗口显示策略与快捷键
- 基线：`docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md`
- 交流/文档用中文；标识符、类型名、命令、提交类型用英文

## 1. 背景与目标

当前候选窗使用单列固定行布局，宿主默认从 Rust FFI 请求 9 个候选。真实截图显示该布局与 macOS 系统简体拼音的横排候选体验有明显差距：面板过窄，候选数量固定，长短候选没有根据可用宽度重新排列。

本修订的目标是：

1. 默认使用横排候选窗，并允许用户在 `UserDefaults` 中切换横排/竖排。
2. 横排使用固定面板宽度，候选数量由候选文本实际宽度和可用空间决定。
3. 横排支持收起为一行、展开为最多五行。
4. `Tab` 只移动候选高亮，不提交文本。
5. 保持 Rust 只负责候选生成、绝对下标、分页、高亮和 generation；macOS 排版状态只存在 Swift 宿主。
6. 为后续真实验收提供可复现的键盘、窗口、显示器、外观和安全输入矩阵。

本修订不增加设置窗口，不引入 SwiftUI 或第三方 UI 依赖，不改变候选排序算法，不引入 AI、语音、网络或 iOS 代码。

## 2. 设计选择

### 2.1 采用宿主布局状态

候选文本和候选的绝对下标由 Rust FFI 帧提供。Swift `CandidatePanelController` 根据 `FrameSnapshot`、方向、展开状态和主题计算单元格矩形。Rust 不知道行、列、面板宽度、像素、屏幕或 macOS 外观。

候选窗口上限从当前 9 调整为 45，计算方式为五行乘以每行最多九个候选槽。Swift 可以在一个 FFI 帧中完成收起和展开；当 Rust 的完整候选总数超过 45 时，`Tab`、方向键或翻页事件仍通过 Rust 的绝对下标和分页状态推进。Swift 只维护当前 FFI 窗口内的显示视口，不复制或重排候选的语义顺序。

采用这一方案的原因是它只扩大现有帧窗口，不把 macOS 的排版概念写入 Rust，也不需要为折叠状态增加 C ABI 字段。Rust 仍是高亮和候选绝对下标的唯一真相。

### 2.2 不采用的方案

- 让 Rust 直接返回“第几行、第几列”：会把平台视觉布局泄漏到平台无关层，并使 iOS 适配器承担 macOS 规则。
- 每次展开时重新创建 Rust bridge：会破坏当前会话状态、generation 和学习状态，也会让快捷键路径变得不可预测。
- 为候选窗加入动态网络或 AI 请求：违反 Track A 的同步和离线约束。

## 3. 布局配置

新增 Swift 值类型 `CandidateLayoutPreferences`，由 `UserDefaults` 读取：

| Key | 值 | 默认值 | 约束 |
|---|---|---|---|
| `com.lingxi.inputmethod.candidateOrientation` | `horizontal` / `vertical` | `horizontal` | 非法值回退为 `horizontal` |
| `com.lingxi.inputmethod.candidateHorizontalWidth` | `Double`，单位为 logical point | `420` | 读取后限制在 `280...800` |

本阶段不提供设置窗口。宿主启动时读取配置；配置变化在下一次候选组成开始时生效。`defaults` 命令可用于真实验收和自动化测试。配置读取不进入 Rust FFI，不影响引擎状态。

常量：

- `maximumCandidateWindow = 45`
- `collapsedRows = 1`
- `expandedRows = 5`
- `verticalVisibleRows = 9`
- 横排默认宽度 `420` logical points

## 4. 候选布局算法

### 4.1 横排

横排面板宽度固定为 `candidateHorizontalWidth`，不随候选个数变化。面板高度由 preedit、候选行数、inset 和行间距计算。

每个候选单元格包含：

- 当前候选的绝对序号标签；
- 候选文本；
- 左右内边距。

在一行中按候选顺序依次放置单元格。若下一个候选完整放入后超过可用宽度，则换到下一行；收起状态最多一行，展开状态最多五行。候选文本不得被拆开到下一行。单个候选宽于可用内容区时，在内容区内以尾部省略显示，但仍保留它的绝对候选下标和点击命中区域。

收起和展开只改变 Swift 的显示行数，不改变 Rust 的候选顺序、候选文本、highlight 或 generation。展开状态下当前高亮必须滚入五行可见区域；收起状态下当前高亮必须滚入第一行可见区域。

### 4.2 竖排

竖排保持一列候选，面板宽度由最长可见候选和主题 inset 决定，显示窗口最多为 9 行。候选超过可见行数时，Swift 的显示视口跟随 Rust 帧中的绝对 highlight 滚动。竖排不响应横排专用的折叠/展开命令，避免把 `[`/`]` 变成竖排中的隐含分页语义。

### 4.3 视口与绝对下标

`FrameSnapshot.candidates` 的第 `i` 项绝对下标为 `windowStart + i`。Swift 的布局视口只能选取该范围内的连续候选；不得根据文本重新排序或生成候选。

点击、AX element、数字标签和高亮都使用绝对下标。点击换行后的候选必须仍然产生同一个绝对 `.select(index:nowMs:)`。当 highlight 不在当前局部视口时，视口移动；当 highlight 超出 FFI 窗口时，先由 Rust 的 `moveSelection` 发布新帧，再由 Swift 重新布局。

### 4.4 面板定位与主题

面板定位继续使用 `CandidateGeometry.placement`：优先光标下方，不足时放到上方，再钳制到目标显示器的 `visibleFrame`。固定宽度不改变定位算法。

面板继续使用 `CandidateTheme` 的浅色/深色背景、文本色、高亮色、圆角、阴影和 Reduce Motion 设置。主题变化只重新绘制，不改变候选顺序、布局方向或高亮绝对下标。

## 5. 快捷键语义

`SemanticEvent` 增加两个宿主私有事件：

- `candidateCollapse`
- `candidateExpand`

这两个事件只能在 Swift 宿主内部消费，禁止编码为 Rust FFI 事件。`SemanticEvent` 仍保持 `Equatable`、`Sendable`；Rust bridge 对它们没有可达调用路径。

`KeyEventNormalizer` 新增以下规则：

| 条件 | 结果 |
|---|---|
| 有组成、无修饰、Tab | `.moveSelection(delta: 1, nowMs:)` |
| 无组成、无修饰、Tab | `.passthrough` |
| 有组成、无修饰、`[` | `.candidateCollapse` |
| 有组成、无修饰、`]` | `.candidateExpand` |
| 竖排中的 `[` / `]` | 由面板忽略并交还目标应用 |
| 带 Shift/CapsLock/Cmd/Ctrl/Option/Fn 的上述按键 | `.passthrough` |

`Tab` 不调用选择、不提交、不写 marked text；只经过现有 Rust `moveSelection` 路径更新高亮。到达最后一个候选时由 Rust 的边界钳制规则处理。`Shift+Tab` 保持交还目标应用。

`InputController` 在调用 Rust bridge 前截获候选窗私有事件：

- `candidateCollapse`：若当前为横排且已展开，则收起并刷新面板；否则不消费。
- `candidateExpand`：若当前为横排且已收起，则展开并刷新面板；否则不消费。
- 其他语义事件保持现有 bridge 路径。

`hide()`、Escape、Space、Enter、输入组成结束或客户端切换时清除展开状态。单个字符导致的 frame 更新不清除展开状态。

## 6. 生命周期、隐私与错误处理

- 词库加载、候选生成和候选窗口上限仍由现有 HostConfig/Rust FFI 负责；布局配置读取失败时使用默认横排，不显示错误提示。
- `UserDefaults` 中的非法方向、NaN、无穷或越界宽度回退到安全默认值。
- 安全输入场景继续禁止显示候选窗、读取敏感上下文或消费不应消费的客户端文本；真实安全输入验收必须记录系统是否交还按键。
- 面板显示失败、目标屏幕消失或窗口定位失败时，宿主仍保持输入状态，下一帧可重新定位；不 panic、不调用 `fatalError`、`try!` 或 `as!`。
- Rust 仍不读时钟、不联网、不调用 Apple API、不创建线程或 timer。

## 7. 测试与验收

### 7.1 Swift 单元测试

新增或扩展：

- `CandidateLayoutPreferencesTests`：默认值、合法方向、非法方向、宽度限制和 `UserDefaults` 隔离。
- `CandidateLayoutTests`：短候选与长候选的动态装箱、固定横排宽度、收起一行、展开五行、竖排九行、绝对下标、局部视口滚动和超宽文本截断。
- `KeyEventNormalizerTests`：Tab、`[`、`]`、无组成、Shift/CapsLock、Cmd/Ctrl/Option/Fn 和边界组合。
- `BridgeTests`：Tab 产生 `moveSelection`，候选私有事件不进入 FFI，候选点击仍使用绝对下标。
- 现有 `PanelGeometryTests`：固定宽度下方/上方定位、窄屏钳制、多显示器 visible frame。

### 7.2 构建门

在 worktree 中运行：

```sh
cargo test --workspace --manifest-path core/Cargo.toml
swift test --package-path apple/macos
swift build --package-path apple/macos -c release
bash -n apple/macos/Scripts/build-input-method.sh
git diff --check
```

任何涉及 Cargo 的命令仍先按仓库资源规则检查约 4 GiB 门槛，并串行执行。

### 7.3 真实 macOS 矩阵

安装真实 bundle 后，在 TextEdit、Terminal、Xcode 和浏览器分别记录：

- 全拼输入与 marked text；
- 数字候选选择、Space、Enter、Backspace、Escape；
- 上下移动、PageUp/PageDown、Tab；
- `[` 收起和 `]` 展开五行；
- 长候选与短候选混排时的候选数量变化；
- 全屏 Space、多 Space、多显示器和 HiDPI；
- 浅色/深色模式；
- 安全输入场景；
- 候选窗位置、高亮、点击选择、AX 内容和 Retina PNG。

每张截图记录 macOS 版本、显示器分辨率与 scale、目标应用、输入内容、布局方向、展开状态和采集时间。没有真实输入事件或系统状态证据的项目保持未完成，禁止用 mock 截图替代。

## 8. 实施顺序与文件边界

1. 新增 `CandidateLayoutPreferences` 与纯布局计算类型。
2. 扩展 `SemanticEvent` 和 `KeyEventNormalizer`，先补失败测试。
3. 调整 `InputController` 的宿主私有事件路由。
4. 将 `CandidatePanelController` 从单列行布局改为横排/竖排布局和局部视口。
5. 将 Track A 默认 FFI `pageSize` 调整为 45，并更新相关测试固定件。
6. 运行 Swift/Rust 构建门和字面禁止模式扫描。
7. 安装 bundle，按 §7.3 完成真实矩阵和截图记录。
8. 只有真实验收矩阵完成后，才更新 Task 5 的完成状态。

实现不得触及 AI、语音、iOS、设置窗口、Rust 候选算法或第三方依赖。

## 9. 设计自审结论

- 占位符扫描：无 `TBD`、`TODO` 或未决定的实现项。
- 一致性：候选窗口上限 45 与横排五行、单行最多九个槽一致；竖排使用 Swift 局部视口，不会把 45 项全部绘制成超高面板；Rust 继续只处理绝对候选空间。
- 范围：本设计只涉及现有 macOS Track A 宿主的候选窗和按键归一化，设置 UI、AI、语音、iOS 仍明确排除。
- 歧义：`[` 明确为收起，`]` 明确为展开；Tab 明确只移动高亮；“用户可配置”明确为本阶段 `UserDefaults` 契约。
- 失败路径：非法配置回退默认值；布局或定位失败不影响 Rust 引擎状态；真实验收缺证据时保持未完成。
