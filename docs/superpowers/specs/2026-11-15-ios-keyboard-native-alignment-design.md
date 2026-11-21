# iOS 键盘原生对齐续作设计：界面与操作闭环

日期：2026-11-15。设计基线：main `1df7bb2b`。依据：[交互勘察](../../eval/2026-11-15-ios-keyboard-native-interactions.md)、[九宫格验收](../../eval/2026-11-15-ios-native-nine-key-ui.md)、[既有内部中英契约](2026-11-11-ios-input-mode-presentation-contract.md)。

## 1. 目标与边界

用户要求继续对齐原生键盘，范围包含 UI 设计与 UI 操作逻辑，明确包括字母、数字、emoji 之间的切换。下一会话从 main 新建 worktree 实施，不在本轮开始产品编码。

本轮续作的完成标准是：全拼、双拼、九宫格均有可达、可返回的字母/数字/符号/emoji/颜文字操作；切换时文本结算准确；候选展开、触摸和临时状态不会穿透；绘制/命中/AX 同源；用同设备、同 App 的原生参照复核布局余差。

前端状态与 session 结算属于本次。Rust 的九宫格算法、FFI8 映射/学习归属、混合数字组合、连续消歧保留单列后端待办，不要求在本次重写。完整系统 emoji 库、系统搜索、肤色长按、贴纸、最近使用同步也不作为本次完成条件，界面不得放空壳入口。

## 2. 方案选择与代价

继续使用 `KeyboardInputState` → `KeyboardGeometry/KeyboardLayout` → `KeyboardRootView/KeyboardAccessibility` 与 `KeyboardInteractionRouter` → `KeyboardSession`，按具体 Layer 显式分派面板。新面板的普通可点击项进入 `layout.keys`，其内容是本地 literal 或导航 action，不伪装成 Rust candidate/pinyin token。

不引入第二套 UIKit/SwiftUI 键盘、状态管理框架、通用插件面板协议或导航历史栈。这样可复用现有安全边界与测试，但内部 emoji 目录须自行维护，且不会自动获得 Apple 私有 emoji 搜索、词库及系统英文输入法的全部能力。若将来需要完整 emoji 产品，再独立设计目录与搜索；不要在当前任务中为它预建网络服务或数据库。

内部中英保留既有 raw 结算契约。原生 ABC 样本切到系统 English (US)，只能作为外观参照，不能覆盖项目内部中英行为。

## 3. 状态与进入/返回契约

保留 language（Chinese/Latin）、scheme（全拼/双拼/九宫格）和 layer 的分离。Chinese 九宫格使用九宫格字母与专用数字布局；Latin 始终用 QWERTY；符号/emoji/颜文字有自己的布局，不因当前 scheme 自动落回九格或 generic symbolRows。

| 操作 | 组合处理 | 进入后的状态 | 返回 / 其他约束 |
| --- | --- | --- | --- |
| 字母 → 数字 / 数字更多 / 完整符号 | 仅切层，不主动结清 | language/scheme 不变，面板页重置 | 字母返回键回当前 language 的 alphabet；数字更多能回数字主页 |
| 数字页 ASCII digit literal（2026-11-16 修订） | 中文组合存在且辅助码未激活时，用现有 `Char('0'..'9')` 进入 Rust 混合组合；与九宫格 `Digit` 拼音键区分 | 更新 marked/candidates，不调用 insertText；双拼显示在 literal 边界重新开始两键解码，并原样显示数字 | 空组合、内部英文、全角字形及其他符号沿用 literal 结算策略 |
| 任意可用面板 → emoji / 颜文字 | 有组合先候选结算，无组合不写宿主 | 成功后进入独立面板，候选应已清空 | 结算失败保留原面板与组合，反馈真实错误，不吞字或偷偷 raw 上屏 |
| emoji / 颜文字选择项 | 已在入口结算，不重复提交旧组合 | 单次 literal 插入、留在本面板 | 返回当前 language 的 alphabet；不回数字第二页 |
| 内部中英切换 | 先结清 raw | language 切换，alphabet，lower，held shift=false | 不调用 `advanceToNextInputMode` 代替内部切换 |
| 系统 Globe / 长按列表 | 按现有 UIKit 转发，不由本地导航插入文字 | 系统选择输入法 | 不能承诺指定 emoji/英文；不能静默重排系统输入法 |
| 快捷方案切换 | 复用 `session.setScheme` 的 raw 结清 | 成功后 Chinese/alphabet/lower，清临时页与展开 | 用户主动选中文方案应离开旧 Latin/emoji；失败保留旧配置和状态 |

2026-11-16 修订：方案选择必须在扩展 root 内绘制浮层，不得创建/展示 `UIAlertController`（实际键盘扩展触发 `_UIApplicationAssertForExtensionType`）。浮层共用选项矩形进行绘制、触摸和辅助功能激活，列出所有方案及取消；成功切换或离开扩展后关闭，失败保留菜单与原配置。菜单显示期间取消底层活动触摸并隔离辅助功能焦点。
| 普通 Return | 维持现有 `.enter` 与宿主 action | raw 语义不变 | 九宫格 composing 的“确认”仍是 `.confirmCandidate` → space；不能混用 |
| 宽度切换 | 保留组合 | 仅 width 改变 | 不因这次整理引入额外结算 |

### 快捷标点

已观察原生空组合点击 `，。?!` 插入逗号并显示横向标点条、保留字母键。本次下一会话 Task 1 补录重复点击、组合中进入与关闭行为，再冻结具体表格并实施。默认采用“快捷入口先按既有标点策略提交一个默认标点，之后标点条项各提交一次”的方向；只翻页/关闭条不得再插入默认标点。

标点条与完整 `#@¥` 符号页分离。标点项是本地 literal，不占用 Rust 候选 ID；实际拼音消歧与标点条不能重叠。若复测发现样本依赖宿主设置，记录条件并采用项目标点结算策略，不添加猜测性状态机。

### 临时状态清理

成功的面板/语言/方案切换后统一收起 candidatesExpanded，清除候选与拼音滚动、held shift、一次性 upper；保留 caps 的策略须在纯状态测试中明确（默认只在内部中英/方案切换重置 caps，普通面板往返保留显式 caps）。width 与持久配置不因导航重置。页面离开后其分页归零。Session 结算失败不得提前修改这些状态。

真正的面板/语言/方案变更要取消活动触摸与 delete repeat，避免按住字母、另一指切 emoji、回到字母后旧 touch up 又提交。先用 RootView 测试重现；优先复用 `cancelTouches`，不预设新增全局 epoch/事件总线。

## 4. 最小实现接口

这些是实施起点；若现有类型更适合，可局部调整并同步设计、计划与测试，不能只改名不更新交接。

- `KeyboardHostCommand` 新增 `case settleCandidate`。`KeyboardSession.perform(_:nowMs:)` 复用现有 `settle(.candidate, engine:nowMs:)`，不调用 `.literal("")`、不重复 space、不在 router 直接访问 proxy。无组合时无副作用；结算后仍有组合时沿用 `.compositionNotSettled`。
- `KeyboardInputState.Layer` 增加 `.numbersMore`；本地 emoji/颜文字使用少量分页时增加 `panelPage: Int`，用现有 `replacing` 维护；只在面板 owner 依据实际目录约束页码。无“上个系统输入法”字段。
- `KeyboardKeyAction` 增加对应 `.numbersMore` 和 `.panelPage(Int)`（如确需本地分页）。返回继续用已有 `.alphabet` / `.numbers`，避免重复命名同一操作。
- router 内使用一个承担真实行为的私有 `transition(to layer: KeyboardInputState.Layer, nowMs: UInt64) throws(KeyboardSessionError)`，集中入口结算与成功后清理；不要抽象成多层导航服务。scheme 成功的清理复用相同规则。
- `KeyboardPanelCatalog.swift` 仅在本地 emoji/颜文字目录需共享时新增于 `Sources/LingxiIOSLayout`，包含稳定 value/可读 label/分页标题。使用原创整理的 Unicode 字符与本地标签，不复制 Apple 私有数据；不引入依赖或磁盘历史。
- 常规面板按 `Layer` switch 放入 `rows`，保持 `layout.keys` 作为唯一命中/AX 集合。快捷标点若位于 header，可增加 `panelKeys: [KeyboardKeyLayout]` 并并入 `keys`；绘制、触摸、AX、clip 同时接入，不用 pinyinChoice token 冒充。
- `KeyboardLayout.phoneContentHeight(canvasWidth:scheme:inputState:)` 以默认 `.init()` 保持旧调用可迁移；内部由同一面板选择规则决定 header/行高/总高。controller 传 router.inputState，并在每次成功状态变化后同步单一高度约束。仅当测量证明各面板应同高才共享值。

## 5. 布局与可操作性要求

1. **九宫格字母**保留已修复五列、横向消歧、单个跨行确认 hit/AX target。专用数字页将 0/标点/空格和更多放到实测对应位置；完整符号页独立，不沿用九项模板。
2. **全拼/双拼/内部 Latin**具有不依赖切系统键盘的数字、emoji、内部语言入口；2026-11-16 用户确认：手机 26 键 alphabet 底行直接按 `123 → emoji → 空格 → 回车/搜索` 排列，不能仅通过数字面板到达 emoji。新增按键进入共享 `layout.keys`，其绘制、命中和辅助功能几何保持一致。已有长按方案菜单、Globe 入口保留。
3. **emoji/颜文字**有实际 Unicode 内容、可读 AX label、分页/类别导航、删除和明确字母返回。第一版可用有限本地目录，展示范围必须真实；没有搜索实现就不画搜索框。多标量 emoji 作为一个完整 String 提交，删除仍走正常宿主删除。
4. **候选展开与 header**随面板正确显示/隐藏，不能遮住导航。showPinyinInCandidates 默认 false；已保存 true 保留；可点击 mi/ni 消歧不是可选输入回显，不能一起隐藏。
5. **高度**先统一面板模型，再定位九宫格约 −3 pt、26 键约 −4 pt 余差。记录 `screenY = rootScreenY + localY` 及 root bottom，拒绝盲加偏移；键面、命中、AX 都在实际 root 内。

## 6. 验收与优先级

P1 是入口可达、返回明确、结算不丢字/不重复、候选/触摸状态清理、每层正确渲染。P2 是数字/符号/标点面板结构与字体、分隔线、材质及屏幕坐标对齐。先保证每条路径能真实完成，再处理细节，不能用截图取代操作验证。

自动化覆盖：

- pure layout：quanpin/xiaohe/nineKey × Chinese/Latin × 每层；真实入口、返回、导航、非重叠命中、AX 共享集合、402/440 pt、代表性 iPad 与 unsupported fallback。
- Session/router：idle/composing/结算失败，数字保留组合、emoji/颜文字入口确认、中英 raw、ordinary Return raw、单次 literal、页码复位、width 无额外结算。
- Root/controller：候选展开后切层、持有触摸后切层、delete repeat、快速方案切换、重新激活、动态高度；严格保持宿主文字、marked text 和 frame 一致。
- 手工：同一宿主逐步走字母→数字→更多→emoji→返回、符号→返回、中英往返；至少九宫格与一种 26 键完整截图，全拼/双拼路径都真实操作；深色/高对比、VoiceOver、440 pt 与代表性 iPad 记录实测或明确缺项。

后端差异不能作为跳过前端闭环的理由；若数字混合组合仍不同，验收报告明确写“界面切换已完成，数字组合语义待后端”，不得宣称全原生一致。几何余差若未能在公开扩展边界内解决，给出实际测量、尝试与剩余值，先交付可用交互。
