# Lingxi 功能定位

## macOS 语音输入

2027-01-02 修订。[使用与权限](../voice-input.md) · [设计](../superpowers/specs/2027-01-02-macos-voice-tier-routing-design.md) · [验收](../superpowers/verification/2027-01-02-macos-voice-tier-routing.md)

| 功能 | 生产入口 | 验证 |
|---|---|---|
| 三档设置、文字与录音授权 | [语音分区](../../apple/macos/Sources/InputController/PreferencesWindowController.swift)、[语音设置](../../apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift)、[独立录音配置](../../apple/macos/Sources/HostSupport/VoiceASRConfiguration.swift) | [切换与重开](../../apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift)、[撤权和恢复](../../apple/macos/Tests/VoiceHostWiringTests/VoiceCloudConsentTests.swift) |
| 采音、装配与发布 | [VoicePipeline](../../apple/macos/Sources/InputController/VoicePipeline.swift)、[VoiceHost](../../apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift)、[胶囊](../../apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift) | [回放](../../apple/macos/Tests/LingxiVoiceHostTests/VoiceReplayTests.swift)、[三档测试脚本](../../apple/macos/Scripts/test-voice-tiers.sh) |
| 系统双转写器、实验小模型 | [AppleTranscriber](../../apple/macos/Sources/LingxiVoiceHost/AppleTranscriber.swift)、[本地提供方](../../apple/macos/Sources/LingxiVoiceHost/LocalModelSpeechProvider.swift)、[助手](../../apple/macos/VoiceHelper/main.cpp) | [助手测试](../../apple/macos/Tests/LingxiVoiceHostTests/LocalModelSpeechProviderTests.swift)、[评测工具](../../tools/voice-eval/README.md) |
| 云端整段转录 | [本机检查](../../apple/macos/Sources/LingxiVoiceHost/CloudSpeechProvider.swift)、[授权复核](../../apple/macos/Sources/InputController/VoiceASRAdmission.swift)、[传输](../../apple/macos/Sources/CloudAI/VoiceASRTransport.swift) | [拒发与合成回放](../../apple/macos/Tests/LingxiVoiceHostTests/CloudSpeechProviderTests.swift) |

## 词源、构建与分发

| 要定位的行为 | 入口 |
| --- | --- |
| 固定词源版本、许可与语料处理 | [词源注册表](../../core/tools/corpus/sources.toml)、[Rust 引擎与数据约束](../../core/CLAUDE.md) |
| 万象词表、基础读音与 THUOCL 合并，Wiki/LCCC 计数 | [词库 Makefile 的 `vocab` 与 `counts`](../../core/Makefile) |
| 基础库成员裁剪与实际保留词表导出 | [`lx-build pack`](../../core/tools/lx-build/src/commands/pack.rs)、[语料评分与成员预算](../../core/tools/lx-build/src/score.rs) |
| 扩展词长筛选与实验性三字词补充 | [`filter-vocab`](../../core/tools/lx-build/src/commands/filter_vocab.rs)、[预算与读音回归](../../core/tools/lx-build/tests/filter_vocab.rs)、[实验配方](../eval/2026-12-09-dictionary-coverage-l2.md#复跑构建) |
| `.lx` 读取、基础与扩展组合 | [词典 crate](../../core/crates/dict/src/lib.rs)、[引擎 `Base`](../../core/crates/engine/src/base.rs)、[CLI 资源校验](../../core/crates/cli/src/commands/base.rs) |
| 独立下载、宿主选择与加载规则 | [平台边界](../architecture/platform-boundary.md#资源契约)、[独立分发设计](../superpowers/specs/2026-11-13-dictionary-distribution-design.md)、[Apple 宿主资源解析](../../apple/shared/Sources/LingxiDictionaryStorage/DictionaryHostResources.swift) |

## 辅助码

| 要定位的行为 | 入口 |
| --- | --- |
| 万象、墨奇码表生成与本机专用的待授权方案 | [`build_wanxiang.py`](../../core/tools/auxiliary/build_wanxiang.py)、[资源工具说明](../../core/tools/auxiliary/README.md) |
| 笔画码表生成与打包 | [`build_strokes.py`](../../core/tools/auxiliary/build_strokes.py)、[`package_strokes.py`](../../core/tools/auxiliary/package_strokes.py) |
| 发布门禁、首次下载范围与本地渠道 | [`release.py` 的 `validate_publication`](../../distribution/release.py)、[各平台共用的范围样例](../../distribution/fixtures/resource-scope/cases.json)、[`dev_local_channel.py`](../../distribution/dev_local_channel.py) |
| 官方词库的组装、发布与撤回 | [操作说明](../../distribution/README.md)、[`assemble.py`](../../distribution/assemble.py)、[`publish.py`](../../distribution/publish.py)、[`dictionary-release` 工作流](../../.github/workflows/dictionary-release.yml) |
| App 五平台发版、临时分支与安装包验收 | [标准发版流程](../../distribution/app-release.md)、[`app-build` 工作流](../../.github/workflows/app-build.yml)、[Linux 打包脚本](../../platform-only/linux/package-deb.sh)、[iOS `build-ios.sh`](../../apple/ios/Scripts/build-ios.sh) |
| App 版本号（查看与统一修改）、词库编号规则 | [`app_version.py`](../../distribution/app_version.py)、[`release.py` 的 `parse_version`](../../distribution/release.py)、[各端共用的编号样例](../../distribution/fixtures/release-id/cases.json) |
| 码表解析、多码词语匹配 | [`AuxiliaryIndex`](../../core/crates/engine/src/auxiliary/index.rs) |
| 辅助段按键、候选筛选与退出 | [引擎接入](../../core/crates/engine/src/engine/auxiliary.rs)、[筛选](../../core/crates/engine/src/auxiliary/filter.rs)、[C 接口](../../core/crates/ffi/src/host/auxiliary.rs) |
| Apple 按需下载、删除与更新 | [`DictionaryUpdateService`](../../apple/shared/Sources/LingxiDictionaryDistribution/DictionaryUpdateService.swift)、[应安装范围](../../apple/shared/Sources/LingxiDictionaryStorage/DictionaryResourceScope.swift) |
| Apple 码表选择、导入与旧设置迁移 | [`AuxiliaryTableLibrary`](../../apple/shared/Sources/LingxiDictionaryStorage/AuxiliaryTableLibrary.swift)、[macOS 切换](../../apple/macos/Sources/RustHostBridge/AuxiliaryTableSwitch.swift) |
| macOS 与 iOS 码表列表 | [共用行模型](../../apple/shared/Sources/LingxiDictionaryDistribution/AuxiliaryTableRow.swift)、[macOS 列表](../../apple/macos/Sources/InputController/AuxiliaryTableListView.swift)、[iOS 列表](../../apple/ios/LingxiApp/DictionaryResourceListView.swift) |
| Windows 设置窗口与输入预览 | [启动入口](../../nsh/desktop/App.tsx)、[显式设置窗口](../../nsh/desktop/SettingsWindow.tsx)、[预览菜单与窗口](../../nsh/desktop/Workbench.tsx)、[预览窗口归属与前台检查](../../nsh/desktop/src/window_input.rs)、[关窗保存测试](../../nsh/desktop/Workbench.test.tsx) |
| Windows 跨版本升级与系统键盘实测 | [升级步骤](../../platform-only/windows/README.md#2-try-the-upgrade-on-the-test-machine)、[TSF 并存升级设计](../superpowers/specs/2026-11-23-windows-tsf-side-by-side-upgrade-design.md)、[记事本验收](../guides/2026-12-25-system-input-method-checklist.md#windows) |
| Windows 运行时升级与退出 | [升级设计](../superpowers/specs/2026-11-23-windows-installer-upgrade-design.md)、[安装器入口](../../nsh/desktop/scripts/windows-upgrade.iss.inc)、[请求退出与文件恢复](../../nsh/desktop/scripts/windows-upgrade-files.ps1)、[事务测试](../../nsh/desktop/scripts/tests/windows-upgrade-files.test.ps1)、[安装后实测](../../nsh/desktop/scripts/tests/check-installed-app.ps1) |
| Windows 下载、码表库与设置页 | [共用更新器 `updates.rs`](../../platform-only/dictionaries/src/updates.rs)、[`dictionary_library.rs`](../../platform-only/windows/src/dictionary_library.rs)、[`OptionalDictionariesView`](../../nsh/desktop/OptionalDictionariesView.tsx) |
| Windows 可选扩展的启用、停用与故障说明 | [`dictionary_library.rs`](../../platform-only/windows/src/dictionary_library.rs)、[TSF 载入](../../platform-only/windows/tsf/src/dictionary.rs)、[`OptionalExtensionsView`](../../nsh/desktop/OptionalDictionariesView.tsx) |
| “无匹配候选”提示 | [macOS 面板](../../apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift)、[iOS 候选条](../../apple/ios/LingxiKeyboard/CandidateStripView.swift)、[Windows 候选窗](../../nsh/desktop/CandidateView.tsx)、[Windows 系统输入法弹窗](../../platform-only/windows/tsf/src/candidate_popup.rs)、[Android 键盘](../../platform-only/android/app/src/main/java/dev/lingxi/android/KeyboardView.kt)、[Linux 面板](../../platform-only/linux/fcitx5/src/engine.cpp) |
| Windows 辅助段按键 | [Workbench 宿主](../../platform-only/windows/src/host.rs)、[TSF 按键](../../platform-only/windows/tsf/src/keys.rs)、[TSF 运行时](../../platform-only/windows/tsf/src/runtime.rs) |
| Android 下载、设置页与键盘 | [`DictionaryInstall`](../../platform-only/android/app/src/main/java/dev/lingxi/android/DictionaryInstall.kt)、[`ResourceSettings`](../../platform-only/android/app/src/main/java/dev/lingxi/android/ResourceSettings.kt)、[`AuxiliaryCode`](../../platform-only/android/app/src/main/java/dev/lingxi/android/AuxiliaryCode.kt)、[设置界面](../../nsh/mobile/App.tsx) |
| Linux 码表读取、配置与按键 | [`auxiliary.h`](../../platform-only/linux/fcitx5/src/auxiliary.h)、[`engine.cpp`](../../platform-only/linux/fcitx5/src/engine.cpp)、[`keymap.h`](../../platform-only/linux/fcitx5/src/keymap.h)、[使用说明](../../platform-only/linux/fcitx5/README.md#辅助码) |
| Linux 词库下载与官方目录读取 | [`lingxi-dict`](../../platform-only/linux/dict/src/main.rs)、[与 Windows 共用的下载代码](../../platform-only/dictionaries/src/updates.rs)、[`official.h`](../../platform-only/linux/fcitx5/src/official.h)、[`dictionary_command.cpp`](../../platform-only/linux/fcitx5/src/dictionary_command.cpp) |
| 发布前清单、系统输入法检查与 Linux 下载器方案 | [发布前清单](../reviews/2026-12-25-dictionary-release-checklist.md)、[系统输入法检查](../guides/2026-12-25-system-input-method-checklist.md)、[Linux 下载器方案](../superpowers/plans/2026-12-25-linux-dictionary-downloader.md) |
| 使用方法与性能记录 | [辅助码使用指南](../guides/2026-11-13-auxiliary-code.md)、[性能记录](../reviews/2026-12-22-auxiliary-performance.md) |

## 候选窗口

[Windows 偏好设置](../../nsh/desktop/Preferences.tsx)和 [macOS 偏好设置](../../apple/macos/Sources/InputController/PreferencesWindowController.swift)只在候选窗口提供本地候选数（`page_size`，5–8，默认 8）和 AI 补充候选数（`l2_replacement_slots`，1–2，默认 2）。[逐页默认值、反馈和作用域](desktop-preferences.md) · [行导航与平台差异](../architecture/desktop-candidate-navigation.md) · [实测和限制](../superpowers/verification/2027-01-01-nsh-desktop-candidate-parity.md)

| 操作 | 实现与验证 |
| --- | --- |
| Windows 输入预览、展开及选词 | [控制器](../../nsh/desktop/workbenchController.ts)、[装行](../../nsh/desktop/candidate/candidate-layout.ts)、[显示和命中](../../nsh/desktop/CandidateView.tsx)、[原生回归](../../nsh/desktop/NativeUi.test.tsx) |
| Windows 前台按键与写入核验 | [捕获与队列](../../nsh/desktop/src/window_input.rs)、[隔离测试准备](../../nsh/desktop/scripts/tests/foreground-pack.sh)、[默认和原生套件](../../nsh/desktop/scripts/tests/foreground.ps1)、[活动桌面启动](../../nsh/desktop/scripts/tests/foreground-launch.ps1)、[模拟与实键对照](../../nsh/desktop/scripts/tests/foreground-observe.ps1)、[输入与选择断言](../../nsh/desktop/scripts/tests/foreground-driver.ts.in)、[宿主回执反例](../../platform-only/windows/tests/host_input.rs)、[六项失败与验证边界](../eval/2027-01-02-windows-foreground.md) |
| 系统候选与受控回包 | [TSF 路由](../../platform-only/windows/tsf/src/runtime.rs)、[系统授权](../../platform-only/windows/tsf/src/system_l2.rs)、[隔离宿主](../../platform-only/windows/tsf/tests/fixtures/run-l2-candidate-host.ps1) |
| Apple 展开与选择 | [macOS 导航](../../apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift)、[iOS 展示项](../../apple/ios/Sources/LingxiIOSLayout/IOSCandidatePresentation.swift)、[触摸](../../apple/ios/LingxiKeyboard/CandidateStripView.swift)、[读屏](../../apple/ios/LingxiKeyboard/KeyboardAccessibility.swift) |
| 回归与复测 | [合成用例](../../nsh/desktop/scripts/tests/candidate-parity.json)、[脚本自测](../../nsh/desktop/scripts/tests/desktop-parity.test.ps1)、[词库预检和采样](../../nsh/desktop/scripts/tests/desktop-parity.ps1) |

## 原生输入界面

[设计与验收口径](../superpowers/specs/2026-12-31-native-ui-design.md) · [实测、限制和回退](../eval/2026-12-31-native-ui.md)

| 要定位的行为 | 入口 |
| --- | --- |
| Windows 语言栏、输入模式与偏好设置 | [语言栏按钮](../../platform-only/windows/tsf/src/language_bar.rs)、[桌面使用说明](../../platform-only/windows/README.md#system-tsf-candidate-window) |
| Windows 收起、展开与选词 | [装行和列对齐](../../platform-only/windows/tsf/src/candidate_layout.rs)、[点击与编号](../../platform-only/windows/tsf/src/candidate_view.rs)、[弹窗、读屏与 GDI](../../platform-only/windows/tsf/src/candidate_popup.rs)、[DirectWrite 和 Direct2D](../../platform-only/windows/tsf/src/candidate_render.rs) |
| Android 配色和按键预览 | [系统色](../../platform-only/android/app/src/main/java/dev/lingxi/android/SystemPalette.kt)、[键帽配色](../../platform-only/android/app/src/main/java/dev/lingxi/android/KeyboardPalette.kt)、[键盘](../../platform-only/android/app/src/main/java/dev/lingxi/android/KeyboardView.kt)、[气泡形状](../../platform-only/android/app/src/main/java/dev/lingxi/android/KeyPreviewDrawable.kt) |
| Android 系统自动填充 | [字段策略](../../platform-only/android/app/src/main/java/dev/lingxi/android/EditorPolicy.kt)、[会话](../../platform-only/android/app/src/main/java/dev/lingxi/android/InlineSuggestionGate.kt)、[建议视图](../../platform-only/android/app/src/main/java/dev/lingxi/android/InlineSuggestions.kt)、[系统测试](../../platform-only/android/app/src/androidTest/java/dev/lingxi/android/SystemInlineAutofillTest.kt) |
| Linux 设置与 fcitx5 保存 | [GTK 窗口](../../platform-only/linux/settings/src/ui.rs)、[D-Bus](../../platform-only/linux/settings/src/dbus.rs)、[冲突检测](../../platform-only/linux/settings/src/state.rs)、[插件写入](../../platform-only/linux/fcitx5/src/config_apply.h)、[可选包](../../platform-only/linux/package-deb.sh) |

## 中文输入准确性与 AI 补查

[评测、复算与回退](../eval/2026-12-29-dictionary-accuracy.md) · [操作清单](../guides/2026-12-25-system-input-method-checklist.md) · [设计](../superpowers/specs/2026-12-29-dictionary-accuracy-design.md) · [云端授权与凭据迁移](../governance/privacy-and-cloud.md)

| 要定位的行为 | 入口 |
| --- | --- |
| 冻结、来源配对、分桶和放行 | [命令与限制](../../core/tools/corpus/README.md)、[`freeze` 和 `assess`](../../core/tools/corpus/corpus/accuracy_matrix.py)、[配对检验](../../core/tools/corpus/corpus/candidate_quality.py)、[拒绝反例](../../core/tools/corpus/tests/test_accuracy_matrix.py) |
| 跨段拼接与完整精确路径实验（默认关闭） | [特性](../../core/crates/engine/Cargo.toml)、[转移评分](../../core/crates/engine/src/scorer.rs)、[搜索竞争](../../core/crates/engine/src/lattice/beam.rs)、[整句候选](../../core/crates/engine/src/candidates/sentence.rs)、[学习与完整偏好回归](../../core/crates/engine/tests/learning.rs) |
| 许可、离线发现与独立建库 | [用途清单](../../core/tools/corpus/sources.toml)、[`lexicon discover`](../../core/tools/corpus/corpus/lexicon/discover.py)、[`APPROVED_VOCAB`](../../core/Makefile)、[构建与读音测试](../../core/tools/corpus/tests/test_discover.py) |
| 逐键、翻页、重开、选中和提交回读 | [正式归档回放](../../core/crates/ffi/tests/dictionary_accuracy.rs)、[`focus` 和 `selectable`](../../core/crates/ffi/tests/dictionary_accuracy/ablation.rs)、[尾键与初始化](../../core/crates/ffi/examples/installed_dictionary_latency.rs) |
| 独立拼音解码器（macOS 本地实验，默认关闭） | [模型包和推理](../../apple/macos/Sources/LocalContextModel/PinyinDecoder.swift)、[本地派发](../../apple/macos/Sources/AIProvider/ProviderDispatcher.swift)、[读音证明与融合](../../core/crates/ffi/src/host/local_decode.rs)、[隔离客户端验证](../../apple/macos/Tests/TrackBTests/PinyinDecoderIntegrationTests.swift) |
| 拼音解码训练与离线评测 | [数据与复现](../../core/tools/experiments/pinyin_decoder/README.md)、[训练](../../core/tools/experiments/pinyin_decoder/train.py)、[导出](../../core/tools/experiments/pinyin_decoder/export.py)、[评分](../../core/tools/experiments/pinyin_decoder/evaluate.py) |
| 兼容服务、获取模型与测试连接 | [共用向量](../../testdata/cloud-endpoints.tsv)、[Apple 地址](../../apple/shared/Sources/LingxiAIShared/CloudEndpoint.swift)、[Apple 连接检查](../../apple/shared/Sources/LingxiAIShared/CloudServiceCheck.swift)、[Windows 地址](../../platform-only/windows/src/endpoint.rs)、[Windows 连接检查](../../platform-only/windows/src/cloud_check.rs) |
| 自动与主动补查、在途复用及撤销 | [Scheduler](../../core/crates/ai/src/scheduler.rs)、[派发门禁](../../core/crates/ffi/src/host/l2/fallback.rs)、[`lx_host_ai_manual_l2`](../../core/crates/ffi/src/ai_abi.rs)、[C 头文件](../../core/crates/ffi/include/lingxi_track_b_ai.h)、[调度回归](../../core/crates/ffi/src/host/l2/tests/fallback_gates.rs) |
| 补查入口与反馈 | [macOS 输入控制器](../../apple/macos/Sources/InputController/InputController.swift)、[iOS 键盘](../../apple/ios/LingxiKeyboard/KeyboardRootView.swift)、[iOS 协调器](../../apple/ios/Sources/LingxiIOSAI/IOSAIKeyboardCoordinator.swift)、[Windows nsh 预览](../../nsh/desktop/Workbench.tsx)、[工作台桥接](../../platform-only/windows/src/l2.rs) |

## 候选全序与上屏学习

[行为契约](../superpowers/specs/2027-01-01-candidate-ranking-design.md) · [回放脚本](../../apple/Scripts/check-candidate-ranking.sh) · [结果与缺口](../eval/2027-01-01-candidate-ranking.md) · [按键与首帧门槛](../../apple/Scripts/check-candidate-latency.sh) · [原生验收与取舍](../eval/2027-01-01-candidate-ranking-native.md) · [客户端检查](../guides/2026-12-25-system-input-method-checklist.md#候选顺序与文档确认)

| 要定位的行为 | 入口 |
| --- | --- |
| 隔离上一笔提交，按本次组合搜索，统一切页 | [组合与查询](../../core/crates/engine/src/engine.rs)、[评分](../../core/crates/engine/src/scorer.rs)、[候选合并](../../core/crates/engine/src/candidates/evidence.rs)、[全页对照](../../core/crates/ffi/tests/dictionary_accuracy/ranking.rs) |
| 普通项默认两次、分段一次、AI 新词首次只收录 | [主动意图与阈值](../../core/crates/engine/src/selection.rs)、[组合结算](../../core/crates/engine/src/engine/learning.rs)、[读音与置首顺序](../../core/crates/engine/src/engine/selection.rs) |
| 换首历史、容量、迁移和重开 | [读音桶](../../core/crates/learning/src/preferences.rs)、[个人表达](../../core/crates/learning/src/expressions.rs)、[世代读写](../../core/crates/learning/src/tsv/generation.rs) |
| 已有项原位标星，满页不挤占末项 | [L2 投影](../../core/crates/ffi/src/host/l2_promotion.rs)、[迟到与补查测试](../../core/crates/ffi/src/host/l2/tests/selection_preference.rs) |
| 写入意图、文档确认、取消与重复回执 | [FFI](../../core/crates/ffi/src/host/selection_intent.rs)、[引擎结算](../../core/crates/engine/src/engine/deferred.rs)、[跨调用回归](../../core/crates/ffi/tests/selection_intent.rs) |

## 按键、候选与验证

| 要定位的行为 | 入口 |
| --- | --- |
| macOS 按键、普通候选与上屏 | [`InputController.handle`](../../apple/macos/Sources/InputController/InputController.swift)、[候选面板](../../apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift)、[共享 FFI 宿主](../../core/crates/ffi/src/host.rs) |
| 完整码查询、选词回放与每键 P50/P95/P99 | [`lingxi query`](../../core/crates/cli/src/commands/query.rs)、[`lingxi eval`](../../core/crates/cli/src/commands/eval/mod.rs)、[候选诊断](../../core/crates/cli/src/commands/eval/diagnostics.rs) |
| 云端 L2 请求、现行读音证明、补充与选择 token | [macOS `PredictionCoordinator`](../../apple/macos/Sources/InputController/PredictionCoordinator.swift)、[ProviderDispatcher](../../apple/macos/Sources/AIProvider/ProviderDispatcher.swift)、[Rust FFI L2](../../core/crates/ffi/src/host/l2.rs)、[引擎 proof](../../core/crates/engine/src/engine/l2.rs) |
| macOS 近期键入历史准入、目标回读、请求与选择撤销 | [InputController](../../apple/macos/Sources/InputController/InputController.swift)、[OwnCommitReceipt](../../apple/macos/Sources/InputController/OwnCommitReceipt.swift)、[UserHistoryContext](../../apple/macos/Sources/InputController/UserHistoryContext.swift)、[PredictionCoordinator](../../apple/macos/Sources/InputController/PredictionCoordinator.swift) |
| 历史设置、敏感筛查、JSONL 留存与清空 | [UserHistoryPersistence](../../apple/macos/Sources/InputController/UserHistoryPersistence.swift)、[偏好设置](../../apple/macos/Sources/InputController/PreferencesWindowController.swift) |
| 本地 L2 的候选预览与原位标星 | [本地候选预览与严格 proof](../../core/crates/ffi/src/host/local_context_score.rs)、[共享模型输入与选优](../../core/crates/ai/src/local_context_score.rs)、[macOS 本地上下文模型](../../apple/macos/Sources/LocalContextModel/LocalContextSession.swift) |
| 近期键入历史与离线实验 | [固定回放夹具](../../core/tools/experiments/typing_context/manifest.json)、[Rust JSONL 回放](../../core/crates/cli/examples/local_context_replay.rs)、[Python 语料校验](../../core/tools/experiments/local_context_replay.py)、[验收记录](../eval/2026-12-09-l2-typing-context.md) |
| L2 受控响应的调度、发布、可见及选择回归 | [Rust FFI 云端回放](../../core/crates/ffi/tests/cloud_l2_end_to_end.rs)、[macOS 端到端补词](../../apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift)、[macOS 面板选择](../../apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift) |
| macOS 即时键盘输入到 AppKit 绘制 | [原生 `MixedInputUILatencyTests`](../../apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift) |
| 共享输入行为与发布候选验收 | [键盘输入规范 v2.0](../superpowers/plans/2026-10-20-keyboard-input-v2-spec.md)、[候选质量门槛](../superpowers/specs/2026-11-20-candidate-quality-design.md)、[2026-12-09 回放记录](../eval/2026-12-09-dictionary-coverage-l2.md) |
