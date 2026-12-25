# 辅助码整分支审查循环记录（2026-11-13）

本记录补充此前的实施验证和专项审查记录。审查基线为 `48eee49bbd5c03eed1aa45b90fdfba71e71a3e0f`，进入循环时为 `5e0c6c9449ff91a1a48e2bf41a5418e154d4b697`，最终受审代码为 `fab0cf6b55bab103fe8dccd1da13b4c1a2b24490`。全部修改位于隔离工作区 `aux-code`；主工作区 `main` 未修改。

## 结论与停止条件

按用户要求执行三轮独立审查、两次单写入修复。第三轮 CORE、APPLE、RESOURCE/VALIDATION 三方均给出 **OK with notes**；已确认并批准修复的功能缺陷及关键回归缺口已关闭，没有仍需继续修复的已确认 P0/P1。

到达三轮上限后停止循环，保留下面列出的报告型 P2 和验证限制，不开启第四轮。这是差异审查结论，**不代表完整 macOS 测试已全绿**，也不代表已获准合入或发布。

## 轮次与写入控制

| 轮次 | 独立审查结论 | 父会话裁定与结果 |
| --- | --- | --- |
| 1 | 三方 BLOCK | 确认六项当前差异问题；单写入修复提交 `d7364c8a`。父会话检查实际补丁和测试证据，没有把 worker 交接当作完成。 |
| 2 | 三方 BLOCK / PARTIAL | 确认第一次修复仍缺完整来源身份校验、有嵌套夹具数组错误，部分回归无法捕获原 bug；同时批准已有设计要求的 iOS 可见诊断。显式 fork 的单 worker 完成 `fab0cf6b`。 |
| 3 | 三方 OK with notes | 复核命名问题是否解决、修复是否引入新的影响、旧 P1/P2 是否仍成立。父会话逐条裁定剩余意见，记录环境验证限制并停止。 |

每轮三个 fresh reviewer 分别检查 CORE/FFI、Apple 输入与显示、资源及验证。reviewer 只读，不派生子 agent；实际源文件、批准设计、项目约束和固定 Git diff 是审查依据。只读工具不能运行 Git 时，父会话提供带固定 HEAD、路径清单和哈希的原始 Git 补丁。两次修复期间均只有一个源代码写入者和一个重构建执行者；按耗时设置外层截止时间，并在截止前请求当前工具结束后的交接检查点，未设置工具次数上限。

## 已关闭问题

| 问题 | 最终行为与验证 |
| --- | --- |
| R1-F1：Backspace 退出辅助态后残留冻结 L1 候选 | 两种退出路径均清空快照。回归在退出后追加/删除普通拼音，与新引擎比较候选文本、kind、key span，再实际选择句子，捕获旧实现的陈旧跨度问题。 |
| R1-F2：辅助状态变化未重置页码与高亮 | 四个事务入口传入操作前辅助快照；实际状态变化重置导航。公开 ABI 回归先建立非零页码/高亮，再覆盖进入、追加、删除、退出与 Space 上屏；重复引导符和长度上限无操作保留导航。 |
| R1-F3：带注码的横向布局被 canonical/display 文本不一致拒绝 | coordinator 使用显示文本校验测量结果，身份、key span 与按索引提交保持原义。真实 reconcile/navigation 回归覆盖注码和空辅助段。审查者原标 P0，父会话确认是必须修复的显示阻断问题。 |
| R1-F4：Shift 产生的 `:`、`?` 引导符未接管 | 生产 admission 边界接受配置的实际字节，仍交还 Cmd/Ctrl/Option/Fn；合法双拼分号继续由核心判定。真实边界测试覆盖这几类按键。 |
| R1-F5 及第二轮补充：生产包缺少来源字段、映射角色或错误 GF 身份仍通过 | 要求完整七个来源角色、无重复/未知角色、指定 URL/许可/GF 标准、8,105 条提取记录、已审计 PDF digest 和 NOTICE 一致性。生产校验拒绝显式 synthetic 包；分别对字段、角色及身份错误设置负例。当前 77,052 字真实包通过。 |
| R1-F6：超长记录被跳过而非整批拒绝，包括空文本绕过 | 长度检查先于空记录跳过。混合合法记录与超长文本/码的导入失败；真实 FFI 回归确认原表、帧和 generation 不变。普通格式错误记录仍按原约定统计为 skipped。 |
| 第二轮引入的嵌套 `sources` 与 synthetic 夹具伪装正式来源 | 删除虚假官方元数据；原创 synthetic 夹具使用仅在临时测试树中的 validator double。生产脚本不增加 synthetic 放行路径；专门的真实 validator 测试和真实资源验证独立执行。 |
| iOS 辅助表失败诊断有值但没有 UI 消费者 | Session 转发已有诊断，controller 接入现有 typed status，显示“辅助码不可用”及原因。真实原生测试验证诊断可见、辅助能力不可用，同时 L1 仍可候选并上屏“好”。 |

第二次修复的关键回归执行过旧实现 RED 与修复后 GREEN 检查；父会话检查了失败日志、最终恢复的代码、提交差异及完成日志。未只依赖 worker 的通过声明。

## 最终验证

| 检查 | 本轮结果与证据 |
| --- | --- |
| `cargo test --workspace` | **2,411 passed、0 failed、11 ignored**；父会话从完整日志汇总各 suite。 |
| `cargo fmt --all --check` | 父会话重新执行，通过。 |
| `cargo clippy --workspace --all-targets --all-features -- -D warnings` | 父会话重新执行，通过。 |
| 全工作区覆盖率 | 父会话重新执行 `cargo llvm-cov`；行 **93.60%**、函数 94.44%、region 91.87%。 |
| macOS 受影响 Swift 边界 | 实际编译并执行 coordinator/navigation、Shift 引导符、bridge 配置和 packaging 相关测试，通过。 |
| iOS Swift package 与完整原生模拟器 scheme | 通过；原生 `TEST SUCCEEDED`，包含缺失辅助表诊断与 L1 上屏回归。 |
| 构建/安装脚本门禁 | 28 项通过，使用隔离的原创 synthetic 夹具。 |
| 独立 Python 测试 | 15 项通过；父会话在最终 HEAD 重跑通过。 |
| 真实辅助资源 | 77,052 字：GF 8,105、CNS 补充 68,947、必需覆盖缺失 0；最终生产 validator 通过。（2026-12-25 说明：77,052 字对应的官方输入没有保留，无法重现。现行码表为 76,388 字，输入摘要已固定，见 `core/tools/auxiliary/README.md`。） |
| `git diff --check` | 通过；父会话另检查最终提交和工作区。 |
| 完整 macOS package | **未通过，不计作全绿。** 归因及复验限制如下。 |

每条 Cargo 命令均在 `core/` 先检查 `(free + inactive + speculative) × page_size >= 4 GiB`，再经 `apple/Scripts/cargo-guarded.sh` 执行；没有并发重构建。

### 完整 macOS 测试的环境限制

FrameGate 的英文候选/selection payload 断言在当前主机复现失败。父会话在单例复测前后读取系统 `IsSecureEventInputEnabled()`，均为 true；没有修改系统设置。trace 显示直接隐藏面板，未进入 F3 的布局校验。`SecureInputPolicy.panelShowsCompositionText = !isSecureEventInput`，`InputController.apply` 传入该策略，显示函数因此提前隐藏面板。Apple reviewer 独立确认该路径。

完整 suite 的 TrackB `signal 5` 也已追到实际崩溃报告，而非推测为 CloudCoordinator 失败：`CloudL2HostHarness.seedOwnContext()` 在 `CloudTestSupport.swift:391` 要求收到带回读 proof 的 ownCommit。生产 `OwnCommitReceipt.capture` 在安全输入时返回 nil；`InputController.apply` 传入当前系统安全输入状态。针对实际崩溃用例 `CloudL2IntegrationTests/testAuthorizedCloudResponseDeliversCandidateThroughRealFFI` 的复测，安全输入前后均为 true，重现同一夹具断言和 signal 5。安全策略、receipt 实现和该夹具文件相对原始基线均未修改。

这些证据说明当前测试主机与上述夹具的非安全输入前提冲突。**没有在非安全输入主机重新完成整套 macOS 测试，因此保留该验证限制。** 没有关闭安全输入、绕过生产隐私策略或把失败测试删掉。

## 保留意见与父会话裁定

| 意见 | 裁定及原因 |
| --- | --- |
| P2：`LocalContextPackagingTests.noticeDamageCannotBeBlessedByFreshManifest` 的 fresh emit 仍调用生产 verifier 检查 synthetic 包 | 确认是负例原因不够专一：可能在辅助资源门先失败，未证实预期 LocalContext NOTICE 门。保留报告，不新增修复轮。建议后续改用该 fixture 的 verifier helper，并断言失败原因。无生产放行路径；专门的生产资源负例仍独立存在。 |
| P2：`CandidatePanelController` 旧注释与当前显示/AX label 不完全一致 | 保留可选注释整理。横向读出注码与既有竖向行为一致，canonical 提交仍按绝对索引执行；本轮不另定 VoiceOver 产品策略。 |
| P2：新引导符 helper 前的纯标点说明附着位置不合适 | 保留文档型整理：将纯标点说明移到 `isChinesePunctuationKey`。无运行行为错误，不新增修复轮。 |
| Apple 延续的来源认证/逐字映射重验建议 | 不作为本轮 blocker。资源 reviewer 确认本轮已完成约定的角色、已审计 GF 身份及元数据一致性检查；未加入来源认证或随包重算原始映射的架构，也不宣称 metadata 能认证任意伪造声明。 |

原实施阶段已披露的两个真实资源 L1 排序基线失败、`rustix 1.1.5` 的 `RUSTSEC-2026-0486` 审计警告不属于本次差异修复；未顺带改动依赖或排序契约。真机、实际可见 UI 延迟、Fn/Globe、完整 VoiceOver 体验未补测，本轮也未重跑性能百分位或重新下载/重建官方源数据。

## 可复查证据与交付边界

本地完整原始证据位于 `core/target/auxiliary-review-loop/`，不进入版本控制：

- `round-1/`、`round-2/`、`round-3/`：固定 HEAD、Git diff/manifest 及各轮三个 reviewer 的原文。
- `fix-1-report.md`、`fix-2-report.md`、`fix-2/`：交接、RED/GREEN 与实际构建/测试日志。
- `final-validation/`：父会话最终检查、覆盖率、实际资源验证、secure-input 前后采样和崩溃归因。
- `controller.md`：父会话逐轮接收/批准/保留的裁定记录。

最终受审代码之后只追加本报告和旧报告的后续链接。未合入 `main`、未推送、未安装、未发布，未修改系统安全输入设置。
