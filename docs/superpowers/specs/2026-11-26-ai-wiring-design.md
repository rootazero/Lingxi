# Lingxi AI 连线与 L2 增强

状态：已完成独立设计检查；用户于 2026-11-26 确认此设计。

## 目标与做法

先修复现有 AI 能力从配置、调度到平台发布的断点，再提高 L2 在快打、翻页和改选时的候选稳定性。用户能区分「已授权」「不可用」和「当前生效」。模型失败或关闭时，L1 拼音、双拼、选词、上屏及学习保持独立。

| 做法 | 取舍 |
| --- | --- |
| 仅修已知问题 | 变更最少，但不会把取消、过期和失败的契约在实际链路中验实，也不做候选稳定性增强。 |
| **分阶段重构（已选）** | 第一阶段修连线与状态；第二阶段用现有 L2 校验、冻结与发布机制增强候选交互，清理已退役的派发代码。 |
| 同时设计 macOS L3 宿主证明 | 能研究新能力，但会把跨应用替换、平台权限与实体应用回读验收混入本轮；本设计不采用。 |

对照 AIME `0a0d75a`（显式动作、替换前回读）、轻简 `9fec98bd`（异步去抖、请求序列与页面保护）、墨奇 Windows 前端 `29262ae` 与 Go 后端 `9b1dbdf`（动作与输入分离、迟到回包丢弃）。AIME、轻简、Lingxi 先查 Graphify，再以源码核对；墨奇无本地图谱，以固定提交源码核对。不移植对方代码、周边文本发送规则、独立续写或等待 AI 时接管键盘的交互。

## 固定边界

- Rust 保有 L2 调度、候选证据与赋权、补充/置换裁决。宿主保有焦点与安全输入事实、provider 传输和取消、候选展示与选择路由。沿用 `core/crates/ai/src/scheduler.rs`、`core/crates/ai/src/l2_contract.rs`、`core/crates/ffi/src/host/l2.rs` 及已有 wire stamp；不引入新调度器、新依赖、跨平台宿主层或新 ABI。
- L2 补充只在首行尾部 1–2 个既有槽位显示，按现行首行去重；置换只在通过 Rust 的强证据与低风险校验后发生，原 L1 顺序与首项仍可回退。候选必须覆盖当前输入并通过独立读音证明。保持现有星标；不加联想区，不续写当前拼音之外的文本。
- 不扩大可上传数据或 provider 白名单，不在 Local 不可用时静默回退 Cloud。保持安全输入隔离；沿用已批准的配置持久化、撤销、授权和 fail-closed 门禁。发出 HTTP 后即使取消成功，也不能视为撤回已发送数据。
- macOS L3 自动替换继续禁用，iOS 键盘 L3 继续不可用；不改变 Windows Workbench 已批准的自产只读输出证明，不触及 TSF。macOS L4 保持主动触发、预览确认、不自动发送；只做回归验证。语音和剪贴板历史不在此轮改造范围。

## 阶段一：对齐生命周期和能力状态

**线 1（Rust 共享核心、macOS）。** 从 `apple/macos/Sources/InputController/PredictionCoordinator.swift`、`apple/macos/Sources/AIProvider/ProviderDispatcher.swift` 沿现有 Rust 调度与投递路径回查。明确 provider 成功、空结果、拒绝、超时、主动撤销和晚回包如何结束本轮；修复前用确定性测试重现。仍由原所有者取消其任务、定时器、pending 和适用的临时投影，按原有接口通知 Rust；未匹配当前所有权的回包不得清理或触发新所有者的工作。macOS 延后本地跟进保留现有语义：Rust 接受并消耗当前投递后（含合法空结果），仍满足当前身份、权限、token 和时间条件才能重放；provider 拒绝、超时、主动撤销及 Rust 拒收不重放，不新起重试或切换 provider。不因清理任务丢掉用户已冻结的有效可选结果。

修正 `apple/macos/Sources/InputController/PreferencesWindowController.swift:2934` 的 L3 文案：启用意图和有效 consent 不等于「当前生效」。只有开关、Cloud provider、有效 origin 授权与宿主验证能力同时成立，才显示生效；生产宿主 `.unverified` 时明确显示未生效。延用 `apple/macos/Sources/HostSupport/L3AutoConsentPolicy.swift`、现有 prefs/consent 存储，不增权限或触发自动替换。配置变更先关发送、取消旧请求，全部持久化成功才发布新可发送快照；失败保持关闭。

**线 2（iOS、Windows Workbench）。** 用已有原生测试骨架验证 `apple/ios/Sources/LingxiIOSAI/IOSAIKeyboardCoordinator.swift` 与 `platform-only/windows/src/host.rs` / `nsh/desktop/src/ai_bridge.rs` 的所有权边界。优先验证 iOS 当前请求回包时已不再准入、失焦、Full Access 或配置修订变化；Windows 的 provider 替换、失败保存、过期回包和既有 L3 证明失效。区分「当前请求失效，结束其自身工作」和「回包属于旧请求，不得动新工作」。只修已由测试复现的缺陷；若既有实现正确，用针对性验证记录结论，不强行为两平台写相同代码。出现共享 Rust 缺陷，由线 2 提供复现，线 1 改共享文件。

## 阶段二：稳定候选并清理旧派发

借用现有冻结、首行投影和 promotion readiness：用户已移动选择或翻页后，新回包不得置换首词、改变高亮或重排当前可选候选；仍可保留已发布且有效的候选供用户选择。输入继续、方案切换、焦点丢失或权限失效时，不保留旧组合的投影或选择入口。无干预且符合低风险条件时，区分置换、补词与空结果；用双请求乱序、1/2 尾槽、置换和补词同词、独立读音不符、用户拒绝后继续输入等用例做端到端对比。乱序保证以现有身份为准：只有回包到达时仍拥有当前请求和发布资格的结果可以发布；旧回包不能改变候选投影、高亮、选择令牌或已经发生的提交，也不能清理新请求。若旧结果在被替换前曾合法展示，不要求两种时序逐帧相同；不等待所有任务齐备，不加合并或竞争仲裁。两阶段的主体验收是 Rust 与 macOS；iOS 和 Windows Workbench 都验证上述规则中既有宿主支持的交互，发现可复现缺陷就修，不要求增加另一平台的 UI、首行形态或能力。不放宽语义阈值，也不扩大 provider 能力。

只移除经生产调用图、测试、兼容契约核对后无消费者的宿主派发入口。重点核查 `apple/macos/Sources/AIProvider/AIProviderDispatcher.swift:47,58` 的旧 rank/continuation 提交路径；`apple/macos/Sources/InputController/PredictionCoordinator.swift` 的 V2 rank 路径、wire 解码和 ABI 不能根据 Graphify 命中与否判断去留。交付报告列出实际删除位置和仍保留路径的消费者；测试专用注入点如果仍验证受支持行为，不作死代码处理。

## 双线交付和验收

- `refactor/ai-wiring` 是集成分支，原 checkout `main` 不动。不同阶段的线 2 改动分别在隔离 worktree 提交；依赖共享契约时先集成线 1 结果再验证；两线不写同一文件。先验收生命周期与门禁，再验收候选增强。最终由独立 reviewer 检查回归、兼容和死代码。
- 每条本地 Cargo 命令（包括格式检查）经 `apple/Scripts/cargo-guarded.sh`；两线共享锁。线 2 每次准备启动 Cargo 都检查可用内存：Linux `MemAvailable` 至少 4 GiB；本机 macOS 在锁内使用仓库认可的 `vm_stat` 估算至少 4 GiB，不能标称 Linux `MemAvailable`。低于阈值或读数不可用就等待并重新检查，不强行释放应用或文件。优先积累 2–3 个小改动再跑较重的构建；轻量确定性验证不必等待整批编译。
- 相关 Rust 与 ABI、macOS XCTest/Swift Testing、iOS 键盘/原生桥、Windows Workbench 原生与界面测试覆盖变更路径；保留 AI 关闭、断网、模型挂起、敏感输入、失败保存和 L1 回退。通过固定请求/时钟验证取消旧请求不会动新请求。共享核心和本机受影响路径的自动化检查是两阶段集成门禁；若线 2 修改目标平台专用产品代码，必须通过对应平台可运行的自动化回归才称该平台验证通过。环境确实不可用时可以保留隔离分支提交，但把对应平台的验证和交付标为未完成。实体键盘、真实焦点/读屏、iOS 设备、目标应用回读或外部 provider 不可用时单列，阻止宣称对应真实场景已验收，但不阻止提交已通过可用自动化检查的隔离分支；mock 不能代替这些结论。
- 适用指标按 v2.0 §2.7、§10.1 分开记录 P50/P95/P99。macOS 对比重构前后：按键处理 P95 ≤ 5 ms，L1 首次候选可见 P95 ≤ 20 ms，L2 校验/应用 P95 ≤ 2 ms，本地轻量推理 P95 尽量 ≤ 30 ms；云端总耗时单报。测不到的项目和不可复现的基线标为未测，不能据此声称达标。已运行的硬门禁失败先修复再作完成交付。
- 留给实施计划：现有函数能否复用或收敛、具体测试名/夹具、provider 任务实现细节和每轮编译组合。在同一 owner 内优先复用，无已验证重复逻辑就不加通用抽象。
