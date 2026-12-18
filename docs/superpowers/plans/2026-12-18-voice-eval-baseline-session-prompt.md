# 下一会话 Prompt：语音识别真人评测集与系统原生基线

> 复制下方引用块到新的灵犀仓库会话，从最新 `main` 开始。

> 在灵犀仓库根目录建立**语音识别真人评测集与评测工具**，并用它测出 macOS、Windows、Linux 三个平台的「A 组」基线（系统原生 ASR，不经过大模型）。本轮的交付物是可复现的评测工具、首批真人录音的结果表和据此作出的选型结论，不是新的识别器或界面。
>
> **先读：** `AGENTS.md`、`CLAUDE.md`、`docs/voice-input.md`、`docs/architecture/platform-boundary.md`、`platform-only/linux/voice/README.md`、`platform-only/linux/fcitx5/README.md`、`platform-only/android/README.md`（「语音输入」一节）、`docs/superpowers/specs/2026-10-31-independent-voice-host-design.md`、`docs/superpowers/specs/2026-11-26-voice-lifecycle-refactor-design.md`、`docs/superpowers/specs/2026-11-09-voice-local-refinement-contract.md`、`docs/superpowers/specs/2026-11-10-ios-voice-cloud-consent-contract.md`。动手前核对 `git status`、当前分支和 `git worktree list`，不覆盖或清理别人的改动，不碰 `wip/cedict-extension-source` 等其他分支。
>
> **已完成的起点（`main`，2026-12-18，`15d99417` 及之后）：**
> - macOS / iOS：`AppleTranscriber` 按设备能力路由——已安装的 `SpeechTranscriber` → 已安装的 `DictationTranscriber` → 下载 `SpeechTranscriber` 模型 → 下载 `DictationTranscriber`，都不支持则无路由；去掉了 `SFSpeechRecognizer` 授权依赖。代码在 `apple/macos/Sources/LingxiVoiceHost/AppleTranscriber.swift` 和 `apple/ios/Sources/LingxiIOSVoice/AppleTranscriber.swift`，`swift test` 全部通过。真实麦克风、不同语言和模型下载取消尚未在真机验证。
> - Windows：`platform-only/windows/src/voice/sapi.rs` 用 `SpEnumTokens` 按 `Language=804` 属性枚举识别器，进程内 `LoadDictation`，音频不出设备，已在 Windows-test 构建并通过单测。中文识别准确率从未用真人录音测过。
> - Android：`platform-only/android/app/src/main/java/dev/lingxi/android/VoiceInput.kt` 只用 `SpeechRecognizer.createOnDeviceSpeechRecognizer`（API 31+），不回退到可能上传音频的默认识别器。单测与构建在 Omarchy 通过；模拟器没有 Google 账号、端侧模型无法下载，**真实识别上屏仍未验证**。
> - Linux：系统没有可调用的语音服务，灵犀自带独立进程 `platform-only/linux/voice`（`lingxi-voice`，sherpa-onnx 流式 X-ASR 960ms int8，stdin/stdout JSON 行协议，panic=abort，不落盘不联网），以及 fcitx5 宿主骨架 `platform-only/linux/fcitx5`（只支持全拼，按住 `Control+Alt+V` 说话）。在 Debian-test 上：10 条 macOS `say` 合成语料中文 CER 5.5%，加热词 2.7%；fcitx5 e2e 假 helper 10/10 ×5、真实语音 9/9 ×2。合成语料偏向苹果，**不能用来比较系统识别和第三方模型**。
>
> **用户已批准的语音架构（2026-12-18，不要重新讨论）：**
> 1. ASR 与大模型后处理解耦、自由组合。系统原生识别是默认：Apple 自动路由 SpeechTranscriber/DictationTranscriber；Windows 保持本地 SAPI `LoadDictation`，不换成会把音频发给微软的在线 `Windows.Media.SpeechRecognition`；Windows App SDK 的新 AI 语音 API 仍是实验性的，只跟踪。
> 2. whisper.cpp 已舍弃（非流式，Debian-test 上 small 模型 RTF 4.9，缩短 audio_ctx 会重复输出）。第三方模型只有用真人录音实测强于系统才保留。
> 3. 隐私复用 `ai_master_enabled` 和云端发送门，只新增一个「音频是否允许离开设备」设置。密码、验证码等敏感输入框的识别结果不得进入大模型（宪法铁律 7）。
> 4. 个人词库允许发给大模型，默认只发与本次识别结果相关的少量词条，范围由用户在设置里自定义。
> 5. 大模型改写后由本地代码校验否定词、数字和专名，越界则保留原始识别结果；上屏后保留一次撤销。
> 6. 语音是与键盘解耦的独立模块（2026-10-31 决策）：不经过 L1 拼音/候选/学习，Voice Host 不依赖 IMK/InputController。
>
> **评测设计（用户方案 §8，本轮先做首批 200 条）：**
>
> | 场景 | 全量 | 首批 |
> | --- | --- | --- |
> | 日常普通话 | 200 | 40 |
> | 中英文混合 | 200 | 40 |
> | 软件开发术语 | 100 | 20 |
> | 人名、地名 | 100 | 20 |
> | 数字、日期、金额 | 100 | 20 |
> | 地方口音 | 100 | 20 |
> | 环境噪声 | 100 | 20 |
> | 长句、停顿、自我修正 | 100 | 20 |
>
> 四个测试组：A 系统原生 / LLM 关；B 系统原生 / LLM 开；C 第三方增强 / LLM 关；D 第三方增强 / LLM 开。本轮只做 A，并在 Linux 上把 sherpa-onnx 当作 C 的候选一起跑（Linux 没有系统原生识别，A 组记为「无」）。B/D 等大模型后处理模块有设计后再做。第三方模型的准入门槛（建议值，待数据确认）：中文 CER 相对系统下降 ≥15%，专业术语错误率下降 ≥25%，中英混合错误率下降 ≥20%，首字延迟和松键至上屏延迟不明显劣于系统，闲置额外常驻内存接近零。
>
> **本轮要做的事（按顺序）：**
> 1. **语料与录音工具。** 在仓库里写 200 条朗读文本（按上表分类，带分类、参考文本和数字/专名标注），以及一个录音脚本：逐条显示文本，录成 16 kHz 单声道 WAV，生成带 SHA-256 的 manifest。**真人录音是用户的个人生物特征数据，不进 Git、不上传任何外部服务**，存在仓库外的目录（路径由环境变量指定），`.gitignore` 兜底。录音需要用户本人加 1–2 位其他人朗读；工具就绪后请用户录音，等待期间先用少量用户提供的样本或本机录音调通流程，不要用 TTS 合成音冒充结果。
> 2. **统一评测器。** 读 manifest，按平台调用识别器离线跑文件，输出每条结果和汇总：CER（去标点空格的严格字符比对，另报数字归一化后的值）、分场景 CER、整句全对率、专名与数字错误、首个中间结果延迟、停止→最终结果延迟、RTF、峰值内存。延迟一律报 P50/P95/P99，不报平均。各平台走官方文件输入接口：Apple 用 `SpeechAnalyzer` 读 `AVAudioFile`，分别强制 SpeechTranscriber 和 DictationTranscriber 两条路由；Windows 用 SAPI `ISpStream`（`SPBindToFile`）喂给与产品同一套识别器选择代码；Linux 用 `lingxi-voice transcribe`。评测入口放在各平台的测试或脚本目录，不进入产品按键路径。
> 3. **跑首批基线并出表：** macOS（本机 M3）、Windows（Windows-test）、Linux（Debian-test，sherpa-onnx 960ms greedy / beam / beam+热词）。表格对比各平台、各场景，给出结论：Windows SAPI 中文是否差到需要第三方模型（预计最可能受益），Apple 两条路由差多少，sherpa-onnx 在真人语音上是否守住合成语料的成绩、480ms 与 960ms 是否需要重选。
> 4. **有余力再做：** 写大模型后处理（B/D 组）的待批准 design spec，覆盖隐私开关、词库片段选择、本地校验器（参照 L2.B 校验器）、撤销和失败回退；先 spec 后计划，用户批准前不实现。
>
> **不在本轮范围：** fcitx5 宿主补全（双拼、中文标点、翻页、Qt 前端、打包和模型下载）；Debian x86 上共享内核按键 P95 超 5 ms 的优化（`key_tail_char` P50 Debian 2.3–5.8 ms、M3 1.0–2.2 ms，复测用 `core/crates/ffi/examples/installed_dictionary_latency.rs`）；Android 真机识别上屏验证（需要有 Google 账号和端侧模型的真机或模拟器）。这些单独立项，若顺手发现问题只记录，不扩大范围。
>
> **测试机规则：** 只用已授权 SSH 别名 `Debian-test`（Debian 13 x86_64，可 `sudo -n`；GUI 用 Xvfb + D-Bus；虚拟麦克风用 PipeWire `module-null-sink` + `module-remap-source`，用完 `pactl unload-module`）和 `Windows-test`（x64 MSVC；默认 shell 是 pwsh，profile 会打印 PSReadLine 报错，复杂命令写成 `.ps1` 用 `scp` 传过去再 `pwsh -NoProfile -File` 执行；并行连接会报 `Exceeded MaxStartups`，要退避重试；GUI 通过 Interactive/Limited 计划任务进入 zou 已登录会话）。Android 模拟器在 `Omarchy`。连接用严格主机密钥检查和 `IdentitiesOnly=yes`。源码、配置、输出按任务放独立目录（例如 `~/lingxi-voice-eval-<日期>`、`C:\Users\zou\lingxi-tasks\voice-eval-<日期>`），本地与远端源码用 SHA-256 核对一致。Debian-test 上有其他任务在用共享的 `~/.cache/sccache` 和 `~/.worktrees`、`~/.m3r-*`，不要动。执行前查磁盘。Debian-test 的 `~/.cargo/config.toml` 已统一为 sccache + `jobs = 8` + rsproxy 镜像，不要再加 mold。
>
> **工作方式：** 在独立 git worktree 和任务分支里开发；结论必须有实测数据和表格，不凭经验推测；评测脚本自身要有测试（例如 CER 计算、manifest 校验）。不使用 Keychain，凭据只放 `config.json`（宪法 §1）。录音和识别结果不写入日志或提交。
>
> **完成时报告：** 列出实际测过的平台、识别器、样本数和说话人数；给出分场景结果表和延迟 P50/P95/P99；说明哪些路由或场景没测到及原因；给出是否需要第三方模型、下一步先做哪个平台的建议。缺失的验证不记为通过。
