# 候选全序与成功上屏学习回放

2027-01-01 修订。对照 `9aa43055`，本轮产品代码截至 `8bfcef5f`，采用[已批准设计](../superpowers/specs/2027-01-01-candidate-ranking-design.md)。**正式库各轮 104 组的目标命中由 78 增至 82，前文造成的差异由 20 降至 0。** macOS 离屏按键耗时仍未达标，屏幕实际可见延迟未测。保留[上次正确性评测](2026-12-29-dictionary-accuracy.md)的词库与实验放行结论。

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
