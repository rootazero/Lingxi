# macOS 三档语音输入验收

2027-01-02 修订。[批准设计](../specs/2027-01-02-macos-voice-tier-routing-design.md) · [使用和复测](../../voice-input.md) · [评测工具](../../../tools/voice-eval/README.md)

**系统识别仍为默认。本地小模型为实验档。** 已验证三档的选择、隔离回放与发布判定、已安装的中英文系统转写器、指定模型的真助手和签名包启动。没有授权的真人录音，无法给出真人 CER、完全正确句、首预览或终稿 P50/P95。缺少第三方服务实测，无法判断公网转录性能、准确率、费用或服务端留存行为。

## 对照与取舍

以下为[设计中的源码对照](../specs/2027-01-02-macos-voice-tier-routing-design.md#方案与依据)。只对照行为，没有跨项目性能排名。

| 项目与提交 | 对照位置 | 本次验收关注点 |
|---|---|---|
| opentypeless `f37954052` | `src-tauri/src/pipeline.rs` 的 `should_finalize_stt_task` | 取消、切换、失焦与旧会话回调 |
| hex `d3ae92c9e` | `src/dictation.rs` 的 `finish_with_tail`、`cancel` 和词尾测试 | 松键排空尾音，取消无输出 |
| vocotype-cli `98f9c689c` | `app/transcribe.py` 的 `_max_session_bytes`、`_transcribe_once` | 录音大小上限与松键后整段发送 |
| voco `fab85ee34` | `src/voice_views.blood`、`src/runtime.blood` 的 `EV_CLOUD_ASR_REQ` | 设置页展示数据去向，按所选方式装配 |
| 灵犀 `9a1ee76e` | `apple/macos/Sources/InputController/VoicePipeline.swift`、`platform-only/linux/voice/src/native.rs` | 从固定 Apple 装配迁移，使用已有流式模型格式和独立助手签名流程 |

保留现有采音和提交，仅小模型隔离进程。全部内嵌会把模型故障带入键盘宿主，拆出所有语音又需迁移权限和焦点处理。目录使用可选文件 `URL?` 表示选择或未选择，保留中文、空格并沿用设置校验。设置页检查语言和文件存在，进程启动时校验内容，避免在设置页开第二个助手。转录地址、密钥、授权和文字润色分开，云端不展示检查文字，不二次润色。具体替代方案见设计取舍表。

## 首轮复核环境和结果

下文至「完整分支复核」之前为分阶段记录。最终代码的测试数、性能和代码规模见[末轮验收](#2027-01-02-修订完整分支复核)。

M3（Mac15,10），arm64，macOS 27.3.1（26C91），Swift 6.4.4。工作树内 `VROOT=$PWD/.build/voice-tier`、`CARGO_TARGET_DIR=$PWD/core/target`。Rust 使用 `apple/Scripts/cargo-guarded.sh`，Swift 调试测试使用 `--cache-path "$VROOT/cache" --scratch-path "$VROOT/mac" --jobs 2` 及调试 `libffi.a`，共享包用 `$VROOT/shared`。证据文件在本机 `$VROOT`，不提交截图、录音或逐条结果。

| 项目 | 实际结果和范围 |
|---|---|
| `bash apple/macos/Scripts/test-voice-tiers.sh test` | 退出 0。格式检查通过，Rust ai 481 项、FFI voice_abi 13 项。助手在 macOS 筛选测试前构建。启用 `LINGXI_VOICE_LOCAL_SYNTH_TEST=1`，macOS XCTest 109 项中 106 通过，3 项有条件跳过。Swift Testing 各目标报告 67、15、18、232、199 项，Apple 合成检查另行启用。共享语音 10 项通过。详见 `task8-test.log` |
| AppKit 设置和胶囊 | 真实偏好设置视图离屏切换、重开，测试覆盖独立开关、云端隐藏润色、丢失目录、旧下载失败被丢弃、撤权失败保持暂停、恢复时两文件复读、预警和等待状态隔离。`task8-green4.log` 中 XCTest 28 项、Swift Testing 67 和 27 项通过。`task8-settings-{0,1,2}.png` 分别为系统、实验、云端，截图取于系统资源异步查询期间 |
| 音频、输出与键盘 | 合成音调 10 包累计 16,000 帧，逐包等待后送入下一包，无观察到缺包，不能外推真实麦克风丢帧率。三档测试客户端各读到一次预期终稿，学习快照不变，两条新路径在录音时键入拼音，松键后继续选词。覆盖松键排空、重复结束、取消、输入路由变化、焦点变化和旧会话隔离。云端另以 URLProtocol 验证一次发送、撤权拒发、迟到响应拒绝及不调用润色 |
| Apple 真转写器 | `LINGXI_VOICE_LIVE_TEST=1` 定向运行 `installedApplePreflightUsesSyntheticAudioOnly`，中文 Speech 63,242 帧、英文 Dictation 36,488 帧，各进入一次模拟发送。`VoiceLiveTests` 中英文合成音调传输通过，法语缺已安装模型而跳过，没有下载。见 `task8-apple.log`、`task8-tones.log` |
| 本机小模型与评测 | 中英合成流及重启通过。`lingxi-voice-eval --route local` 直接使用签名包内助手，3,952 ms 中文合成音频 fast 与 realtime 各一次，非空终稿，实时首预览 1,143 ms，末块至终稿 110 ms，不含模型准备。Python 评测单测 30/30。`LINGXI_VOICE_EVAL_DIR` 未设置，`bash tools/voice-eval/scripts/run-macos.sh` 按设计退出 1，未运行真人比较。见 `task8-signed-eval.log`、`task8-python.log`、`task8-no-eval.log` |
| 签名构建 | `env -u LINGXI_FFI_ARCHIVE bash apple/macos/Scripts/build-input-method.sh --app-only --manual-dictionaries --allow-dirty --dist "$VROOT/dist"` 通过。ad-hoc `Lingxi.app`，主程序 arm64，助手 x86_64 与 arm64，`codesign --verify --strict --deep` 和助手单独检查通过，清单 `generated.voiceHelperUnsignedSha256` 为 `c4b143e60421d69737887d2c77d31580af9dfc1c24792b0e57e484cf5876c919`。资源扫描无模型、音频和词库。开发构建标记 dirty，未安装、未激活、未发布。见 `task8-build.log`、`task8-finalinspect.log` |
| 隔离启动 | 临时 HOME、CFFIXED_USER_HOME，临时词库路径放合成测试文件避免无词库弹窗。sandbox-exec 禁网络、用户配置、同名 IMK 端口注册和临时目录外文件写。直接启动签名主程序，3 秒后仍存活，测试进程发送 SIGTERM 清理。`task8-finallaunch.log` 只证明启动。以上视图和终稿由独立测试宿主验证 |

构建曾因打包期间源码变化被门禁拒绝，稳定源码后复测。另一轮完整构建发现签名使 `__LINKEDIT.vmsize` 跨页，去签结果仅第 4274 字节不同。无权限的链接器产物在临时副本使用主宿主相同权限规范化后，`cmp` 全文件相等。保留真实签名权限检查和篡改拒绝。复现记录在 `task8-repro.log` 和 `task8-gate-{red,green}.log`。

32 项构建门禁全部通过，按声明顺序分三批执行真实 Git、Mach-O、签名与隔离 DMG 夹具，耗时分别为 81.961、218.006、55.938 秒，逐名核对 `task8-gates-after-{0,1,2}.log`。首次 31 项门禁一项子进程超时，图标篡改单独重跑及随后两轮分组均通过。新增跨页夹具先复现摘要失败，修复后能签名、复用并拒绝改动一个非必需符号字节。`task8-short.log` 另验证三档在准备阶段立即松键均取消，未启动采音、识别或发布。

## 性能与规模

`bash apple/macos/Scripts/test-voice-tiers.sh compare` 读取任务 1 的 `baseline.log`。当时 HEAD `388ae6ac` 相对 `9a1ee76e` 仅有文档差异。相同机器和调试配置，筛选 `VoicePerformanceTests|VoiceReplayTests|VoiceHostWiringTests`，预热后启动 5 轮，每轮 20 次假识别，热启动每轮 19 次。表内取各轮对应分位的中位数，进程 CPU 为每 20 次的中位耗时。RSS 是进程高水位，不能证明泄漏与否。冷启动仅每轮第 1 次，不报告单轮 P95。虚拟超时只测执行开销。所有时间单位为毫秒。

| 观测项 | 任务 1 基线 | 本轮最后复测 |
|---|---:|---:|
| 首次创建至采音 | 5.804 | 7.638 |
| 热启动至采音 P50/P95 | 0.418 / 0.798 | 0.411 / 0.894 |
| 后端首预览至面板状态 P50/P95 | 0.049 / 0.154 | 0.051 / 0.123 |
| 松键至原文接受 P50/P95/P99 | 2.214 / 2.658 / 3.049 | 2.326 / 2.748 / 3.593 |
| 虚拟超时回调 P50/P95 | 2.391 / 3.103 | 2.714 / 3.088 |
| 创建至完成与释放 P50/P95 | 8.854 / 9.983 | 8.992 / 9.853 |
| 用户态 / 内核态 CPU | 97.860 / 24.601 | 115.050 / 26.380 |
| 5 轮峰值 RSS 中位 / 最大，字节 | 76,005,376 / 78,168,064 | 76,922,880 / 77,152,256 |

**无法证明提速。** 首次比较同时执行新增的十包转换，松键 P50/P95 为 2.308/2.759 ms，用户态 CPU 112.03 ms。用同一二进制 `--skip-build` 交替 ABBA 三组诊断，仅切换该额外并发用例，每种 6 轮。无额外转换时用户态 CPU 103.64 ms，有时为 120.14 ms。对应松键 P50/P95 分别为 2.339/2.829 和 2.149/2.860 ms。进程 CPU 对并发负载敏感。将该用例移到单独的 `VoiceStreamingReplayTests` 后，完整集成脚本仍运行它，原基准筛选恢复既有负载。第一次恢复负载复测为 2.456/3.055 ms，用户态 CPU 118.61 ms。保留各轮结果，不能把差异全部归因于这一个用例，仍需专门隔离宿主和系统负载复核。见 `task8-metrics.log`、`task8-mixmetrics.log`、`task8-finalmetrics.log` 和 `task8-controlled-metrics.log`。

任务 1 另有历史同机 ABBA 五组对照 `9a1ee76e` 与 `4145db48`，各 10 轮，松键 2.340/2.729 → 2.236/2.612 ms，旧版单次 184.031 ms 离群值保留。这一组只覆盖当时版本。任务 4 真助手中英文合成各三次，100 ms 分包非实时，冷启动 1,332.6–1,411.7 ms，末包至终稿 30.8–63.7 ms，助手 CPU 1,640.8–1,855.2 ms，峰值 RSS 497.8–595.3 MiB。该历史样本与假识别的宿主时间和内存不可直接比较。

另用 `git archive` 分别取 `9a1ee76e` 和 `831890d4`，同机预热后仅运行 `VoicePerformanceTests`。每批按旧新新旧交替五组，各版本 10 轮 × 20 次，以下仍为每轮统计量的中位数。首批旧版单轮 P95 最高 53.590 ms，计入汇总。原始统计保留在 `final-pair` 和 `confirm-pair`。隔离测试的 P95 略低，RSS 增约 0.9 MiB。结合上面的集成结果，无法确认稳定提速，也不能外推到真人转录。

| 批次，旧版 → 新版 | 松键 P50 / P95，ms | 用户态 CPU，ms | 峰值 RSS，字节 |
|---|---|---|---|
| 1 | 2.433 / 2.834 → 2.449 / 2.707 | 90.71 → 85.13 | 68,444,160 → 69,369,856 |
| 2 | 2.330 / 2.709 → 2.284 / 2.647 | 86.93 → 85.24 | 68,386,816 → 69,287,936 |

`eed1bba9` 另修复旧窗口覆盖识别方式、恢复确认未展示录音开关、保存失败后语言控件停留在查询中。原实现三项回归共 11 处断言失败，修复后 32 项 XCTest 及 70 项 Swift Testing 通过。设置保存前复读并合并本次修改的字段，同字段冲突要求重选，防止整份旧快照重新开启录音上传。

同口径生产行数从 `9a1ee76e` 的 macOS 来源 50,192、共享 60,349、助手 0，至 `eed1bba9` 变为 51,573、60,556、145，分别增加 1,381、207、145，合计净增 1,733 行。`git diff --numstat` 对上述范围为新增 2,003、删除 270。统计范围包括混合职责文件，排除测试、评测和文档，详见[脚本](../../../apple/macos/Scripts/test-voice-tiers.sh)。未达到代码减半，亦无百倍性能提升证据。

## 2027-01-02 修订，完整分支复核

下表以最终代码 `9768eb99` 为准，基线为 `9a1ee76e`。前文保留各阶段的实测快照，统计范围有重叠，不将不同命令的测试数相加。以下日志均位于工作树的 `.build/voice-tier/`。

| 检查 | 实测结果 |
|---|---|
| `apple/Scripts/cargo-guarded.sh cargo test --workspace --locked` | 2,740 项通过，23 项按原配置忽略。完整语音集成脚本中的 Rust 测试 498 项通过。见 `branch4-core.log`、`branch4-tiers.log` |
| macOS 未筛选 `swift test --skip-build` | 使用集成脚本刚构建的同一调试产物。XCTest 1,933 项含 43 项跳过，Swift Testing 报告 648 项、10 条跳过提示，零失败。跳过项涉及未配置的语料、模型、性能和设备测试等。Apple 共享包另跑 177 项通过。见 `branch4-broad.log`、`branch4-shared.log` |
| 启用合成回放 | `LINGXI_VOICE_LOCAL_SYNTH_TEST=1` 本地小模型测试通过。单独设 `LINGXI_VOICE_LIVE_TEST=1`，中英文系统模型和云端本机预检通过，法语需下载而跳过。模拟服务各返回一次，事件流各只有一个服务终稿。见 `branch4-apple.log` |
| 校验与启动 | 在干净工作树构建 `--app-only --manual-dictionaries`，未用 `--allow-dirty`。32 项构建安装门禁分 11、11、10 全部通过。临时签名通过 `codesign --verify --deep --strict`，隔离启动 3 秒后主动结束。见 `branch4-gates-*.log`、`branch4-build.log`、`branch4-verify.log`、`branch4-launch.log` |
| 评测 | Python 31 项通过。用包内助手回放 3,952 ms 中文合成录音，快速和实时各一次，均返回非空终稿。实时加载 1,703 ms，首预览 1,147 ms，末包至终稿 98 ms，后两项不含加载。见 `branch4-eval.log`、`branch4-signed.log` |

### 回归与边界

- 云端等待时再次按下会清空第二次按下的状态，随后松键无效。现在按生效配置版本替换会话。重复听写只提交第二次终稿，在途请求超出首次松键后 20 秒则取消并拒绝迟到回复。
- 系统和小模型的文字润色派发前、采用前复核当前应用。未知或禁用 AI 的应用保留原文。检测到安全输入收紧即废弃本次会话，在途取消无法撤回已发字节。未验证完全没有宿主事件的短暂变化。
- 云端音频的模拟传输在口述验证码后接时长、域名句点前拆段时各曾收到 364 字节，修复后均为零。另测拆读关键词和数字粘连、连字符、混读及跨片段。19 组敏感样本拒发，11 组普通样本仅发一次，另有 396 种验证码边界组合与分段传输用例。账单、价格、版本号均有允许用例。测试范围内通过，仍可能因系统转写、标点和语义歧义产生漏检或误拒。
- 解决普通偏好入口重开后语言查询不恢复，以及评测脚本把旧小模型文件列入本轮的问题。补齐测试包的语音助手、构建副本、签名权限和许可，保留原生产检查。一次并行修改源码的构建因源码指纹不匹配被拒，随后在固定提交重新构建并通过。
- 旧说明将麦克风和语音识别视为两项独立权限，只列出一个 Apple 转写器。按实际实现改为检查麦克风权限与模型可用性，记录两种转写器。更正系统契约曾将 Core ML Whisper 列为已有实现的描述，限定桌面偏好表对应的平台，为功能定位表补齐语音入口。

### 最终复测与代码规模

与前文相同范围，最终 macOS 来源 51,685 行，共享 60,682 行，助手 145 行。新增 2,247、删除 276，净增 1,971 行。未达到减半目标。与基线相比，原来的筛选命令在新版会同时运行新增的装配测试，不能将整个进程的 CPU 变化等同于一次语音操作的成本。

| 假识别调试基准，旧版 → 最终版本 | 松键 P50 / P95，ms | 用户态 / 内核态 CPU，ms | 峰值 RSS 中位数，字节 |
|---|---|---|---|
| 集成筛选，5 轮 × 20 次 | 2.214 / 2.658 → 2.216 / 3.166 | 97.860 / 24.601 → 120.052 / 28.142 | 76,005,376 → 77,103,104 |
| 单独运行 VoicePerformanceTests，旧新新旧交替 5 组，每版 10 轮 × 20 次 | 2.070 / 2.586 → 2.107 / 2.556 | 85.050 / 21.238 → 84.884 / 20.715 | 68,370,432 → 69,345,280 |

各项取对应轮次分位数或进程计量的中位数。集成筛选中松键 P95 增约 19%，新版最高一轮 8.490 ms，保留全部轮次。为分离并发装配用例的影响，从两个固定提交导出相同路径，在同机预热后交替运行。独立回放松键 P95 略降，P50 略升，热启动 P95 从 0.866 升至 0.930 ms，进程峰值中位数增加约 0.93 MiB。集成测试的变慢未在独立回放中同幅重现，具体原因仍待确认。没有稳定提速或百倍提升证据。见 `baseline.log`、`compare.log`、`branch4-performance.log`、`branch4-pair/{old,new}.samples`。以上不测实际服务延迟。

### 补充决策与暂缓项

完整的产品方案、交互和实现取舍见[设计记录](../specs/2027-01-02-macos-voice-tier-routing-design.md#取舍记录与验收)。以下记录验收中影响复现和数据去向的决定。

| 采用的做法 | 考虑过的做法 | 依据与局限 |
|---|---|---|
| 交接使用工作树相对路径和目录对照 | 仅列文件名 | 避免多平台同名模块被误认，需保持路径有效 |
| 开发前记录基线，保留原始计量在工作树 | 完工后只对当前版本计时 | 没有原始对照无法解释波动，删除本地构建目录会丢失分轮记录 |
| 仅本地临时签名与模拟转录服务 | 替换在用输入法，连接真实服务 | 避免影响现用输入和发送录音，代价是没有线上兼容性或真实目标应用证据 |
| 设置契约由六个字段改为九个并继续精确断言，目录为可选文件 URL | 放宽结构断言或将目录保存为任意字符串 | 保留结构回归保护，限制非本机地址。旧配置缺少新必填字段时沿用系统档，损坏配置不外发 |
| 保存时保留其他窗口刚改的字段，同字段冲突刷新后重选 | 整份覆盖旧设置 | 防止重新开启上传，冲突时多一次选择 |
| 单独识别口述数字和地址分隔符，保留原文和句读边界 | 全文去分隔符，或只读空格分词 | 两种简化均曾漏检敏感信息，也会误伤普通英语。识别结果仍可能有歧义 |

早期未筛选测试超时已由末轮完整运行覆盖。独立 Swift 测试仍需先构建助手，统一脚本已包含此前置步骤。历史上的同址授权、回放事件数、普通版本号、在途截止和旧评测文件问题已有回归。未处理历史并发警告，涉及 `InputController.swift`、`CloudSettingsTests.swift`、`AuxiliaryRuntimeBridgeTests.swift`。本轮没有 Intel 原生运行证据。

### 未筛选运行的跳过明细

下列名称来自本轮测试日志。三项 Apple 传输测试和一项本机预检已另行启用，法语设备模型仍缺失。

- Rust（23）`production_auxiliary_latency_percentiles`、`production_auxiliary_lookup_latency`、`production_correct_input_and_edit_recall`、`production_sentence_first`、`navigation_perf`、`host::local_context_score::tests::offline_local_validation_and_apply_distribution`、`ablation::exact_readings`、`ablation::focus`、`ablation::selectable`、`archived_dictionary_replay`、`archived_local_learning_replay`、`archived_segmented_choices_commit_the_whole_input`、`explicit_full_reading_survives_reopen_across_schemes`、`passive_sentence_preserves_every_partial_and_complete_page`、`replay_all_schemes_stable`、`short_join_remains_first_for_a_locked_prefix_only`、`stable_archive_order`、`formal_resource_engine_key_latency`、`productive_probes_enter_the_first_l1_page_and_commit_exactly`、`real_ffi_navigation_measurement`、`tables::tests::full_capacity::dated_full_capacity_records_migration_and_warm_path_percentiles`、`tables::tests::full_capacity::full_capacity_churn_records_index_and_resident_high_water`、`parameter_matrix_pack_smoke`
- Swift Testing（10）`actualPinnedModelPackagePassesWithoutInference()`、`selectionPreferenceScenarios()`、`installedApplePreflightUsesSyntheticAudioOnly(identifier:)`、`sealedFinalExportsProductionScoresOnce()`、`corpusNativeReplayScoresFrozenFrames()`、`offlineCopyVerifiesManifestAndRejectsCorruption()`、`nativeScoringArmDistributions()`、`calibrationReplayUsesProductionScorer()`、`pinnedNativeGraphScoresBothArmsAndAlignsSources()`、`nativeColdLoadDistribution()`
- AIProviderTests.LocalTranslationTests（3）`testActualHelperCrashFailsRequestAndNextActionRestarts`、`testActualNativeModelTranslatesBothDirections`、`testActualQueuedReplyCannotMatchAnotherControllersReusedIDs`
- AIProviderTests.PinyinDecoderTests（4）`testDecoderDoesNotNeedL1Preview`、`testDecoderRejectsIncompleteOrUnboundedPathsAndRespectsSegmentation`、`testExplicitImportAndCorruptReplacementKeepsPreviousPackage`、`testImportPreservesUnverifiedDirectoriesWithPackageFileNames`
- FFIBridgeTests.CandidateSliceFFITests（3）`testOwnedSliceSurvivesSubsequentCalls`、`testRealBackendDisplayPinyinAndL2SelectionStaleSemantics`、`testRealBackendSetSchemeAndSetJianpinReturnOwnedFrames`
- FFIBridgeTests.HostDomainFFITests（1）`testRealDomainDictionaryContributesCandidates`
- FFIBridgeTests.L2PromotionFFITests（3）`testCanAcceptInputKeyIsStaticCallAndFailsClosedAfterDestroy`、`testNoCalibrationReadinessIsNotApplicableAndApplyIsRejected`、`testStaleGenerationIsRejected`
- FFIBridgeTests.StatisticsFFITests（3）`testCompleteSnapshotConversion`、`testDateAddressedLiveAndSavedDecodeTheSamePartialFixture`、`testSetLearningEnabledInvokesCABIAndStopsStatistics`
- LingxiVoiceHostTests.VoiceLiveTests（3）`testInstalledChineseModelTransport`、`testInstalledEnglishModelTransport`、`testInstalledFrenchModelTransport`
- NavigationPerformanceTests.NavigationPerformanceTests（1）`testSyntheticLayoutMeasurement`
- NavigationPerformanceTests.PersonalExpressionPerformanceTests（1）`testFivePersonalExpressionScenarios`
- NavigationPerformanceTests.SwiftFFINavigationPerformanceTests（1）`testRealFFINavigationMeasurement`
- PanelGeometryTests.PanelRenderHarnessTests（1）`testRenderCollapsedAndExpandedPanels`
- TrackBTests.ContinuationQualityTests（1）`testNativeFoundationModelsQualityRequiresExplicitAuthorization`
- TrackBTests.GeneralExpressionL1ControlTests（1）`testConfiguredOrdinaryL1Controls`
- TrackBTests.GeneralExpressionQualityTests（7）`testConfiguredDevelopmentDecoderDiagnostics`、`testConfiguredProviderQuality`、`testFrozenFixtureDictionariesAndSelectedPrefixes`、`testFrozenReplay`、`testReplayClearsQueuedSyntheticHistoryBeforeEachCase`、`testReportedExamples`、`testReportedExamplesWithRealResources`
- TrackBTests.LiveCloudCandidateTests（1）`testLiveCloudCallbackPublishesVisibleSelectableCandidate`
- TrackBTests.MixedInputUILatencyTests（2）`testProductionInputToPanelLatency`、`testWindowServerFirstCandidate`
- TrackBTests.NativeQualityMeasurementTests（1）`testAuthorizedPhase`
- TrackBTests.PinyinDecoderIntegrationTests（5）`testEditRevokesDecoderBeforeDelivery`、`testHistoryWithLongFirstCandidateTerminatesOnceWithoutScoring`、`testOfflineDecoderCompletesWithHistoryWhenScorerUnavailable`、`testOfflineDecoderPublishesAndSelectsMissingL1Candidate`、`testUnselectedAndMissingPackageKeepL1Offline`
- TrackBTests.PreferencesAuxiliaryTableTests（1）`testRealTablesThroughTheLocalChannel`

## 未验证项

- 未操作用户配置、未激活或安装输入法、未录制麦克风。没有真实设备拔插、系统授权弹窗或全局辅助功能事件的本轮人工证据。输入路由断开只模拟了回调。
- 未验证签名宿主在真实 IMK 目标应用中的富文本、焦点切换与可见文字。测试客户端读回及 `accepted` 不能保证任意应用显示成功。配置和授权的动作由隔离控制器测试，未人工操作系统目录选择面板和密钥弹窗。
- 没有真人同批比较、法语已安装模型、外部语音服务或真实授权撤回后的服务端行为证据。模拟服务只能证明请求和本地结果处理边界。没有对真实语音误检、漏检或真实网络稳定性作结论。
