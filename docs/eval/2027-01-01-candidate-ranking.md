# 候选全序与成功上屏学习回放

第二阶段的[宿主时延和原生验收](2027-01-01-candidate-ranking-native.md)补充实际窗口、模拟器和隔离桌面测试。下文的未测项和结果保留第一阶段的口径。

## 2027-01-01 修订 · 第一阶段代码验收

以 `35ea592f` 为准。下文保留各阶段实测，重复执行的次数不相加。工作树内的 `target/ranking/final-35ea592f/` 存放本轮检查日志、统计、macOS 报告和 40 张离屏截图。正式回放原始记录位于 `target/ranking/acceptance.hzgulM/`。两个目录均为本地证据，复跑命令见下文。

- 正式脚本执行 157 次，全部通过。每轮 104 组剔除逐键耗时后，三个进程的记录逐项相同。每轮命中 82 组，22 组未命中，前文造成的差异为 0。在另一个分页测试中，两种词库配置分别跑全拼及七种双拼，每种组合连续 100 次。各进程的基准整列共 3816 项、1274 页，窗口摘要相同，未发现意外变位、漏页或错选。
- 三轮各组最大值，纯引擎单键 P99 依次为 2.984、3.086、3.567 ms，FFI 单键 P95 为 2.509、2.584、2.556 ms。72 组 FFI 末键 P99 最大 2.904 ms，此轮未复现此前 `zuzhi` 长尾，原因未确定。首次创建 11.930–12.253 ms，后续 10.826–11.131 ms。进程峰值常驻内存 300679168–307150848 字节。
- macOS 发布构建离屏测试通过功能断言，40 组共 4000 次组合、16800 个按键。**39 组按键处理 P95 超过 5 ms**，各组 P95 中位数 7.925 ms，最慢是横排全拼 `shuiguo`，为 22.744 ms。首候选绘制提交 P95 的组间中位数 8.366 ms，最大 10.616 ms。屏幕实际可见时间未测，不能判定 20 ms 目标达标。
- Rust 工作区 2720 项通过、0 失败、23 项忽略。格式检查与全目标全特性 Clippy 通过。离线图谱 48776 个节点、131067 条边，核对 17 组定义。与 `9aa43055` 相比，代码验收提交共改动 183 个文件，新增 8403 行、删除 2465 行，包含文档与测试。平台未测项、NSH 的 5 项失败及 Track B 已有宏差异仍适用。

## 阶段记录

2027-01-01 修订。对照 `9aa43055`，初次回放的产品代码截至 `8bfcef5f`，合并前复核见文末，采用[已批准设计](../superpowers/specs/2027-01-01-candidate-ranking-design.md)。**正式库各轮 104 组的目标命中由 78 增至 82，前文造成的差异由 20 降至 0。** macOS 离屏按键耗时仍未达标，屏幕实际可见延迟未测。保留[上次正确性评测](2026-12-29-dictionary-accuracy.md)的词库与实验放行结论。

## 复跑

在专用工作树根执行。仅读取 `2026.12.27.1` 的正式文件，含 `english-words.tsv`、`levels-en.tsv`、`emoji-annotations.tsv` 和 `aux-strokes.tsv`。脚本校验 `base.lx`、`domain.lx` 的 SHA-256，所有 Cargo 命令使用仓库守护脚本。每次建立新的 `target/ranking/acceptance.*`，保留独立进程的输出。需要 macOS 的 `/usr/bin/time -l`、Python 3、已有的离线依赖和工具链。

```bash
export LINGXI_ACCURACY_DICT=/Volumes/TBU/Workspace/Lingxi/target/releases/2026.12.27.1
export CARGO_TARGET_DIR="$PWD/target/ranking/cargo" TMPDIR="$PWD/target/ranking/tmp"
export CFFIXED_USER_HOME="$PWD/target/ranking/home" XDG_CACHE_HOME="$PWD/target/ranking/cache"
export LXB="$CARGO_TARGET_DIR/debug/lx-build" PYTHONDONTWRITEBYTECODE=1
export CARGO_NET_OFFLINE=true RUSTUP_AUTO_INSTALL=0
mkdir -p "$CARGO_TARGET_DIR" "$TMPDIR" "$CFFIXED_USER_HOME" "$XDG_CACHE_HOME"
bash apple/Scripts/test-candidate-ranking.sh
bash apple/Scripts/check-candidate-ranking.sh
bash apple/Scripts/cargo-guarded.sh cargo fmt --all -- --check
bash apple/Scripts/cargo-guarded.sh cargo clippy --locked --offline --workspace --all-targets --all-features -- -D warnings
bash apple/Scripts/cargo-guarded.sh cargo test --workspace --locked --offline
clang -fsyntax-only core/crates/ffi/tests/headers.c
(cd core/tools/corpus && python3 -m corpus.policy)
```

本次 workspace 额外设置 `LINGXI_REQUIRE_REAL_RESOURCES=1`、`LINGXI_L1_BASE` 和 `LINGXI_L1_DOMAIN`。`real_resources` 读固定位置，故在确认 `core/data/out` 原先不存在后临时链接到本树 `TMPDIR` 中的正式库副本，完成即移除。详情见隔离环境中的 `target/ranking/t7-gates.sh`。未指定资源的正常返回不能代替实际执行。

## 顺序、命中与身份

- 三轮基线为 `target/ranking/replay{,2,3}.log`，首轮完整脚本为 `target/ranking/acceptance.0PAgXe/`。`archive-{1,2,3}.log` 每轮两层 × 八方案 × 五案例，再加全拼的 24 组前文、学习和重开对照。去除各键耗时后，各版本内部三轮相等。每页 3 项，逐项核对页起点、目标名次、退格和重输。只计明确目标命中且提交一致的记录。
- 「到时我通知你」从 30/34 到 34/34。前文「你」的四次缺失恢复，前文「通知」后也回到首位。另三类目标「倒是我通知你」「导师」「道士」各 16/16。「伏尼契手稿」仍为 0/22，回退选择不计命中。前文差异计数使用 `first_difference`，它记录逐键窗口首次分歧，另用完整分页检查尾部。
- [正式回放](../../core/crates/ffi/tests/dictionary_accuracy/ranking.rs)覆盖基础及基础加领域、全拼和小鹤、自然码、微软、搜狗、智能 ABC、拼音加加、紫光。对同一完整音节序列 `dao shi wo tong zhi ni`，引擎一次查询与 ABI 全页串联按文本、跨度逐项一致。每进程 16 组，单遍 3816 项、1274 页，每组再输入 100 次，交替选择两个完整目标，三进程共 4800 次重复选择。各轮窗口文件摘要均为 `7bd6a6e4a51aaab521f0f2a01d6f717bab7b843dfb01ff156822348ce5e25270`。未发现意外变位、重复、漏页或错选。
- 进程内直接比较复制的 ABI 页，包括来源、类型、标志和页界。跨进程仅输出位置和同一构建的内容摘要，纳入引擎静态词 ID，排除短期 token。ABI 未暴露每项规范读音，跨方案和多切分读音另由 `explicit_full_reading_survives_reopen_across_schemes`、`stable_preference_ranking` 和保存重开验证。没有对每个尾项逐个执行提交。
- 两种词库下另以全拼各 100 次验证 `xian`、`xi'an`、`nigao`、`ok` 的英语与表情、锁定中文后选英语的 `woapp`、笔画 `ni;pspzn`。正式库无五笔表，核实失败切换保留原帧，另用合成两行表验证五笔顺序与数字选词。首行装满后到达的 AI 结果、前段撤销、4097 桶、相同文本重复拒写分别由专项和宿主测试保护。

## 原有保护与生效规则

基线 93 项来自 `base1` 至 `base5`、`selection-preference`、`archived_local_learning_replay` 和 `archived_segmented_choices_commit_the_whole_input`。其中 82 个名字保留，11 个按设计更换断言。下表说明冲突部分的替代规则。专项脚本 149 次执行包含多进程复跑，和 workspace 有重合。

| 原断言涉及的场景 | 当前保护 |
| --- | --- |
| 个人 bigram 改写句子或提高句首得分、用户词热度抬升转移，共 3 项 | 仍验证学习数据和静态词源。对照整列、解释和静态转移，排除跨提交热度干扰。 |
| 第 30 天到期、回拨、暂停学习、竞争票、旧档首次日期与重启，共 5 项 | 新偏好跨 29/30/31 天及回拨保留。旧 v1 无日期保留，旧 v2 只在快照和最后有效日已知且间隔至少 30 天时迁移排除过期 P。独立 V 和热度衰减另验。 |
| 主动前段加空格末段、普通被动空格，共 2 项 | 真实分段只结算最终组合，撤销前段不计。普通空格保留读音和统计，不生成表达别名或普通票。 |
| 未达标时完整精确项允许 AI 置换，1 项 | 保留补充资格，已有项原位标星，首行满时不挤末项。无 L1 时仍需显式选择。 |

## 延迟与内存

Apple M3 Max，macOS 27.3.1，release。数字均为毫秒。`baseline-{all,rss}-{1,2,3}.log` 与 `acceptance.0PAgXe/{all,rss}-{1,2,3}.log` 使用相同参数。每轮基础库、页长 9、预热 10、采样 100、初始化 3 次。每组独立求最近秩分位数，下表报告组间中位和最大值。

| 观测范围 | 基线 | 本轮 |
| --- | ---: | ---: |
| 72 组 FFI 末键 P95 中位 / 最大 | 0.244 / 2.536 | 0.263 / 2.838 |
| 9 组 FFI 退格 P95 中位 / 最大 | 0.838 / 2.320 | 0.860 / 2.290 |
| 72 组 FFI 末键 P99 最大 | 2.662 | 17.251 |
| 9 组完整键串 P95 中位 / 最大 | 8.275 / 11.443 | 8.345 / 11.428 |
| 进程首次创建范围 | 10.864–12.726 | 11.901–12.185 |
| 同进程后两次创建范围 | 10.607–11.451 | 10.882–11.340 |
| 最大 RSS 范围，字节 | 301891584–304775168 | 297566208–303316992 |

**FFI 单键 P95 通过 5 ms。** 第二轮全拼 `zuzhi` 末键 P95 为 2.838125，P99 为 **17.250917**，高于 5 ms。未排除调度等影响，不将此结果归为纯引擎或宣称提速。RSS 含探针，首次创建没有清理系统页缓存。另在 16 种正式组合对 `Engine::handle` 单独计时，每组预热 10 个组合，重放 100 个组合，每轮 20200 个按键样本。三轮各自最慢组 P99 为 3.006、4.222、3.363，均低于 5 ms。旧版本无同口径纯引擎对照。

### macOS 离屏

复核 `target/ranking/own-host.json`（`4cd34bab`）与 `target/ranking/host-post/own-host.json`（`bce201cc`）。两者都在本分支实施后采集。`MixedInputUILatencyTests` 使用正式 base、domain、英文、表情，禁用 AI，页长 8，40 组，每组预热 25 个组合并采 100 个，合计每份 16800 个按键。`NSEvent` 经控制器、FFI、布局、AppKit 和 `CATransaction.flush`，不含系统派发、外部 IMK IPC 与屏幕扫描。

| P95 组间统计 | `4cd34bab` | `bce201cc` |
| --- | ---: | ---: |
| 按键处理，中位 / 最大 | 7.351 / 22.014 | 6.665 / 20.037 |
| 按键处理超过 5 ms 的组数 | 37/40 | 34/40 |
| 首候选绘制提交，中位 / 最大 | 7.590 / 13.417 | 7.090 / 9.073 |
| 全键绘制提交，中位 / 最大 | 8.721 / 23.421 | 8.026 / 21.364 |

**宿主按键未过 5 ms，实际可见 P95 ≤ 20 ms 未测。** 两份全键绘制提交均有两组超过 20 ms。未操作个人输入法或读取私人文档。离屏复跑须另建报告目录，避免覆盖已有证据。

```bash
bash apple/Scripts/cargo-guarded.sh cargo build -p ffi --locked --offline --release
export HOME="$CFFIXED_USER_HOME" CLANG_MODULE_CACHE_PATH="$XDG_CACHE_HOME/clang" SWIFTPM_MODULECACHE_OVERRIDE="$XDG_CACHE_HOME/swift"
export LINGXI_FFI_ARCHIVE="$CARGO_TARGET_DIR/release/libffi.a"
export LINGXI_UI_PERF=1 LINGXI_UI_PERF_SAMPLES=100
export LINGXI_UI_PERF_DICT="$LINGXI_ACCURACY_DICT/base.lx" LINGXI_UI_PERF_DOMAIN="$LINGXI_ACCURACY_DICT/domain.lx"
export LINGXI_UI_PERF_ENGLISH="$LINGXI_ACCURACY_DICT/english-words.tsv" LINGXI_UI_PERF_EMOJI="$LINGXI_ACCURACY_DICT/emoji-annotations.tsv"
export LINGXI_UI_PERF_REPORT="$(mktemp -d "$PWD/target/ranking/host.XXXXXX")/own-host.json"
swift test --package-path apple/macos --scratch-path "$PWD/target/ranking/host-release" --cache-path "$XDG_CACHE_HOME/spm" --disable-automatic-resolution --disable-keychain --skip-update -c release -Xswiftc -enable-testing --no-parallel --filter MixedInputUILatencyTests
```

### 第二批与独立复测

加入逐轮耗时和归档页界门禁后完整重跑，`target/ranking/acceptance.92ctRQ/` 仍为 149 次通过，三份窗口摘要与首批相同。纯引擎三轮最慢组 P99 为 3.022、3.046、3.029。FFI 单键三轮最大 P95 为 2.641、2.538、4.142。第三轮全拼 `zuzhi` 末键 P99 **20.151792**。首次创建 11.120–12.641，同进程后续 10.769–11.218，最大 RSS 292667392–293634048 字节。

主控另以同一程序和基础库运行 `--warmup 100 --samples 1000 --init-rounds 3 --page-size 9 --scheme quanpin --operation key_tail_char`。`target/ranking/own-zuzhi-{1,2,3}.log` 的 `zuzhi` 末键 P95 分别为 2.589、2.712、3.292，P99 分别为 2.710、3.365、5.244。第三轮仍有长尾，独立样本不替换主基线。

## 存储、范围和回退

`target/ranking/t7-storage.rs` 用真实 `generation::persist` 写入并用 `load_into` 核实全部行。固定 tick 4、日 20000、世代 1，递归统计清单与表的逻辑字节。空 v3 为 366，加入 `hao` 的「好」首选为 384，再加「豪」历史为 402。每行增加 18 字节。按旧 v2 格式，同一 P 行另含制表符及五位日期，多 6 字节。此处旧值是格式推算。样例不涵盖满容量、双世代占用或文件系统分配块。正式词库未改。`9aa43055..8bfcef5f` 共 171 个文件，新增 7296 行、删除 2396 行，包含测试、文档和设计。没有达到代码减半或百倍加速目标。

- 使用确定性搜索与有界读音历史，避免只固首项遗漏剪枝结果或保存整页快照造成的失效问题。用引擎整列核对页边界，再比较跨进程摘要，避免把三个同样截断的窗口当作完整结果。摘要只适用于同构建复测。
- 组合成功一次置首、普通项默认两票、AI 新词首次只收录。回执核对本次写入，证据不足保留输入并放弃学习。旧 ABI 维持同步调用。正式库和算法开关未调整。
- 回退先停写，隔离保留 v3 与升级前目录。仅撤回评测时逆转本次测试文档提交。撤回行为时按分支提交逆序恢复各端和共享内核，用升级前完整备份在空目录核验旧版读回，再恢复原配置。不要将 v3 目录交给旧版本覆盖。

## 自动化与未测范围

| 项目 | 结果 |
| --- | --- |
| Rust | fmt、Clippy 全目标全特性通过。workspace 2710 通过，23 忽略。忽略项仅按单独执行记录计数。词库策略 10 项通过。 |
| C 头文件 | `headers.c` 和 Track A 字节比对通过。Track B 全头重新生成未与签入版一致。用基线源码快照复算，额外 16 个宏在基线已存在。生成版新增 6 个声明块，签入 B 新增 3 个，其余 3 个在 A。分别剔除新增块后与各自基线逐字节一致。Clang 核验 6 个声明及签入 A+B 兼容。未用全量生成覆盖现有边界。 |
| Apple | 本轮 macOS 104 XCTest 与 12 Swift Testing 通过。另据此前 `t6-r2-green2-tests.log`，iOS 私有模拟器 180 项通过。无真机、个人 IMK 文档或真实屏幕验收。 |
| Windows 与 NSH | macOS 上便携 Rust 测试 343 通过，忽略的笔画表另跑 1 通过。TSF 抽取测试 8 通过。NSH 离线设置 7 通过，较大替身套件 165 项中 160 通过、5 失败。3 个原生键盘或 AI 保存、2 个真实资源替换或目录采用依赖原生宿主。未验证 Windows 原生 COM 或客户端。 |
| Android 与 Linux | Android JVM 47 通过。fcitx5 提取宿主代码与测试输入上下文，两次尝试、一次实际插入、无可证实的确认，tick 保持 0。未验证设备和原生桌面。 |

没有调用真实模型或付费服务。缺少额外 TSV 词表的词源消融未纳入本轮。离线 `graphify update . --no-cluster` 得 48735 节点、130975 边，已核入口、偏好叠加、投影和回执。Track A 头部分解析，两个 Rust `lib.rs` 及 `headers.c` 未抽取符号，以源码及编译检查为准。

## 2027-01-01 修订 · 合并前复核

### 选择依据与代价

用户选择了稳定召回并保留历次换首顺序。下表区分已批准的行为和为落实这些行为所作的工程判断。实现细节可对照[七项任务计划](../superpowers/plans/2027-01-01-candidate-ranking.md)。

| 依据 | 采用的做法 | 备选与代价 |
| --- | --- | --- |
| 用户选择 | 先确定整列，再按读音和真实提交次序移动目标。 | 只锁首项无法救回已剪枝的候选。整列快照在词库变化时须逐项重验。当前方案需要调整搜索和偏好存储。 |
| 已批准的学习规则 | 普通项默认两票，主动分段整组一次，AI 新词首次只收录。阈值 0 暂停置首。 | 统一按一次计票更简单，容易让被动接受或单次 AI 选择长期改序。按来源处理需要记录锁定与撤销。 |
| 基础召回 | 搜索保留固定词源和本次组合内的语言模型。计数仍保留，普通上屏和未满票不生成排序别名。 | 沿用跨提交热度会影响剪枝和后页。隔离后放弃这种自动调序。 |
| 偏好存储 | v3 每个读音至多保留 4 个历史目标，全满时另容纳 4 个候补读音。v1 导出仅写 P/V，H/O 计入丢弃数。 | 无界历史增加持久空间。有限容量会淘汰最旧历史，旧格式也无法带走历史和候补。 |
| 表达与读音 | 保留成功提交事实。兼容展示的未知字、延续文本不进入表达、偏好或短期拼接。纠错和合法补全核验最终读音。 | 全面拒绝未知字会减少可选结果。分开检查增加一次本地查词或逐字核验。分段还可能要按原键重建整句。 |
| 分页和星标 | 按需合并完整读音下的个人表达。已有候选原位标星，新项利用空位或主动补查。 | 只取前四项会隐藏深页，直接插入 AI 项会移动编号。按需合并要处理重叠词源，满行时新项需另行补查。 |
| 写入确认 | 保留旧同步 ABI。迁移的宿主按一次性令牌和可验证写入结算，沿用已有设置控件。macOS 在确认后从当前帧读取更新的提示。 | 直接把返回文本视为成功会误学拒写。严格核验会漏掉无法证实的写入，成功确认多一次内存读取，沿用原有空闲落盘时机。 |
| 回放 | 逐项比对三轮归档和分页窗口，单独检查时延。 | 只计行数或比较首页会漏掉同页名次及尾页变化。三进程重复执行增加验收时间。 |

### 修复验证

复核以 `6d2fa5af` 为起点，日志位于 `target/ranking/final-fix/`。以下问题均在修复前复现。

- 直接选择延续文本或无证读音会生成表达，先锁定前段再确认预览还会为整组记票。延迟写入「好倪」也会错误收录。修复后保留上屏，拒绝产生表达、偏好和可观察的短期记录。正例「泥耗」有逐字本地证据，另验纠错与合法补全的最终读音。`selection_intent_roundtrip` 补测后 25 项、个人表达 20 项、引擎提交事实 10 项、FFI 内部意图 11 项与延迟回执集成 16 项通过。
- v1 写入 P/V/H/O 时原先报告丢弃 0。修复后实际写盘再读只保留 P/V，丢弃 2，跳行 0。v3 正式保存仍保留全部合法角色。
- 延迟选择第 10 次成功时，原帧提示仍为 0。修复后在第 9、10、11 次分别观察到 0、1、0，第 10 次立即保存，拒写不计。帧代次未推进。隔离 macOS 套件通过 105 项 XCTest 和 13 项 Swift Testing。
- 单改旧记录第二轮的目标名次为 123456，旧门禁仍通过。新脚本以案例、模式、方案、词库为唯一键，仅删除逐键 `ns`，比较每条完整记录。10 个合成负例逐条匹配预期诊断，旧三轮正式记录也通过新门禁。

`target/ranking/acceptance.rUpvYl/` 的正式脚本返回 0，共 153 次通过，含重复回放。每轮 104 组，访问 51550 项、17206 页。命中且提交一致 82 组，未命中 22 组，前文差异 0，三轮记录一致。另 16 组每轮 3816 项、1274 页，窗口摘要相同。脚本完成后另计一项延迟回执测试，未计入上述 153 次。

| 本次复跑，毫秒 | 第一轮 | 第二轮 | 第三轮 |
| --- | ---: | ---: | ---: |
| 纯引擎各组最大 P99 | 3.179 | 2.916 | 3.067 |
| FFI 单键各组最大 P95 | 2.551 | 2.605 | 2.576 |
| 首次创建 | 11.954 | 21.665 | 11.944 |

后续创建 10.633–17.010 ms，最大 RSS 292552704–293732352 字节。各轮存在波动，未据此判断性能提升。

补测后 `followup-fmt.log`、`followup-clippy.log` 和 `followup-workspace.log` 对应的格式检查、全目标全特性 Clippy 和带正式资源的工作区测试均通过。工作区 2717 项通过、0 失败、23 项原忽略。离线 `graphify update . --no-cluster` 增量更新后为 48772 个节点、131048 条边。`symbol-declarations.log` 核对了 Rust 读音、回执与导出、Swift 桥接与控制器和 Bash 入口的源码位置，Swift 的 `@discardableResult` 行按声明起点处理。

### 警告及未测范围

- `target/ranking/t7-windows.log` 的库警告为 `src/host.rs:6` 未使用 `PrivacyFact`、`src/ffi_host.rs:777` 和 `src/host.rs:3830` 多余的 `mut`。同一日志中 `examples/voice_eval.rs` 和 `tests/config.rs` 还有未使用的导入。这些位置相对于 `platform-only/windows/`。原生 TSF 仍关闭学习，抽取测试无法证明 COM 实机写入。NSH 原生依赖的 5 项失败仍待核验。
- `target/ranking/final-fix/green-hint-swift.log` 记录了 SwiftPM `--skip-update` 弃用提示，以及 `InputController.swift:2544` 的 `self` 传递、`AuxiliaryRuntimeBridgeTests.swift:393,401` 的非 Sendable 捕获、`CloudSettingsTests.swift:416` 的捕获后修改警告。此次未改这些路径的并发行为。
- 保留前述 Track B 额外 16 个宏、旧消融缺 `both.tsv`、移动真机与原生桌面证据缺口。第二份 macOS 离屏记录仍有 34/40 组按键 P95 超过 5 ms。屏幕实际可见 P95 未测，缺少同口径宿主基线，不能判断分支对宿主时延的影响。

### 2027-01-01 修订 · 混合前缀与 AI 尾段

在 `bb775e88` 上显式选择 `aa` 的「阿A」后，接延续「浩耗」或读音未证实的 Exact「浩倪」，直接提交和预览确认各误存 1 条用户词。`target/ranking/mixed-fix/mixed-red.log` 记录 4 个失败，`mixed-event-red.log` 还显示预览 `learner_event` 带有误拼接词。修复后两条路径共用读音校验，仍能上屏，保存重读后无相应用户词、偏好或个人表达，重开后完整读音查不到误拼接词。相同前缀配已验证的 `hao hao` 仍可保存「阿A浩耗」。`mixed-final-green.log` 的 7 项读音测试全部通过。

第三次 macOS 离屏复测来自本次混合前缀修复前的 `bb775e88` release，原始数据见 `target/ranking/host-final/own-host.json`。共 4000 次组合、40 组，按键处理 P95 超过 5 ms 的有 38/40 组。各组按键处理 P95 的中位数为 7.916354 ms，最大值为 21.944541 ms。各组首次候选绘制提交 P95 的中位数为 8.1893125 ms，最大值为 12.10225 ms。屏幕实际可见时间未测。

`target/ranking/mixed-fix/` 下的 `mixed-final-fmt.log`、`mixed-clippy.log`、`mixed-learning.log`、`mixed-engine.log`、`mixed-ffi.log` 均对应成功运行。带正式资源的 `mixed-workspace.log` 汇总为 2720 项通过、0 失败、23 项原忽略。
