# 辅助码表验证记录（2026-12-24）

- 范围：分支 `feat/aux-code-tables`，起点 `de0f9f61`，被测代码截至 `eb43d8da`。
- 提交号：分支合并前压缩成了一个提交。除起点 `de0f9f61` 外，本文引用的提交号都是压缩前的，仓库历史中已查不到。压缩时代码与 `eb43d8da` 相同，只改了文档。
- 设计：[2026-12-22-auxiliary-code-tables-design.md](../superpowers/specs/2026-12-22-auxiliary-code-tables-design.md)
- 性能原始数据：[2026-12-22-auxiliary-performance.md](2026-12-22-auxiliary-performance.md)

## 1. 结论

- 自动测试中没有发现本分支引入的失败。剩余 3 项失败在起点 `de0f9f61` 上同样出现，见第 3 节。
- 五项缺陷都有修复前失败、修复后通过的记录，见第 4 节。
- 以下内容没有验证，不能当作通过：真实笔画码表；macOS、Windows 安装为系统输入法后的实际打字；iOS 与 Android 真机。逐项见第 2 节。

## 2. 各平台

| 平台 | 已运行 | 结果 | 未运行及原因 |
| --- | --- | --- | --- |
| 共享内核 | `cargo fmt`、`clippy -D warnings`、`cargo test --workspace` | 2605 过，0 败，12 忽略 | 12 项标记为忽略的测试 |
| 发布工具 | `distribution` 单元测试 | 49 项，0 败，跳过 2 | 跳过项需要 PowerShell，本机没有 |
| 码表工具 | `core/tools/auxiliary` 单元测试，读取真实万象源表 | 43 项，0 败，跳过 1 | 真实笔画打包：本机没有官方原始文件 |
| Apple 共享包 | `swift test` | 165 过，0 败 | 无 |
| macOS | `swift test`；本地渠道下载、切换、断网重试和删除 | 1 项既有失败，其余通过；本地渠道流程通过 | 安装为系统输入法后的实际打字：需要用户同意安装 |
| iOS | 宿主测试；链接真实内核的测试；模拟器 App 测试 | 宿主 321 过；后两组各 1 项既有失败，其余通过 | 真机、VoiceOver 朗读：未安排。真实渠道下载：App 测试进程不能启动本地服务，只用网络替身 |
| Windows | 在 Windows 测试机运行宿主测试；在登录桌面运行 TSF 测试 | 宿主 401 过，TSF 47 过，0 败 | 注册为系统输入法后的实际打字、读屏、TSF 占用码表时的删除：需要用户同意安装 |
| Android | API 36 arm64 模拟器；键盘测试使用真实基础词库 | 安装与下载 27/27，辅助码 13/13，系统键盘 10/10（连跑 8 遍），输入连接与设置页 4/4 | 真机：未安排。真实渠道下载：没有可用的 HTTPS 渠道，只用本地资源测过选版本和安装 |
| Linux | Debian 13、fcitx5 5.1.12：`ctest` 与端到端按键 | `ctest` 通过，端到端 67/67（连跑 3 遍） | 真实大码表、配置工具单选框外观、Wayland 与 Qt 应用：未安排 |

部分测试不是在 `eb43d8da` 上运行的：

- Android 的系统键盘、输入连接与设置页测试在 `67816445`，此后 Android 只改了选择词库版本的代码。
- 共享内核、Apple 共享包、iOS 和 Windows 在 `34603658`，此后这些代码没有改动。
- Linux 在 `570735e3`，此后该平台只改了 README。
- macOS 的本地渠道流程在任务 8 期间运行，此后没有重跑。
- Windows 的 `nsh/desktop` 界面测试在 `93761801`（204 过，0 败），此后只改了一个开关的显示名称。

## 3. 分支起点上已有的失败

2026-12-24 在同一台 Mac 上检出 `de0f9f61`，三项都失败，失败的断言相同：

| 测试 | 起点上的失败位置 |
| --- | --- |
| macOS `halfwidthPunctuationWindowPopupSavesAndReachesActiveController` | `SelectionThresholdSettingsTests.swift:53`：`popup.indexOfSelectedItem == 2` |
| iOS 真实内核 `Real explicit selection establishes the default threshold-one preference; passive Space never votes` | `RustFFISmokeTests.swift:716`（现为 731 行）：`rows.contains("号\tP\t0\t")` |
| iOS App `ownedNativeInsertionCompletesOnceAndNextTakeUsesResultingCaret` | `MainAppVoiceIntegrationTests.swift:461`、`:512` |

三项都不涉及辅助码，本分支没有修改。

另有一项偶发失败：macOS `AudioCaptureTests` 单独连跑 5 次，1 次失败。本分支没有改动录音代码，也没有在起点上复测。

## 4. 设计列出的五项缺陷

| 缺陷 | 修复前 | 修复后 |
| --- | --- | --- |
| Windows 不认识生成器写出的码表元数据，含码表的发布整包被拒 | `generated_auxiliary_metadata_is_accepted`：`Err` value: `"Missing audited auxiliary metadata"` | 通过 |
| 多码汉字组成的词只匹配第一个码 | `first_last_matches_every_code_of_the_first_and_last_character` 失败，`ag` 不匹配 | 通过 |
| 未下载五笔时不能创建会话，拼音也不可用 | `undownloaded_wubi_leaves_pinyin_usable`：left `InvalidArgument`，right `Ok` | 通过 |
| 选中的码表缺失时换成另一张 | `testMissingSelectionIsReportedNotReplaced`：`"wanxiang"` is not equal to `"moqi"` | 通过，选择保留并显示原因 |
| Linux 按 `;` 直接上屏，进不了辅助段 | `CHECK(decide(key(';'), aux).action == KeyAction::Engine) failed` | 通过，端到端 67/67 |

测试过程中又发现并修复：

- **Windows 辅助段按键**：按标点时会提交筛选后的首选，或吞掉标点；没有匹配时，空格、数字和翻页键会上屏或漏给应用。
- **Windows 触发键**：设置页提供的 `-`、`=`、`:`、`?` 在 Workbench 实际打字时进不了辅助段。例如触发键为 `:` 时，输入 `hao:` 直接上屏 `hao：`。
- **Android 15 及以上**：键盘底排被系统导航条遮住。这个问题早于本分支。
- **Android 选择词库版本**：只认系列名 `lx1`，会错过以 `lx1-tables` 发布的带码表版本。现在与 Apple、Windows 一样按能力选择最新的兼容版本。
- **码表生成脚本**：直接运行时，`--output` 指向的已有目录会被整个删除。现在目录里有其他文件就拒绝执行。
- **macOS 提示**：码表目录读不出时关闭辅助码，设置已生效却仍提示未载入。
- **Linux 提示**：“辅助码已暂停”会被输入法名称覆盖，现改到面板的另一行显示。

## 5. 性能

Apple M3 Max，release 构建，修改前后交替运行：

| 指标 | 修改前 | 修改后 | 判断 |
| --- | ---: | ---: | --- |
| 辅助码按键 P95（合并 18 轮的中位数） | 4.6939 ms | 4.7147 ms | +0.44%，在 5% 以内；按键耗时的噪声大于 5%，单看这一项不能定论 |
| 多码词查表 P95（20 对的中位数） | 485.9 ns | 480.2 ns | 在 5% 以内，不能说变快 |
| 万象码表解析 P95 | 未列 | 10.30 ms | 低于 50 ms，不需要预编译 |

- Debian 虚拟机上，当前按键全程 P50 3.61 ms、P95 4.51 ms、P99 8.26 ms（n=293），其中几乎全是内核耗时。旧版本的样本只有 37 次，不作前后对比。
- M3 Max 上部分场景的内核按键 P95 超过 5 ms，关闭辅助码时也一样。这是既有问题，本次没有处理。
- 多码修复对官方表影响很小：万象没有多码汉字，墨奇有 31 个。

## 6. 与原设计不同或尚未满足的行为

- [2026-11-13 辅助码设计](../superpowers/specs/2026-11-13-aux-code-design.md)原本要求拒绝与翻页键冲突的触发键。用户于 2026-12-25 决定继续允许 `-`、`=`，设计已加修订说明。Windows 和 Linux 上，能输入辅助码时它们优先作触发键，不翻页。
- 同一设计要求没有匹配时显示“无匹配候选”，各平台都没有这个提示。
- 从未选过码表时，Apple 默认使用笔画表（仍须先下载），Windows、Android 和 Linux 不预选。
- Linux 辅助段内按带 Ctrl、Alt 或 Super 的快捷键时，快捷键交给应用，辅助段保留；原设计要求先退出辅助段。
- Linux 没有下载器，用户须手动放置词库，因此不满足“首次安装自动下载”。
- iOS 没有扩展词库开关，扩展下载后直接生效。
- Windows 可以下载可选扩展词库，但还不能启用。发布任何可选扩展前须先补上启用功能。

## 7. 正式发布前还需完成

1. 取得笔画表的官方原始文件，重新打包并运行真实包测试。
2. 词库附件能匿名下载。仓库目前是私有的，客户端请求会失败。
3. 其余七套方案取得再分发授权前，只能在本机生成和导入。
