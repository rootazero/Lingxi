# macOS L2 近期键入历史验收

实施基线为 `c30cfc61`。设计和实施计划记录了生产权限、长历史离线范围及准确率门槛。验证使用隔离配置根和合成文本，云端回放通过 `URLProtocol` 返回固定响应。[设计](../superpowers/specs/2026-12-09-l2-typing-context-design.md) · [实施计划](../superpowers/plans/2026-12-09-l2-typing-context.md) · [功能定位](../reference/FEATURE_LOCATOR.md)

## 参考实现与取舍

指定的 `/Volumes/TBU4/Github` 在验收机上未挂载，GitHub DNS 解析超时。下表依据仓库已有源码核对记录。本轮刷新了 Lingxi 自身的 Graphify，得到 42,929 个节点、113,010 条边，另有三处解析错误。

| 项目 | 已有源码记录里的做法 | Lingxi 对应实现 |
| --- | --- | --- |
| librime | 离线编译和运行时查词分离 | 分开验证词库、候选预览和排序 |
| 雾凇 | 基础词表和扩展词表分层 | 固定官方资源，另保留受控补词夹具 |
| 万象 | 在有界候选窗口内重排 | 先验证完整码、跨度和读音，再对现有 L1 候选评分 |
| 轻简 | 有界上下文、请求序列和去抖 | 沿用现有调度与异步队列，绑定上屏回执和编辑目标 |
| AIME | 应用结果前回读编辑目标 | 发送、采纳回包、选择时验证目标和文本 |
| 墨奇 Windows | 输入与动作分离，过滤迟到回包 | 使用原有请求身份和一次性选择 token，撤销过期历史 |

[AI 模块参考研究](../superpowers/specs/2026-11-26-ai-wiring-design.md) · [L2 架构分析](../superpowers/research/2026-10-24-l2-architecture-analysis.md) · [词库与万象对照](../superpowers/specs/2026-12-09-dictionary-coverage-l2-design.md)

## 输入与数据边界

| 检查 | `c30cfc61` | 本轮改动 |
| --- | --- | --- |
| 激活 | 同步加载全局历史 JSONL | 新激活从空窗口开始，L2 激活路径无文件读取 |
| 历史窗口 | 可记录 1,024 字节单段，Rust 请求窗口上限 512 字节 | 宿主与 Rust 使用 512 字节预算。最多传八段，本地模型取含已选前缀的末尾 64 个 Unicode 标量 |
| 回读 | 自产文本提交取得回执 | 调度、回包和选择同时校验同次激活、客户端、当前范围和原字节。失效即撤销 |
| 留存 | 原注释为 500 条、24 小时。存储配置为 1,000 条、10 MiB、30 天 | 近期窗口使用 300 秒时限。持久化沿用现有设置与 JSONL，筛查后的完整闭合段才进入写入队列 |
| 裁剪后剩余的句尾 | 原实现可以把开放段的尾部保留为完整段 | 本地仍可用预算内的完整回执。云端与持久化舍弃缺少句首的段，防止把截断内容当作完整语义段 |
| 日志 | 成功写入和云端解码记录文本、拼音或候选 | 保留元数据和错误类型 |

长历史夹具只供离线分析。Mac 应用对同一 IMK 客户端里字节和范围都一致的文档缺少稳定文档标识，设计保留了这一宿主边界。全拼和小鹤双拼回放使用受控的补词响应，观察 Rust 准入、星号、数选位置以及上屏次数。保持文档字节不变并移动光标时，基线仍向受控拦截器派发，改动后记录零请求且保留原 L1。发布后移动光标时，旧 AI 数选身份失效，空格仍可提交 L1。普通组词变化保留已派发请求，下一次提交撤销携带旧历史的请求。线上诊断只保留请求阶段和计数等元数据，去掉命令词、拼音、历史原文和候选词。[宿主集成测试](../../apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift) · [历史准入及留存测试](../../apple/macos/Tests/TrackBTests/UserHistoryPersistenceTests.swift)

## 测试与本地模型

| 检查 | 基线 | 集成结果 |
| --- | --- | --- |
| Rust 工作区 | 2,580 通过，11 忽略 | 2,587 通过，11 忽略 |
| Rust 全目标和全特性 | 2,584 通过，11 忽略 | 2,599 通过，11 忽略 |
| Rust release FFI、`fmt --check`、Clippy `-D warnings` | — | 通过 |
| Python 回放工具 | 4 通过 | 8 通过 |
| macOS 全套 | — | XCTest 执行 1,727，含 32 个跳过，0 失败。Swift Testing 报告 531 项，0 失败。原生模型回放按缺资源显式跳过 |
| 新夹具窗口 | — | Rust、Swift 和 Python 校验 99 条输入，包含 17 条窗口边界用例。固定资源重建 164 个严格预览 |

语料由合成模板构成。开发集 57 条，留出集 42 条，其中 36 条候选用例覆盖全拼 20 条、小鹤 16 条，另有 6 条窗口边界用例。两组簇标识无交叉。部分排除用例复用目标词，所有模板在同一次工作中编写，因此不能据此判断自然键入分布上的准确率。八条语义留出用例的目标位于第 2–4 位。本轮沿用原评分策略。模型和资源身份见清单。[回放清单](../../core/tools/experiments/typing_context/manifest.json)

| 留出场景 | 例数 | 正式词库 L1 首位 | 目标在正式词库的严格池中 |
| --- | ---: | ---: | ---: |
| 缺词「施害者」 | 8 | 0 | 0 |
| 严格预览排除 | 8 | 0 | 0 |
| 生僻字，模型词表待验证 | 4 | 0 | 0 |
| 语义排序，现有首选正确 | 8 | 8 | 8 |
| 语义排序，目标在后位 | 8 | 0 | 8 |

官方 `2026.11.17.1` 继续缺少「施害者」。用受控扩展词表时，该词八例均到达 L1 首位，四例具备可评分的严格预览。上表计数来自引擎候选和证明，具体排序收益仍需真实模型。

原生模型 `lm_step.ort` 缺失，钉住的发布下载 URL 解析超时。安装产物中的许可和 ONNX Runtime 1.24.2 已核对，模型 SHA-256 `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f` 待校验。新方案的配对 Top-1、MRR、救回与误改、置信区间以及推理延迟均待测。既有封存报告中的 163 例、134→143 首选命中属于此前版本。[原封存报告](2026-11-10-local-context-reranker-final.json)

## 输入延迟

两次运行使用同一台 Apple M3 Max（arm64，macOS 27.2.1，Xcode 27.2 `27B52`）、同一组 `2026.11.17.1` 资源和 debug Swift。AI 关闭，学习暂停。每组预热 25 次并记录 100 次组合输入。合成 `NSEvent` 经过真实控制器、Rust FFI、布局和 AppKit 绘制提交，计时止于测试窗口的 `CATransaction.flush`。实体键盘、跨进程 IMK 和显示器扫描未计入。八组输出的候选相同。[计时入口](../../apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift)

表中每格为 P50 / P95 / P99，单位 ms。首候选每组 100 个样本，按键样本数随拼音长度变化。

| 方案与布局 | 编码 | 按键样本 | 基线按键 | 本轮按键 | 基线首绘 | 本轮首绘 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 全拼横排 | `nihao` | 500 | 7.16 / 9.36 / 10.59 | 7.36 / 9.88 / 10.61 | 5.60 / 8.97 / 10.67 | 6.86 / 9.38 / 9.76 |
| 全拼横排 | `shihaizhe` | 900 | 17.02 / 20.00 / 21.48 | 17.36 / 20.42 / 21.69 | 6.95 / 10.13 / 10.46 | 7.92 / 10.59 / 10.85 |
| 全拼竖排 | `nihao` | 500 | 8.00 / 11.52 / 12.32 | 7.95 / 11.42 / 12.15 | 6.05 / 8.28 / 9.02 | 5.91 / 9.10 / 23.71 |
| 全拼竖排 | `shihaizhe` | 900 | 17.71 / 20.59 / 21.86 | 18.05 / 21.83 / 22.78 | 8.19 / 10.43 / 10.82 | 8.38 / 11.05 / 12.00 |
| 小鹤横排 | `nihc` | 400 | 5.00 / 8.74 / 9.56 | 5.47 / 7.87 / 8.48 | 5.79 / 7.26 / 8.36 | 6.44 / 8.46 / 8.76 |
| 小鹤横排 | `uihdve` | 600 | 5.13 / 8.44 / 9.28 | 6.21 / 8.10 / 8.69 | 6.05 / 8.11 / 9.44 | 7.23 / 9.71 / 10.06 |
| 小鹤竖排 | `nihc` | 400 | 5.94 / 8.61 / 9.81 | 5.90 / 7.74 / 8.42 | 5.77 / 8.31 / 10.42 | 5.61 / 7.52 / 8.78 |
| 小鹤竖排 | `uihdve` | 600 | 6.70 / 9.62 / 12.54 | 6.94 / 9.66 / 11.28 | 6.95 / 9.32 / 10.76 | 6.23 / 9.51 / 9.76 |

产物采自宿主提交 `2ea3da11` 和回放提交 `54f95852`。每版本共 4,800 个按键样本和 800 次候选首绘。首绘 P95 为 7.52–11.05 ms，八组均在 20 ms 内。全拼竖排 `nihao` 的首绘 P99 为 23.71 ms。按键 P95 为 7.74–21.83 ms，基线和本轮八组均超过 5 ms；每组本轮 P95 为基线的 0.899–1.060 倍。完整输入集的基线因小鹤 `ok` 候选及中文词的 emoji 来源断言失败，配对结果使用上述固定输入集。

## L2 校验与应用延迟

Release Rust 在同机串行使用同一个离线小夹具，经过真实 FFI 投递、校验及稳定应用，每版本各 200 次。表中每格为 P50 / P95 / P99，单位 µs。测试从准备好的模型分数开始，采集、请求构造、原生模型推理及宿主回读待独立计时。[计时入口](../../core/crates/ffi/src/host/local_context_score/tests.rs)

| 阶段 | 基线 | 本轮 | 本轮 P95 / 基线 P95 |
| --- | ---: | ---: | ---: |
| 投递与校验 | 46.000 / 58.292 / 96.416 | 46.375 / 61.875 / 88.167 | 1.061× |
| 稳定应用 | 13.792 / 15.917 / 17.667 | 13.500 / 15.833 / 17.750 | 0.995× |

生产激活移除了同步历史文件读取。普通按键上的宿主历史到期检查对窗口长度为常数时间，敏感检查和窗口组装在回执接收或 L2 调度时执行。请求大小以 512 字节历史文本上限约束，HTTP 整包字节和输入线程分配次数仍待测。两个串行微基准未显示整体加速，100 倍性能目标和生产代码减半目标均未达到。按 `git diff --numstat` 统计，产品源码路径增加 431 行、删除 314 行，包含 54 行内嵌单测。产品代码净增 63 行，测试、回放工具、夹具与文档合计净增约 1,800 行。

## 复跑

在仓库根验证夹具和 Python 工具。

```sh
python3 core/tools/experiments/local_context_replay.py --check-corpus core/tools/experiments/typing_context
python3 -m unittest discover -s core/tools/experiments -p test_local_context_replay.py
```

在 `core/` 通过守护脚本运行 Rust 验证。设置性能结果输出绝对路径后可运行同一 release 镜像上的忽略用例。

```sh
bash ../apple/Scripts/cargo-guarded.sh cargo test --locked --offline -p cli --example local_context_replay
bash ../apple/Scripts/cargo-guarded.sh cargo test --locked --offline -p ffi --lib local_context
LINGXI_LOCAL_CONTEXT_RUST_PERF_OUTPUT=/tmp/lingxi-l2-rust-perf.json \
  bash ../apple/Scripts/cargo-guarded.sh cargo test --locked --offline --release \
  -p ffi --lib offline_local_validation_and_apply_distribution -- --ignored
```

在仓库根使用独立用户目录和 SwiftPM 构建目录运行宿主回归。

```sh
CFFIXED_USER_HOME="$(mktemp -d)" swift test --package-path apple/macos \
  --filter 'CloudL2IntegrationTests|UserHistory|LocalContextModelTests|InputControllerV2UITests'
```

在 `core/` 用 `bash ../apple/Scripts/cargo-guarded.sh cargo build --locked --offline --release -p cli --example local_context_replay` 构建回放二进制。回到仓库根，令 `replay_dir` 为独立输出目录，`config_dir` 为装有清单所列公开资源的配置根。

```sh
corpus=core/tools/experiments/typing_context
replay=core/target/release/examples/local_context_replay
"$replay" --build-controlled-domain \
  "$config_dir/dict/extensions/official/2026.11.17.1/domain.lx" \
  "$corpus/controlled_domain.tsv" "$replay_dir/controlled-domain.lx"
python3 core/tools/experiments/local_context_replay.py --check-pools \
  "$corpus" "$replay" "$config_dir" "$replay_dir/controlled-domain.lx"
```

原生回放使用可通过资源校验的模型目录 `model_dir`。Rust 门禁读取原生输出中的两套评分，分别统计同一候选集的 L1／无历史、近期和长期离线结果。长期使用合成历史，原版 L2 的同批原生对照尚未生成。

```sh
CFFIXED_USER_HOME="$(mktemp -d)" \
  LINGXI_LOCAL_CONTEXT_MODEL_DIR="$model_dir" \
  LINGXI_LOCAL_CONTEXT_CORPUS_OUTPUT="$replay_dir/native-scores.json" \
  swift test --package-path apple/macos --filter corpusNativeReplayScoresFrozenFrames
python3 core/tools/experiments/local_context_replay.py --summarize-corpus \
  "$corpus" "$replay_dir/native-scores.json" "$replay"
```

UI 计时读取 `LINGXI_UI_PERF=1`、`LINGXI_UI_PERF_SAMPLES`、`LINGXI_UI_PERF_DICT`、`LINGXI_UI_PERF_DOMAIN`、`LINGXI_UI_PERF_ENGLISH`、`LINGXI_UI_PERF_EMOJI`、`LINGXI_UI_PERF_REPORT`。上表设置 `LINGXI_UI_PERF_SAMPLES=100` 和 `LINGXI_UI_PERF_EXPECT_SHORT_COVERAGE=0`。资源身份见语料清单。
