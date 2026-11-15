# iOS 原生键盘续作勘察：界面与操作逻辑

日期：2026-11-15。Lingxi 源码基线：`1df7bb2bb5246f4ab443d77504d4ae01980a836e`。

本轮只做勘察、设计与下一会话交接，不修改产品实现。上一轮九宫格修复已经合入 main；本报告扩展到全拼、双拼、九宫格的字母、数字、符号、emoji、颜文字切换，以及组合串在切换时的生命周期。

## 1. 环境与证据范围

- Xcode 27.2，iOS 27.2 Simulator，iPhone 18 Pro，UDID `CE492DAC-44A0-4953-A567-795F4AA405FF`。
- 逻辑屏幕 402 × 874 pt，截图 1206 × 2622 px，3×；同一 Files 搜索框 `com.apple.DocumentsApp`。
- Lingxi 为上一轮安装的 Debug 构建，来源 `1df7bb2b`；构建细节、二进制证据见[九宫格修复验收](2026-11-15-ios-native-nine-key-ui.md)。本轮没有重新构建。
- 原始截图与 SHA-256 见 [manifest.json](assets/2026-11-15-keyboard-interactions/manifest.json)。保留完整截图，不能通过重排键盘区域掩盖屏幕坐标差异。
- 以下是手工观察到的特定路径，不能外推为所有 iOS 版本、App、宽度的行为契约。全拼、双拼的剩余交互矩阵须在执行计划 Task 1 补齐。

## 2. 原生行为与 Lingxi 差异

| 路径 | 实测原生 | 当前 Lingxi / 源码结果 | 对下一步的意义 |
| --- | --- | --- | --- |
| 九宫格 → `123` | 独立数字布局：1–9，底行标点、0、空格；有“更多” | 复用九宫格九项字面量网格，0 和空格槽位不同，无更多 | 数字面板须独立建模，不能只换九个字符串 |
| 数字 → 更多 | 切到 ¥、°C、%、+、-、/、= 等第二页 | 无对应 action/state | 增加明确第二页与返回，避免把符号页当数字第二页 |
| 数字第二页 → emoji → 拼音 | emoji 返回中文九宫格字母层 | 当前没有统一返回契约；全拼/双拼没有同等 emoji 入口 | 返回目的地明确为当前语言的字母层；不必引入来源页历史栈 |
| 有组合 `mi` → 数字 | 切层后 `mi` 保持 marked | Lingxi `ni` 也保持 marked | 进入数字/符号页本身不结算，保持既有测试约束 |
| 数字页输入 `1` | `mi1` 仍 marked，候选“米1” | 当前 `.literal("1", .raw)` 会先结清 raw，再插入数字 | 这是引擎组合语义差异，不能把前端修复报告成完全一致 |
| 有组合 → emoji | 进入面板即先确认候选；样本 `mi1` → “米1”，尚未选 emoji | Lingxi 只切 `Layer`，`ni` 仍 marked、候选仍在 | 面板进入必须有明确的候选结算操作，失败不进入 |
| 九宫格 → `#@¥` | 完整符号键盘，数字行 + 多行标点，底部“拼音”返回 | 仍九格小面板 | 符号键盘与九宫格字母/专用数字布局分开 |
| 九宫格 → 标点快捷键（空组合） | 本样本立即插入逗号，并在候选区域给出横向标点选择；字母键仍在 | `.punctuation` 直接替换成九项网格，不插入默认标点 | 须复核有组合/重复点击/切回后行为；快捷标点和全屏符号不是同一层 |
| 九宫格 → `ABC` | 本样本进入系统 English (US)，高度、Globe 所选输入法一同改变 | Lingxi `.switchToLatin` 是内部中英切换 | 保留项目已有内部中英契约，不能用“下一输入法”伪装指定英文 |
| emoji 面板 | 系统网格、搜索、分类栏、删除、返回 | 仅九个 emoji，仍套九宫格中文辅助键 | 下一步做可用的内部面板与分类/分页/返回；完整系统 emoji 库另计 |

证据路径：

- 数字与返回：[数字页](assets/2026-11-15-keyboard-interactions/native-nine-numbers.png)、[更多](assets/2026-11-15-keyboard-interactions/native-nine-number-more.png)、[emoji](assets/2026-11-15-keyboard-interactions/native-nine-emoji.png)、[返回字母](assets/2026-11-15-keyboard-interactions/native-emoji-return.png)。
- 组合生命周期：[原生 mi](assets/2026-11-15-keyboard-interactions/native-marked.png) → [进入数字](assets/2026-11-15-keyboard-interactions/native-marked-numbers.png) → [数字仍组合](assets/2026-11-15-keyboard-interactions/native-number-after-mark.png) → [进入 emoji 已确认](assets/2026-11-15-keyboard-interactions/native-marked-emoji.png)。Lingxi 对照：[ni](assets/2026-11-15-keyboard-interactions/lingxi-marked.png) → [数字](assets/2026-11-15-keyboard-interactions/lingxi-marked-numbers.png) → [emoji 仍组合](assets/2026-11-15-keyboard-interactions/lingxi-marked-emoji.png)。原生与 Lingxi 的组合文字不同，本组比较结算时机，不比较词库准确率。
- 其他入口：[完整符号](assets/2026-11-15-keyboard-interactions/native-symbols.png)、[快捷标点](assets/2026-11-15-keyboard-interactions/native-punctuation.png)、[ABC 系统英文](assets/2026-11-15-keyboard-interactions/native-nine-latin.png)。

## 3. 源码落点与真实缺口

| 文件 / 入口（以基线为准） | 已确认情况 |
| --- | --- |
| `apple/ios/Sources/LingxiIOSLayout/KeyboardInputState.swift` | language、layer、大小写、字宽已分开；无数字第二页或面板分页状态。`replacing` 保留未传字段，切层不能自动清除 shift/分页 |
| `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift:85` `nineKeyRows` | 所有非字母层仍复用九项网格及中文辅助键。数字/符号/emoji/颜文字没有各自导航与布局 |
| 同文件 `presentedRows`（基线约 178 行） | 非九宫格以及九宫格内部 Latin 的所有非字母层都走 `symbolRows`；将状态设为 emoji 也不产生 emoji 面板。手机全拼/双拼字母底行没有同等 emoji/中英入口 |
| `apple/ios/LingxiKeyboard/KeyboardInteractionRouter.swift:149` action 分发 | numbers/symbols/punctuation/emoji/emoticons/alphabet 都只调用 `replaceLayer`；没有入口结算、候选折叠、滚动与 held shift 清理。中英切换已有 `settleRaw`，不要改成候选确认 |
| `apple/ios/LingxiKeyboard/KeyboardSession.swift:217` `perform`、`:240` `settle` | 已有 raw/candidate 结算实现，candidate 仅通过 literal 前置结算或 space 使用；缺少“仅确认候选，不插入额外文字”的 host command。复用 session，不在 router 操作 text proxy |
| `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift:161` `selectScheme` | 切方案成功后更新配置、取消触摸，但没有显式重置 router 的语言/面板/候选展开。可能新方案还停在旧 emoji/Latin，须用 controller 测试证明并修复 |
| `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift` `make` | 高度与 38 pt 拼音区只由 scheme 判断；九宫格内部 Latin/符号也继承九宫格高度和留白。候选展开只看候选是否存在，换层可能继续盖住新面板 |
| `apple/ios/LingxiKeyboard/KeyboardRootView.swift`、`KeyboardAccessibility.swift` | `layout.keys` 是绘制、命中和 AX 的现有共享入口。所有新导航与面板项均须纳入该集合，不能另画可见但不可点击/朗读的控件 |

已有测试 `languageLayerAndWidthTransitionsAreRealAndLayerChangesDoNotSettle` 明确数字/符号切层不结算；`KeyboardLayerTests.everyLayerKeepsReachableLanguageAndValidNonoverlappingTargets` 只遍历 alphabet/numbers/symbols，并且手机容许只出现 space。它们通过不能证明 emoji 入口、返回或操作逻辑可用。应扩充真实状态路径而非再写一份静态字符串表。

## 4. 几何余差与验证顺序

上一轮同屏测量：九宫格原生首行 y=593 pt，Lingxi y=590 pt；行高同为 47 pt，行距同为 54 pt。26 键既有报告记录约 4 pt 上移。这是未解决差异，不是已证明的 UIKit 公共 API 上限。

先测 controller view、root、window 的屏幕 frame、safe area、实际高度约束与 key frame，再决定修复。若 UIKit 锚住扩展底部，增加内容高度会让 root 顶部等量上移；同时增加行顶距可能抵消。不能直接给 `phoneMetrics` 加 3/4 pt，也不能让绘制、命中、AX 超出扩展边界。

新增面板会改变 header/行数；应在面板状态显式化之后统一测量状态相关高度，避免先微调坐标、随后又被面板重做。

## 5. 公共 API 边界

- [advanceToNextInputMode()](https://developer.apple.com/documentation/uikit/uiinputviewcontroller/advancetonextinputmode())：系统选取下一个适当的已启用输入法，不提供指定 Emoji 或 English 的参数。
- [needsInputModeSwitchKey](https://developer.apple.com/documentation/uikit/uiinputviewcontroller/needsinputmodeswitchkey)：维护系统切换入口，不能拿它替代 Lingxi 的内部面板导航。
- [allowsSelfSizing](https://developer.apple.com/documentation/uikit/uiinputview/allowsselfsizing)：false 由 UIKit 决定尺寸；true 会考虑 `systemLayoutSizeFitting`。本身不证明任意高度能达成目标，也不证明残差不可修复。
- [Custom Keyboard 指南](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html)：以公开扩展能力实现自有键盘。

本机网页工具对部分 JS 文档抓取失败；原文通过 Apple DocC JSON 核对。不要把工具抓取失败推导成 API 不存在。

## 6. 下一轮范围及未验证项

实施入口是[设计](../superpowers/specs/2026-11-15-ios-keyboard-native-alignment-design.md)、[分步计划](../superpowers/plans/2026-11-15-ios-keyboard-native-alignment.md)、[重启提示词](../superpowers/plans/2026-11-15-ios-keyboard-native-alignment-session-prompt.md)。

优先完成所有输入方案可达的面板、进入/返回/结算、候选展开与触摸状态清理，再处理公共布局边界内的余差。继续保留 showPinyinInCandidates 默认 false 与显式 true，拼音消歧选择不受它控制。

未做：本轮没有产品代码修改、构建或新测试；未完成全拼/双拼的原生实机矩阵、440 pt/iPad/深色/高对比/VoiceOver 手工验证。数字混合组合、九宫格 FFI8 的方案/学习归属、选 mi 后变成 `mi'` 且消歧项清空，仍是后端后续项；不能缓存旧候选伪造连续选择。样本 `native-composition-to-numbers.png` 因菜单选择错误排除，没有进入归档证据。
