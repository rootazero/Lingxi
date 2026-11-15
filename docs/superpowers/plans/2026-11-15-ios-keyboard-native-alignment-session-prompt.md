# 下一会话提示词：iOS 键盘原生对齐（UI + 操作逻辑）

把下面正文复制到从 main 启动的新会话即可。本次已有代码修复是 `1df7bb2b`；勘察、设计、实施计划与证据随本提示词一起合入 main。新会话以当时 main HEAD 为起点，不回退到该历史代码提交。

---

请继续 Lingxi 的 iOS 键盘原生对齐，直接按已写计划实施。范围不只是 UI 外观，也包括字母、数字、符号、emoji、颜文字之间的进入/返回、当前组合如何结算、候选展开、触摸生命周期、内部中英与快捷方案切换。

先读：

1. `CLAUDE.md` 与适用的子目录规则。
2. `docs/eval/2026-11-15-ios-keyboard-native-interactions.md`：本次更深入勘察、真实操作差异与源码落点。
3. `docs/superpowers/specs/2026-11-15-ios-keyboard-native-alignment-design.md`：已经确定的导航、结算、状态与范围。
4. `docs/superpowers/plans/2026-11-15-ios-keyboard-native-alignment.md`：按 Task 1–7 实施，包含文件、接口、RED/GREEN、命令和 GUI 故障恢复。
5. `docs/eval/2026-11-15-ios-native-nine-key-ui.md` 与 `docs/eval/2026-11-15-ios-keyboard-host-sizing.md`：已完成工作及剩余 3/4 pt 余差。
6. `docs/superpowers/specs/2026-11-11-ios-input-mode-presentation-contract.md`：内部中英 raw 结算与系统 Globe 不等价。

从最新 main 新建自己的短分支/worktree（例如 keyboard-panels）。检查现有 worktree 和未提交文件，不改其他会话成果。本轮规划时 `Lingxi-ios-input-layout` 的两个 input-layout 文档在主目录未跟踪，属于另一任务；重启时重新核对，不一并提交。

用户已经要求实施这项续作，不要再次只输出计划或索要笼统设计确认。可以先做必要的原生复测以消除尚未采样的细节，再按测试驱动推进；若技能仍要求额外流程，先核对是否已有本次授权，避免重复审批。不要默认派子 agent；先按可用工具直接完成。

已完成且必须保留：

- `1df7bb2b fix(ios): align nine-key layout with native keyboard` 已在 main：五列九宫格、横向消歧、独立确认候选 action、基本数字/emoji/颜文字 literal、单一绘制/命中/AX 目标。
- `showPinyinInCandidates` 全平台默认 false，用户显式 true 要尊重；该开关只控制输入回显，不控制 mi/ni 等可点击消歧项。
- 九宫格属于全拼；普通 Return 保持 raw，composing 的“确认”走候选选择，space 不得回到“双”标签。
- 历史验证 Swift Package 278、Keyboard 144、App 69 通过；这是上一轮记录，新实现须重新验证。

已证实的主要问题与约定：

- 原生进入 emoji 会先确认候选；Lingxi 目前只改 layer，组合仍 marked。新增 Session 的 candidate-only 结算 command，不能 `.literal("")` 或 router 直接写 proxy；失败不进入新面板。
- 原生数字更多是独立第二页，`#@¥` 是完整符号键盘；当前九宫格各层只是九项模板。全拼/双拼/内部 Latin 的非字母层又统一落到 symbolRows，甚至 emoji 状态会画符号；要逐层显式分派并提供真实入口与返回。
- emoji/颜文字返回当前语言的字母层；普通数字/符号切层本身不结算；内部中英仍 raw，方案切换成功回 Chinese/alphabet 并清瞬态状态。
- 原生快捷标点样本插入逗号并保留字母键、展示横向条；组合中和重复点击的细节先补录，再实现。不要把它混成完整符号页。
- 切层需处理展开候选、滚动、held shift、活动 touch/delete repeat；用实际 RootView/controller 回归证明，不增加猜测性的全局 epoch/框架。
- 新面板继续复用 `layout.keys` 的绘制、命中、AX。内部 emoji 先做真实可用的有限本地目录与分页/返回，不画未实现的搜索、贴纸或肤色入口。
- 几何余差：九宫格当前整体约上移 3 pt（行高47/pitch54已经正确），26键约4 pt。先测 view/root/window 的屏幕 frame、safe area、root bottom 与状态相关高度；不能盲加偏移、把 crop 平移后声称一致，或让绘制/命中/AX越界。

边界和仍待后端的差异：

- 原生数字页可让 `mi1` 继续 marked，当前 literal 会结清 raw；九宫格 FFI8 的方案/学习归属及选 mi 后 `mi'`/choices 清空也未完成审计。这轮先完成前端闭环，记录后端待办，不偷偷重写 Rust/ABI、不缓存旧 token 伪造行为。
- 原生 ABC 样本切系统 English (US)；Lingxi 的内部 Latin 契约保持。公开 `advanceToNextInputMode` 不能指定 Emoji/English，不能拿系统“下一个输入法”冒充内部面板。
- 不碰无关配置架构、启动性能、词库分发、商业授权或凭据存储。键盘输入路径不联网。

验证以真实组件为准：先让回归失败，再实现通过。按计划准备 sample ffi fixtures 与 simulator archive；从 `apple/ios` 跑 Swift Package 和 Xcode Keyboard/App targets。最终在同一设备、同一宿主实际走完整路径，检查宿主文本、marked text、当前层、返回与 AX；记录 402/440 pt、深色/高对比/iPad/VoiceOver 的实测或缺项。

GUI 环境快照：Xcode 27.2、iOS 27.2 Simulator、iPhone 18 Pro，UDID `CE492DAC-44A0-4953-A567-795F4AA405FF`，402×874pt/3×，Files 搜索框。以启动时实际设备为准；菜单行坐标会变，必须截图后选。旧 `/tmp` 脚本与产物可能消失，重要证据已入 git 的 `docs/eval/assets/2026-11-15-keyboard-interactions/`。使用可用的 xcode-devicehub-ios-testing skill；GUI点击走前台 bash，别在 context-mode 子进程中盲点。若 Mac 锁屏不尝试解锁；若键盘不弹先检查焦点与硬件键盘模拟。

持续推进到本计划范围完成、检查通过、报告可审阅。本任务提交最终本地合入 main；不 push、不 reset 他人工作、不清理其他 worktree。结束时说明改了什么、真实验证、剩余几何/后端差异与未做项，不能宣称完全原生一致。
