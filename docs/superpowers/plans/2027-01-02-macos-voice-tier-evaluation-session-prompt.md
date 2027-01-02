# 下一会话 Prompt · macOS 三档语音真人对照评测

请从 Lingxi 最新 `main` 开始，实施并验证一次可复跑的 macOS 语音评测。开工前用自己的话复述目标、要解决的问题和当前证据缺口。**系统识别继续默认，本地小模型继续实验，云端 ASR 只在显式选择和授权后使用。** 用同一批真人录音比较三档的准确率、首字延迟、终稿延迟和实际资源占用。先给出证据与建议，默认引擎的变更留待用户看完报告决定。当前任务没有授权上传真人语料、付费调用、安装或替换现用输入法。

## 从哪里继续

- 仓库 `/Volumes/TBU/Workspace/Lingxi`。三档功能合入 `main` 的提交为 `e3ccfcd8`，代码验收点 `9768eb99`，验收记录 `ed372468`。上一轮工作树、签名包、模型缓存、合成音频和临时日志已清理。以新检出的源码和可复现命令为准，不依赖旧目录。记录实际起点、环境和运行版本。
- 先检查主工作区、其他工作树和远端 `main`，先看分歧再同步，不覆盖已有工作。仅在项目根 `.worktrees/` 下从确认的 `main` 新建独立分支和工作树，建议 `voice-tier-human-eval`。代码、文档、图谱、生成物、缓存、临时目录留在本任务工作树，测试临时文件用后清理。真人数据按下文独立存储。不要操作其他任务、自动合并推送或发布。本轮只测 macOS，无需启动 Debian-test、Windows-test。
- 读 [项目规则](../../../AGENTS.md)、[开发流程](../../governance/development-workflow.md)、[功能定位表的 macOS 语音输入](../../reference/FEATURE_LOCATOR.md)、[桌面设置](../../reference/desktop-preferences.md)、[语音输入说明](../../voice-input.md)。读 [三档设计与取舍](../specs/2027-01-02-macos-voice-tier-routing-design.md)、[实施计划](2027-01-02-macos-voice-tier-routing.md)、[最终验收和未验证项](../verification/2027-01-02-macos-voice-tier-routing.md)。评测以 [真人基线设计](../specs/2026-12-18-voice-eval-baseline-design.md)、[基线计划](2026-12-18-voice-eval-baseline.md)、[现有工具说明](../../../tools/voice-eval/README.md) 为起点。
- 同时遵守 [系统契约](../../architecture/system-contract.md)、[平台边界](../../architecture/platform-boundary.md)、[隐私与云端门禁](../../governance/privacy-and-cloud.md)、[凭据规则](../../governance/credentials.md)。涉及 Rust 先读 [内核约定](../../../core/CLAUDE.md)。先用已安装的 Graphify 无 AI 模式刷新本工作树代码图谱，按需从 `/Volumes/TBU4/Github/` 下 `opentypeless`、`hex`、`vocotype-cli`、`voco` 的只读源码或工作树内快照对比计时、资源统计、取消与评测设计。记录实际版本，交付差异对照表。按当前实现核对文档，列出偏差并修正，隐私限制始终有效。
- 使用 brainstorming 确定评测方案，先提交标注实际日期修订的设计，明确指标、预先判定标准、资源归因与隐私流程，获批准后写实施计划，分步测试、实施和独立复核。沿用现有组件，避免另造产品通路。不得影响 L1、快捷键、采音、会话隔离和上屏，评测采样仅在显式评测时运行。性能改动前先留同条件基线，缺陷先复现并加回归。把自主取舍、替代方案、依据和代价随做随记。

## 先核实三个限制

1. **真人数据**。上一轮未配置 `LINGXI_VOICE_EVAL_DIR`。先检查当前环境是否已有获准使用的仓库外数据目录和有效清单，只报告状态、数量、覆盖和匿名统计。录音、声音特征、个人信息、转写明细、逐条分数、清单、路径和含正文的结果不得进 Git、日志、聊天、外部分析服务或图谱。存于受控仓库外目录，保留原始语料，按授权清理本轮派生数据。没有语料时先完成工具、自动化和合成冒烟，给出简短录音指引并请求真人参与。不得静默开麦、抓取历史听写或用合成音替代真人结论。
2. **录音出设备**。现行真人评测规则禁止上传任何外部服务。产品录音授权、文字润色授权、存在密钥和本任务的比较意图均不能替代评测授权。默认只跑本机两档及模拟云端。若要真实云端，先向用户说明目标服务、完整目的地址、模型、语料范围、留存和删除政策、费用与次数上限、撤回限制，取得用户明确批准的规则修订及每位说话人对该用途的知情许可，先更新规范和工具保护，再核对独立产品授权及运行时门禁。任一条件缺失，真人外发为零，云端实测列标记未测，完成其余工作并说明需要补齐的条件。不要借其他工具、代理或临时脚本绕开限制。
3. **现有工具的局限**。[macOS 脚本](../../../tools/voice-eval/scripts/run-macos.sh) 和 [Swift 回放器](../../../apple/macos/Tools/VoiceEval/main.swift) 分别强制 Apple SpeechTranscriber、DictationTranscriber，可选 local，暂无真实云端评测入口。两种 Apple 转写器同属系统档。当前 `load_ms` 含预热，首预览不含准备耗时，`final_after_stop_ms` 以最后送包计时，运行器自身 RSS 不含助手和系统语音服务。[汇总器](../../../tools/voice-eval/voice_eval/report.py) 按识别器与 pace 覆盖同名轮次，优先 fast 评分。先补齐多轮隔离与口径验证，不能把历史文件通配合并。上一轮 3.952 秒中文合成回放的加载 1703 ms、首预览 1147 ms、末包至终稿 98 ms 只可作冒烟参考，假识别器延迟也不能推断真人体验。

## 复用真实链路

- 对照 [VoicePipeline](../../../apple/macos/Sources/InputController/VoicePipeline.swift)、[VoiceHost](../../../apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift)、[Apple 路由](../../../apple/macos/Sources/LingxiVoiceHost/AppleTranscriber.swift)、[本地模型](../../../apple/macos/Sources/LingxiVoiceHost/LocalModelSpeechProvider.swift)、[云端识别](../../../apple/macos/Sources/LingxiVoiceHost/CloudSpeechProvider.swift)、[上传授权](../../../apple/macos/Sources/InputController/VoiceASRAdmission.swift) 和 [Rust 会话](../../../core/crates/ai/src/voice/session.rs)。用同一输入源按真实时序回放，尽量走产品装配、终止、取消和结果发布逻辑。分开标注离线回放、宿主集成和真实麦克风/IMK 的证据，`accepted` 不能证明目标文本已可见。
- 主对照关闭系统和本地两档的 AI 润色，保留两档独立偏好，不能污染用户配置。系统按真实 locale 路由，记录实际转写器及资源状态，强制两条 Apple 路径只作诊断。小模型核对 `LINGXI_VOICE_MODEL_DIR` 绝对路径、模型版本 `sherpa-onnx-x-asr-960ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05`、校验和及助手构建，按产品逐会话启停。缺模型/权限单列，不静默切档。云端采用服务终稿，无二次润色。若另测润色，另表并独立满足文字授权。
- 云端仅在上节条件全部满足后运行。保持 AI 总开关、`provider = cloud`、应用策略、目标有效、安全输入、隐私状态、授权、HTTPS 完整地址与模型检查，提交和采用前复核。凭据只走 `config.json` 的 `voiceASR`，不得打印。16 kHz 单声道 PCM16，内存最多 60 秒、50 秒提示，整段同源本机检查，风险、覆盖不全或未知均拒发，检查文本不可显示、提交、上传或计分。禁用重定向、缓存、自动重试和传输日志。首个松键起系统/小模型 2 秒，云端 20 秒含预检。记录超时、取消、迟到、撤权、拒发和失败类型，不采用迟到终稿，不用其他档填补。

## 评测设计与建议执行顺序

1. 复用 [200 条朗读文本](../../../tools/voice-eval/corpus.jsonl) 与 [录音](../../../tools/voice-eval/voice_eval/record.py)、[清单](../../../tools/voice-eval/voice_eval/manifest.py)、[指标](../../../tools/voice-eval/voice_eval/metrics.py) 工具。日常、中英混输各 40 条，开发、专名、数字、口音、噪声、长句各 20 条。建议用户和另 1–2 位自愿说话人以匿名代号参与。清点实录、缺失、噪声和口音覆盖，复核朗读偏差后冻结参考文本和清单。按匿名说话人、条目、音频 SHA-256 配对，三档读相同 PCM，避免分别重录。授权范围较小时，另列三档共同获准子集和完整本地集，披露样本选择偏差。
2. 在 `tools/voice-eval` 下先运行 `python3 -m unittest discover -s tests -t .`。只有录音者主动操作时才用 `python3 -m voice_eval.record --list-devices` 和 `python3 -m voice_eval.record --speaker spk1 --device <实际设备>`。新数据用 `python3 -m voice_eval.manifest build`，已有数据先 `python3 -m voice_eval.manifest verify`，不要重建覆盖旧证据。回到仓库根运行 `bash tools/voice-eval/scripts/run-macos.sh`，事先确认所需模型、首次安装行为和结果目录隔离。将重复流程脚本化，默认离线，明确输出本轮聚合报告。合成或模拟冒烟只验证工具和隐私，不进入正式统计。
3. 预先固定硬件、系统、构建优化级别、语种、模型、采样率、输入分块、前后静音、网络和供电条件。建议分冷启动、暖启动，预热单列，按说话人和句长分层，交错轮换引擎顺序，本地至少三轮，云端受许可及费用上限约束。每轮独立标识与输出目录，记录版本、完整性和采样开销。以 realtime 同次回放为三档主对照，fast 仅诊断吞吐和一致性。不得把同一录音的重复回放当作更多独立说话人。
4. 使用单调时钟分开记录触发、准备完成、首包、首个可见非空文本、最后音频包、首次松键、预检完成、服务响应、终稿可用和宿主接受。记录事件缺失和时序异常。真实云端只返回终稿，首预览填不适用，首个可见文本按终稿时刻计，隐藏的本机检查文字永远不算首字。没有真实界面观测时区分事件到达和可见时间，避免伪造上屏值。

| 主指标 | 报告口径 |
|---|---|
| 准确率 | 原始及数字归一化字符错误率 CER、整句全对率、数字与专名错误，说明中英分词和分母。按总体、类别、说话人和句长列样本量、共同成功子集与端到端覆盖。沿用失败按全删除的评分并单列成功率、超时和拒发。未授权、未跑与已跑失败分开。 |
| 首字延迟 | 首包到首个非空可用文本，包含前导静音。另列首预览覆盖、触发至首字和模型准备耗时，区分只出终稿及无结果。 |
| 终稿延迟 | 首次松键到可用终稿，另列末包到终稿、终稿到宿主接受、云端预检与网络分段。回放模拟松键须说明映射。全部延迟给有效样本量、P50/P95 和超时率，缺值不填零。 |
| 实际资源 | 测空闲基线、准备、识别、收尾和退出后回落。分别采样宿主、助手及可归因的 Apple 服务，给 CPU 时间和占用、同步采样的内存峰值和增量、采样间隔、模型磁盘量、云端收发字节及可核实费用。区分 RSS 与物理占用，避免相加错时峰值和共享页重复计数。系统服务无法隔离时给空闲对照、同机增量及限制。远端算力不可观测时标未知。 |

## 验收与交付

- 加自动测试覆盖空清单、重复项、损坏音频、校验不符、错配及缺测、重复轮次与历史混入、无预览、失败分母、超时、取消、助手崩溃和资源回收、权限未知、敏感内容、撤权与零外发。用已知时间和资源的小夹具手算复核报表。运行评测单测、`bash apple/macos/Scripts/test-voice-tiers.sh test` 和受影响的 Swift/Rust/打包测试。核对实际生成的文件和进程退出结果，记录跳过及原因。必要时在隔离签名包内验证，不安装到现用系统。
- 交付可复跑命令、代码与测试、数据覆盖表、三档四指标主表、配对差值与不确定性、误差来源、资源归因边界、隐私与失败统计、参考项目对照、决策清单和未验项。只提交脱敏聚合结果。在 `docs/superpowers/verification/` 写实际日期报告，同步更新 `docs/reference/FEATURE_LOCATOR.md`、相关 reference、语音说明和工具 README。检查文档链接、Git 差异和敏感数据，报告分支、提交、路径及实际测试范围。
- 评测前约定值得改变默认档的最小收益和可接受的尾延迟、资源、隐私、稳定性代价。分析配对样本和说话人间差异，小样本只作探索。先给保留或调整默认档的建议和可能改变结论的条件。真人语料、云端授权或归因证据不足时，明确标为部分验证，保留系统默认、小模型实验，不宣称三档已经完成实测。
