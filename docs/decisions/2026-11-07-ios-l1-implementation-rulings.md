# iOS L1 实施裁决留档

日期：2026-11-07。此为 controller 在已批准 iOS 实施计划中的裁决记录，不是新产品范围或验收豁免。设计事实以 [iOS spec](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md) 和 [输入行为 v2](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md) 为准；实施流程见 [plan](../superpowers/plans/2026-11-06-ios-l1-keyboard-implementation.md)。最终验证的证据层级见 [验证对账](../eval/2026-11-07-ios-l1-final-verification.md)。

以下按本计划 ledger 中 `Ruling:` 的存放顺序完整列出 32 条（尾部包括较早的历史记录，因此不宣称这是时间顺序）。同一事项的设计、文档职责与验收证据裁决分别保留，不因相似而隐去。实现代码和各提交仍由 git 记录；本表保存不能只靠临时会话恢复的取舍与代价。

| # | 裁决与理由 | 若判断错误的代价 |
|---|---|---|
| 1 | Task1 前将已批准 spec/plan 纳入分支：工作树起点早于这些文档，不能让它们留在未跟踪区而绕过审查。 | 多一次文档提交，无产品代码影响。 |
| 2 | 使用标准 Xcode project 管 App/extension，配合本地 SwiftPM 测试纯值、布局与 FFI；不强行把 macOS target 改成跨平台 UI。 | 两套工程清单需要维护，包集成可能返工。 |
| 3 | 可为设备内 App Group 设置共享声明 RequestsOpenAccess；文案必须诚实，关闭后保持本地 L1 与无学习存储降级，不构造网络路径。 | 系统权限提示可能引发顾虑，须调整授权体验而不能削弱离线 L1。 |
| 4 | 替换主 App 占位设置 UI 时修正常规 launch metadata，并支持 iPad App 各方向；键盘首批仍仅竖屏。 | 设置 App 增加基础自适应工作，不扩展键盘方向范围。 |
| 5 | Return/Search enablement 遵守原生 hasText/enablesReturnKeyAutomatically；不能把 nil context 当空文本，或禁用全部空 Search。 | 小范围 resolver/context API 和测试调整，不改引擎语义。 |
| 6 | 保持 canonical ABI 的 sessionID，以 Swift host epoch 加候选 identity 拒绝引擎重建后的旧点击；不能假定 core sessionID 唯一。 | 多一个 token 字段和针对性路由测试，不修改 Rust。 |
| 7 | 具体 RustFFIEngine/真实 native smoke 允许 Swift 编译条件 `os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS`；默认 SwiftPM 仍不依赖 archive，iOS 始终编译真实后端。 | 多一种明确的 smoke 运行方式，存在漏跑风险，须由 gate/报告区分。 |
| 8 | Task3 的降级诊断文案修正带入 Task4，在 activation 可见时共同验收，并加小鹤保存失败回归。 | Task4 多一处相邻 Shared/App 测试变更，纳入该任务审查。 |
| 9 | 紧凑/完整定义为实际采集的四行/五行 docked iPad 变体，不以 floating/split 冒充两布局。 | 仍需设备校准布局常量与选择条件，不改输入语义。 |
| 10 | KeyboardReturnAction 放入纯 Shared 值层，UIKit action resolver 留在扩展，避免纯布局依赖 extension。 | 一处小型值类型迁移，不改 Return 行为。 |
| 11 | Task6 先提出 Shift/Caps/Latin/数字符号/settlement/Tab/展开的精确映射，再定 spec、做 TDD；不能盲目把所有可见字符转给 Rust `.char`。 | 多一轮聚焦映射和带日期 spec 澄清，不重写引擎。 |
| 12 | 屏幕 Shift 为一次性大写，项目定义 300ms 双击 Caps；按住 Shift 临时生效，Caps 只影响字母；切语言先 raw settlement 再复位 case/layer。 | 增加状态/几何校准与测试，macOS 不改。 |
| 13 | raw 敏感字面/语言切换只发一次 Rust Enter，普通中文标点只发一次 Space；若仍有 partial composition，拒绝追加字面并返回 compositionNotSettled，不循环提交/重置。 | partial 标点需要用户再操作一次，不能猜测提交。 |
| 14 | 智能半角复用未改动的 Foundation-only AsciiStructureContext，明确引用入 extension/Xcode tests；布局只收值快照与 auto/half/full 动作，不复制 classifier。 | 少量 target wiring 与 macOS 目录源路径耦合，不加新包。 |
| 15 | idle Tab 由 Session 插入制表符，组合中 Tab 导航 core 候选；完整 iPad 组合数字保留原 token；展开为共享几何裁剪的 row-major 真候选面板并保留底部/系统退出。 | 增加纯布局/可访问性测试，后续仍需原生视觉校准。 |
| 16 | 每任务由一位 fresh 独立 reviewer 同时给 spec/quality verdict；不再叠加 generic `/review` specialist/adversarial/QA army，Task8 另保留全分支审查。 | generic `/review` 完整 contract 不执行/不宣称完成，具体缺陷仍必须修复和限定复核。 |
| 17 | Globe 每手势只走一条系统路径指不额外 advance，不是只回调一次；public list 路径必须收到真实事件全生命周期。 | 多一点触点生命周期记录和 hostless 测试，系统手势体验仍需已安装键盘验证。 |
| 18 | 不增加 64pt 错误 band/总高度；现有候选区域内预留纯模型诊断区，仅缩候选 viewport，保留原 frame/order/identity、键/系统退出和全部候选触控/VoiceOver 可达性。 | 诊断显示时同时可见候选更少，需组合 viewport/a11y 测试；不挤宿主内容或画不可读覆盖层。 |
| 19 | Task7 worker 提交代码/测试/持久图像与 metadata；worker Markdown 角色受限时，controller 在 Git yield 后追加 evaluation/setup prose，单独 docs 提交并纳入同一 Task7 review。 | 多一次文档提交与职责交接，无隐藏验收结论。 |
| 20 | 布局采用真实受限 keyboard-canvas 宽度与局部 safe-area；host portrait 独立表达，availableHeight 是局部键盘高度，不借屏幕 safeArea.top，也不以键盘宽高比判方向。 | Task6 集成前做小范围 traits/坐标 API 校正，不改 Rust。 |
| 21 | Task5 worker 只写代码/测试/持久证据；原生基线 prose 由 controller 在 yield 后依据证据独立提交，不能要求 worker 绕过写入拒绝。 | 文档提交及 review range 增加，产品代码不受影响。 |
| 22 | 纯布局可收候选标量 content offset/可选实测文本宽度，使视觉、hit testing、a11y 使用同一裁剪几何，不由 UI 单独平移。 | Task6 handoff 多一处小型布局 API 调整。 |
| 23 | Task7 追加 Task5 持久原生基线报告，不重建/覆盖已有原生来源。 | 报告组织可能调整，不允许数据丢失。 |
| 24 | 区分 fake boundary fixtures、真实 Rust/UIKit/UI 集成、已安装扩展/设备三个证据层；canonical 小鹤/全拼必须复用合法真实 archive/sample。 | 多一些集成 wiring，不改变 core。 |
| 25 | `--simulator` 选定自动化可返回成功，但必须显式保留硬件/iOS26/视觉/性能待验状态，任何选定失败仍须非零。 | 文档与最终报告持续区分层级，不能制造 shipping green。 |
| 26 | Cargo 使用已有 macOS 双锁顺序 cargo.lock → cargo-build.lock，而非只取 core 文档中的单锁，再在锁内执行实际内存门禁。 | 增加锁竞争，不改 Rust 行为。 |
| 27 | Rust handle 可变方法运行于 MainActor，与键盘同步 UI/session 所有权一致。 | 若实测延迟要求，后续可能调整 executor，但不得分叉语言语义。 |
| 28 | 学习存储可选，App Group 不可用不阻塞 L1；必须如实显示设置/学习降级。 | 降级时设置不同步、学习不持久化。 |
| 29 | proxy abstraction 按实际 iOS27.2 SDK 的 unmarkText/documentIdentifier/Void 写入能力设计；Globe 属 controller 而非 proxy。 | 聚焦 adapter/测试调整。 |
| 30 | 键盘用单画布、值按键、固定气泡池，不为每键建立 UIView/UIControl。 | 手工 drawing/a11y 工作增加，但共享几何不分裂。 |
| 31 | Task2 前只将未发布 feature branch rebase 到当时本地 main，纳入缺失的 core 学习提交；不修改 main。 | 本地 feature 提交 hash 改变，缓存可能重建。 |
| 32 | Task5 数值几何前先取得真实 iOS27 原生证据；若 compact 必须是范围外 floating/split，则先解决范围冲突，不能编造几何。 | 多一次原生采集与可能的范围澄清，Tasks2–4 不受影响。 |

## 2026-11-07 最终全分支审查后的补充裁决

审查实际覆盖 `d8f8cc98..276b6a85`，Spec **Issues found** / quality **Needs fixes**，whole-branch **NOT READY**。共 7 项 Important，无 Critical；其中原生差异与未执行设备验收不是文档留档即可修复的源码问题。其余 5 个具体缺陷连同以下待判断行为，进入同一轮 final-fix/scoped re-review，不再启动第二轮广泛全分支审查。完整行为契约先更新 [spec §7.9](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md#79-最终审查后的宿主行为澄清)。

| # | 裁决与理由 | 若判断错误的代价 |
|---|---|---|
| 33 | 给既有语言键增加长按方案选择与 VoiceOver 等效动作；普通语言点击不变，不再增加底部表面或挤占 Globe。由 Session 安全切换，保存到 activation 返回的 effective store；保存失败保留本次有效选择并真实提示。报告提到可复用的 `KeyboardSession.switchScheme` 实际不存在，当前只在 bridge 存在 `setScheme`，故需新增窄 Session 接缝。 | 多一个原生菜单呈现/路由与配置失败测试；内存降级不能保证重建后仍是该方案。 |
| 34 | 使用已有 selection-intent ABI 表达主动选择，与 11-05 输入规范一致；普通默认 Space 被动，Swift 不复制学习算法。 | 增加意图传递及真实 FFI 对照测试，但不改 Rust 或 canonical header。 |
| 35 | Delete 按下先删一次、Swift 可取消调度连删、释放不加删；500ms/50ms 仅初始项目策略，原生时序仍待采集。按移出/取消/生命周期/上下文停止，单一重复循环避免多触点加速。 | 触控状态和测试时钟更复杂，时序仍可能经原生采集调整，不能据此声称行为等同。 |
| 36 | 对 declined partial-prefix visibility，保留既定 markedText 排除 committed segments；通过键盘内 panel echo 在有候选时呈现仍未提交的前缀，不提前写文档。 | 候选区域需增加非候选几何/辅助功能，局部可见候选更少，仍必须全部滚动可达。 |
| 37 | 对 declined overlapping one-shot，按成功文字动作接受顺序消耗一次大写，保留物理字母和真实 held-Shift chord；语言/层改变不重定向旧触点。 | 增加两触点、Caps、held-Shift、失败不消耗与接受次序测试，不再可直接复用陈旧 glyph 动作。 |
| 38 | 对 declined focus-spanning ordinary contacts，文字触点/重复删除绑定 epoch，发现上下文变化后在任何新文档写入前拒绝旧动作；增加 hostless transition 回归但保留 installed-host 待验。 | 多一条 stale-input 接缝与取消路径，须避免破坏 Globe 真实事件及合法兄弟触点。 |
| 39 | 对 declined identical/unknown context，坚持 64 字符有界证据局限；不扩大读取、不据相同/未知状态伪证全部宿主编辑安全。 | 无法证明所有宿主的任意编辑，必须在产品声明和真机矩阵中持续保留限制。 |
| 40 | 对 declined additional Return/number-email layouts，保持现有 unsupported 安全降级，首批不顺便增加 done/go/send 或新布局。 | 这些宿主类型不能获得完整输入体验，不将其记成额外已支持场景。 |
| 41 | 一轮集中修复完整 finding list；原生项仅修已有证据支持且不违背 L1 范围的部分。V1–V6 与设备验收不因 spec 澄清、hostless 测试或 scoped code approval 自动关闭；需要新权限的设备/runtime 操作不派 worker 绕行。 | 本轮可能仍不能达到产品完成/合并条件，但不能以假预测词、未实现按钮或验收豁免换取 green。 |

## 一次 scoped re-review 后的残余处置（2026-11-07）

原 reviewer 已完成约定的一次 scoped re-review：`276b6a85..657a14c6`，Spec **Issues found** / quality **Needs fixes**，whole-branch **NOT READY**。实际报告确认 F4/F5/F7 与 D1/D3 的限定实现已解决，F1/F6/D2 仍有三项具体源码缺陷，另有 F2 原生要求与 F3 外部验收阻塞。controller 对三项源码路径作有限核实后接受发现；不会以“一轮已结束”为由将可修复错误判为通过，也不再启动另一轮广泛/独立审查循环。

| # | 裁决与理由 | 若判断错误的代价 |
|---|---|---|
| 42 | 交回原实施 worker 定点纠正 D2：复用完整当前字母 action 映射，而非只对 captured `.literal` re-case；中文 one-shot 消耗后应回到 Rust composition，反向 pending `.input` 也需反映当前 case。保留物理键/held Shift、epoch、语言/层及候选 token 约束。 | 增加中文/Latin 释放顺序、大小写改变和策略直通测试；若仅改 glyph 会继续绕过核心组合。 |
| 43 | F1 的语言菜单入口统一覆盖 rows + bottom actions，按现有可命中 key 集合定位，并测试 phone/compact mini/compact 11/full iPad 的真实入口。 | 多 profile 回归不能代替实际 iPad 或已安装扩展的原生菜单验收；不得增加新按钮弥补遗漏。 |
| 44 | F6 采用语义准确的有界可见摘要/完整辅助功能描述，量测真实消息和组合状态的字体边界。仅 punctuation 特例或盲目裁切不是视觉可读性证明。 | 多一组状态文案与尺寸测试，尤其暂停重试/学习未启用不能被“正常”短文案掩盖；仍不可增高或挤掉候选。 |
| 45 | 原修复派工恢复原 worker，仅处理此三项残余及必要相邻回归，不再派新实施者、广泛 reviewer 或循环运行旧绿色套件。交回后 controller 据定点 RED→GREEN、实际 diff 和证据裁决；本次后续纠正没有新的独立审查结论，原 Issues found / Needs fixes 历史不改写为 APPROVED。 | 局部自动化通过仍不等于独立 code approval；F2/F3 与其他未执行项继续阻塞产品/合并，避免靠无限审查循环制造 green。 |

本次 reviewer 的保留判断逐项维持：installed extension/系统菜单及宿主行为、原生 material/font/icon/touch/timing/候选顺序、实际 iPad/iOS26、live accessibility/Globe、硬件延迟/内存/网络/词库仍未验；相同/unknown64字符的任意宿主编辑不可证明；额外 Return/layout 继续 unsupported；SourceKit 根因与历史 Cargo guard 均不能由当前证据追认。没有新外部操作授权。

## 不可被此记录关闭的验收

原生视觉 V1–V6 仍 OPEN；iOS26 runtime、已安装扩展/Spotlight/secure field、实际 Full Access/App Group、真实 iPad 部署、live VoiceOver/系统 Globe、硬件 P50/P95/P99 与 extension phys_footprint/jetsam 仍未验收。逻辑尺寸渲染、hostless UIKit/Rust 测试与最低部署编译不能代替它们。Task6 历史自动 Cargo guard compliance 为 UNVERIFIED，后续合法运行不能追认；central `/verify` NOT_READY/UNMAPPED 不包装成成功。

不据此授权 push、合并、main 修改、发布、设备部署、runtime/桥下载或全局权限/trust/policy 改动。临时 SDD 工作区尚未清理；持久图像、来源、回归测试与未解决事项不得随 scratch 清理丢失。
