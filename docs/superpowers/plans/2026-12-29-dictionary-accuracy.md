# 灵犀中文输入准确性与开放 AI 服务 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让无 AI 的正式词库可靠输入常用短句与专名，再用独立拼音解码和可主动补查的 AI 提高未命中样例的可选率。

**Architecture:** Rust L1 即时返回。独立神经解码与 L1 并行，Scheduler 按本地证据决定是否请求兜底。平台负责推理、网络和界面，结果只通过既有校验、星号槽位与选择身份展示。

**Tech Stack:** Rust workspace、C ABI、Python ≥ 3.11、Swift、ONNX Runtime 1.24.2、Windows 平台 Rust。

**Spec:** [2026-12-29 已批准设计](../specs/2026-12-29-dictionary-accuracy-design.md)，设计提交 `12790c12`，调查代码基线 `22b6a313`。

## Global Constraints

- 六阶段按下列任务顺序推进，每个任务单独验收和提交。模型真实训练和宿主接线可分别审查。模型数据审核受阻时继续做独立的兼容服务和调度工作，不把模拟数据当作模型交付。
- 仅在 `.worktrees/dictionary-accuracy-20261229` 执行。原始归档和主检出 `core/data/` 只读。不得改个人输入法、证书、Windows11、渠道、其他工作树或主线，不推送、不发布、不调用付费接口。
- 先记录实际失败，再做最小变更并用同一命令复查。每个任务只提交自己的文件，记录取舍、反例和撤回方法。完整命令、输入版本与原始证据留在本工作树，持久报告只保留可公开汇总。
- L1 不增加同步推理、网络、磁盘 I/O 或诊断副本。AI 关、离线、失效时保留 L1。敏感及安全状态不明不进 AI。云端只允许用户选定且授权的目标。个人历史、原图、密钥和受限词条不入库。
- 新模型上限为现有 1–2 个补充槽位。保留传统序列、锁定前缀、主动票阈值和选择身份。禁止为报障样例加特判。
- 默认变更需独立目标桶正增益并通过单侧 5% 配对检验。每种全拼和内建双拼通用留出 Top-1 与字准均不降，保护集零回归。样本不足或未达标保留原默认。

## Review Focus

1. 一次无关局部学习重启后仍挤掉整句。任务 1、3 覆盖相同读音的个人偏好和其他跨度的热度。
2. 真正的跨段补词和跨句误拼同时存在。任务 2 对照短尾、长句、退格和同一末词的多路径。
3. 模型缺失、音节多解、坏包、同文不同音和迟到结果。任务 6–7 覆盖独立解码及拒绝条件。
4. 同主机切换路径、端口或参数后误发旧凭据。任务 8–9 覆盖重定向、持久化失败及旧配置迁移。
5. 自动请求刚发用户就按补查，随后改字再改回。任务 10–11 断言单次计费、旧令牌不可用和选词不漂移。

---

## 工作树内的验证环境

从专用工作树根目录执行。以下命令使用描述性函数封装仓库工具。测试结束清理本次临时数据，保留审计报告。依赖和生成物限定在工作树内，Cargo 由项目脚本串行加锁，不跳过内存检查。

```bash
export CARGO_TARGET_DIR="$PWD/target" XDG_CACHE_HOME="$PWD/target/cache"
export TMPDIR="$PWD/target/tmp" UV_CACHE_DIR="$PWD/target/cache/uv"
export LINGXI_FFI_ARCHIVE="$PWD/target/release/libffi.a"
export PYTHONDONTWRITEBYTECODE=1
export LINGXI_ACCURACY_DICT="$(cd ../../target/releases/2026.12.27.1 && pwd -P)"
mkdir -p "$TMPDIR" "$XDG_CACHE_HOME" target/accuracy
lingxi_guarded_cargo() { bash apple/Scripts/cargo-guarded.sh cargo "$@"; }
lingxi_corpus_tests() { uv run --directory core/tools/corpus python -m pytest -q "$@"; }
lingxi_swift_tests() { CFFIXED_USER_HOME="$PWD/target/accuracy/isolated" swift test --package-path "apple/$1" --scratch-path "$PWD/target/swift-$1" --cache-path "$XDG_CACHE_HOME/swift" --filter "$2"; }
```

macOS 测试前建空隔离目录并用 `lingxi_guarded_cargo build --release --locked --offline -p ffi` 更新静态库。使用工作树内的测试资源与产品数据目录，先查测试入口能否绕开真实用户配置。Windows 与 iOS 的实际运行按对应宿主区分，不能用其他平台的条件编译分支代替。Windows 专有测试（如 host_provider）须在可用且获授权的对应环境运行。在 macOS 解析到 0 项时明确记为未测。所有测试先核对实际运行的测试名和数量。

## 阶段一 · 冻结基准和回归证据

### Task 1 · 可重复回放

**Files:** 修改 `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`、`docs/architecture/system-contract.md`、`docs/governance/privacy-and-cloud.md`。新增 `core/crates/ffi/tests/dictionary_accuracy.rs`、`core/tools/corpus/corpus/accuracy_matrix.py` 和 `core/tools/corpus/tests/test_accuracy_matrix.py`。复用 `core/tools/corpus/corpus/candidate_quality.py` 与 `core/crates/ffi/examples/installed_dictionary_latency.rs`。

**Interfaces:** `freeze(rows: list[dict], seed: int) -> dict` 生成包含样本 ID、来源组、分桶、开发或验收用途及摘要的清单。宿主回放接受 `LINGXI_ACCURACY_DICT` 指向资源目录，输出每次按键、页码、名次、提交和首次分歧；只对合成数据保留逐项文本。

- [ ] 先按 2026-12-29 修订标注三份规范，明确新增能力的启用前提和原有保证，核对与已批准设计逐条一致。
- [ ] 写 `test_freeze_rejects_source_overlap`，断言 `with pytest.raises(ValueError): freeze(overlapping_rows, 20261229)`。同源转录、重复文档、报障样例混入封存集均须拒绝。
- [ ] 跑 `lingxi_corpus_tests tests/test_accuracy_matrix.py`，确认缺少 freeze 或重叠未被拒绝。按来源组拆分并冻结清单与脚本版本，先封存再调参。冻结全拼及七种双拼、基础和基础加领域、专名、短句、同音对照。无独立来源时报告空桶，禁止填入开发样例。
- [ ] 将本地调查脚本的关键回放迁到现有 Rust FFI 辅助模块 `core/crates/ffi/tests/ai_host_support/mod.rs`。测试 `all_pages_include_tail` 断言 `assert!(visited > 64)`，末页停止、页起点严格递增、选中绝对下标可提交。小型原创固定件走常规 CI，正式库测试入口明确要求资源，缺失需报错。
- [ ] 执行 `lingxi_corpus_tests tests/test_accuracy_matrix.py`、`lingxi_guarded_cargo test --release --locked -p ffi --test dictionary_accuracy`。在原始基线上按现有 CLI 和新宿主工具保存 `target/accuracy/baseline`，包括拆词、学习重开、冷启动、峰值内存和逐键 P50/P95/P99。记录目标缺失，不能将基线错误写成期望行为。
- [ ] 验证清单二次生成摘要相同。提交 `test: 固定输入准确性回放和独立验收边界`。

## 阶段二 · 传统解码

### Task 2 · 保护不依赖前文加分的精确路径

**Files:** `core/crates/engine/src/scorer.rs`、`core/crates/engine/src/lattice/{mod,beam}.rs`、`core/crates/engine/src/candidates/sentence.rs`、`core/crates/ffi/tests/dictionary_accuracy.rs`。

**Interfaces:** 在 Scorer 内部增加 `transition_without_join(&self, ctx: Context, arc: &Arc) -> f32`，只去除跨段拼接增益。复用 `Node::from_candidates` 的原宽度和同末词历史上限。

- [ ] 写 `long_sentence_survives_prefix_join` 与 `short_join_remains_first`，断言 `assert!(pool.contains(&target))`、`assert_eq!(short[0], expected)`。覆盖“你”“通知”前文、12 条拆词正例、多路径末词相同、退格重打、双拼同音及冷启动。
- [ ] 用归档资源运行 `lingxi_guarded_cargo test --release --locked -p ffi --test dictionary_accuracy`，确认“你”后时间义丢失。另跑 `lingxi_guarded_cargo test --locked -p engine --lib joined` 验证原有正例。
- [ ] 对首段发生有效拼接的路径记录去掉该增益的竞争分，沿后续普通转移传递。精确路径将被剪掉时在现有预算内保留最佳竞争者，保留合法短尾原加分。用可关闭的实验参数比较只保留路径和同时限制长句增益。禁止二次完整搜索。
- [ ] 同命令复查并跑 `lingxi_guarded_cargo test --locked -p engine --lib lattice`。逐键比较冷启动、追加与重建，确认不混入纠错或占位路径，保留原先合法“你倒是”用例。只将过门槛的版本设为默认，提交 `fix(engine): 保护跨段拼词竞争中的完整精确路径`。

### Task 3 · 隔离局部学习和完整偏好

**Files:** `core/crates/engine/src/{scorer,commit}.rs`、`core/crates/engine/src/candidates/evidence.rs`、`core/crates/engine/tests/learning.rs` 及任务 1 的宿主回放。

**Interfaces:** 复用 `Scorer::learning_lift`、`merge_evidence` 与已有主动选择接口，无学习文件格式变更。

- [ ] 写 `local_heat_is_not_full_reading_preference`，断言 `assert_eq!(full_reading_votes, 0)` 且完整明确选择可跨方案重开。记录“起手”一次主动选择前后首个分歧，区分主动选择、默认空格、仅前文、保存重开四组。
- [ ] 运行 `lingxi_guarded_cargo test --locked -p engine --test learning` 和正式库回放。先确认错误来自局部热度、重复计分或路径剪枝的哪一步。若没有重复计分，不改学习存储，仅在已证实的路径上修复。
- [ ] 约束局部加分影响跨度，去重时保留来源、消费跨度和读音身份。复跑两组测试，验证个人偏好不被覆写、分段选择能完整提交。“伏尼契手稿”有词库支撑后的可选性由任务 5 联验。提交 `test(engine): 区分局部热度与整句偏好` 及已证实的修复。

## 阶段三 · 词汇发现和词库构建

### Task 4 · 来源准入和离线发现

**Files:** `core/tools/corpus/corpus/lexicon/discover.py`、`core/tools/corpus/tests/test_discover.py`、`core/tools/corpus/corpus/cli.py`、`core/tools/corpus/sources.toml`、`core/assets/licenses/{wikipedia,lccc}/SOURCE.md`。

**Interfaces:** `discover(documents: Iterable[tuple[str, str]], *, source: str, purpose: str) -> Iterator[dict]`。输出词形、规范读音、独立文档数、原始计数、重叠关系、版本与准入原因。用途分词表发现、训练、权重分发三类。

- [ ] 写 `test_overlapping_mentions_are_not_independent`、`test_unapproved_purpose_fails_closed`，断言 `assert row["documents"] == 1`、`assert list(rejected) == []`。跑 `lingxi_corpus_tests tests/test_discover.py` 确认旧流程不能发现词表外专名。
- [ ] 核实原始授权和固定版本，只放行逐项有依据的用途。按任务 1 清单排除验证文档，训练语料流式统计有边界的重复片段，按已批准词表的读音核验，多音歧义留审。保留开发集可调阈值和独立来源数，禁止复制人名表及上游权重。
- [ ] 重跑测试，覆盖空语料、重复来源、嵌套词、未知读音和超大输入。验收产物为 `target/accuracy/discovery` 的审核清单及分层 TSV，提交 `feat(corpus): 按来源和用途审核新增词汇`。

### Task 5 · 分层打包和消融

**Files:** `core/Makefile`、`core/dictionaries.toml`、`core/tools/corpus/tests/test_discover.py`、任务 1 的回放与评测脚本。

**Interfaces:** 任务 4 产出接入 `vocab` 后、`counts` 前；使用 `lx-build` 原有读音、计数、打包和导出接口，实验目录互不覆盖。

- [ ] 写 `test_approved_name_reaches_dictionary` 断言 `assert exact_readings(name) == {expected}`，先证实旧包在正式读音查询中缺目标。
- [ ] `lingxi_guarded_cargo build --release --locked --offline -p lx-build`，将审核后的只读输入复制到工作树相对 DATA 目录，Makefile 复用预编译 LXB，禁止隐式裸跑 Cargo 或向主检出写入。分开构建仅人名、仅完整专名、二者同时、原始对照四组。按基础和领域包的许可更新 NOTICE，保留原有体积与平台上限。
- [ ] `lingxi_corpus_tests tests/test_discover.py`、`make -C core check-policy` 和各组正式库回放。验证基础库 AI 关闭时完整专名进首屏、时间义冷启动第一，已学“起手”后仍可选。记录剩余错误和增量字节，按独立增益决定是否采用。提交 `feat(dict): 将审核词汇接入独立词库构建`。

## 阶段四 · 独立神经网络拼音解码

### Task 6 · 真实训练、导出和离线评测

**Files:** 新增 `core/tools/experiments/pinyin_decoder/{train,export,evaluate,test_decoder}.py`、同目录 `requirements.txt` 和 `README.md`。

**Interfaces:** `decode(syllables: list[str], limit: int) -> list[tuple[str, float]]`。模型输入为规范音节 ID 序列，输出为逐音节汉字分数。包内 `decoder.onnx`、`syllables.json`、`characters.json`、`manifest.json` 和许可说明；清单固定张量名、维度、版本、上限、摘要和预处理版本。

- [ ] 写 `test_decode_without_preview` 与 `test_export_roundtrip`，断言 `assert target in dict(decode(keys, 2))`、`assert exported_top == training_top`。用原创、可学习的微型训练集验证，不传 L1 文本。先运行 `python3 -m pytest -q core/tools/experiments/pinyin_decoder` 确认缺少解码器。
- [ ] 在工作树隔离环境检查已有机器学习依赖，固定可用训练和 ONNX 导出版本。对任务 4 批准的文本按文档切分、去重和验音，剔除歧义训练对。实现小型双向 GRU、音节到汉字分类及有界逐音节解码，保留无前文能力。生成可在 ONNX Runtime 1.24.2 CPU 执行的包。
- [ ] 同命令复验导出一致性、空输入、未知音节、变长序列、坏包和非法分数。真训练记录命令、种子、资源和耗时，单列 L1 完整池无目标的封存样例命中率。合格包离线导入，权重不提交到 Git。没有合规可用数据时标为受阻，禁止把微型训练当交付。提交 `feat(model): 训练与验证独立拼音解码器`。

### Task 7 · 本地异步推理和候选融合

**Files:** `core/crates/ai/src/{scheduler,l2_contract}.rs`、`core/crates/ffi/src/host/l2.rs`、`core/crates/ffi/src/host/l2/tests.rs`、`apple/macos/Sources/LocalContextModel/PinyinDecoder.swift`、`apple/macos/Sources/ORTContextBridge/ORTContextBridge.mm` 与 `apple/macos/Sources/ORTContextBridge/include/ORTContextBridge.h`、`apple/macos/Sources/InputController/PredictionCoordinator.swift`、`apple/macos/Tests/AIProviderTests/PinyinDecoderTests.swift`。

**Interfaces:** 复用 `L2RequestStamp`。新增本地解码请求携带方案、未锁定音节路径、前缀和版本。Swift `decode(syllables: [String], limit: Int) async throws -> [(String, Float)]`。用版本化消息传递结果，既有本地评分 ABI 和旧宿主继续有效。

- [ ] 写 `decoder_rejects_stale_and_wrong_reading` 与 `testDecoderDoesNotNeedL1Preview`，断言 `assert_eq!(published_after_edit, 0)`、`XCTAssertTrue(results.contains { $0.0 == target })`。运行 `lingxi_guarded_cargo test --locked -p ffi --lib decoder`、`lingxi_swift_tests macos PinyinDecoderTests`，先见新能力缺失。
- [ ] 后台校验、导入和预热任务 6 的包，仅调度完整合法拼音路径，沿用 100 ms 本地防抖和 650 ms 请求限时。模型不可用保留旧路径。使用 `prove_l2_candidate_strict` 和原有登记、展示、选择令牌，不让模型写学习表。只补充，不新增自动置首权限。
- [ ] 同命令复查，覆盖多重切分、不可证明字符、同文去重、前缀变化、模型损坏、撤销、断网和竞争回包。用真实权重在隔离 macOS 客户端验证 L1 未命中时的可见与提交，其他宿主验证未知能力退回。提交 `feat(l2): 异步接入独立拼音解码并校验候选`。

## 阶段五 · 开放服务与兜底 C

### Task 8 · 地址、凭据和授权生命周期

**Files:** `apple/shared/Sources/LingxiAIShared/OfficialCloudProvider.swift`、`apple/shared/Tests/LingxiAISharedTests/OfficialCloudProviderTests.swift`、`apple/macos/Sources/CloudAI/{CloudGatekeeper,CloudAI,CloudCodec}.swift`、`apple/macos/Sources/HostSupport/{LingxiConfiguration,L3AutoConsentPolicy}.swift`、`apple/ios/Sources/LingxiIOSShared/IOSCloudSettings.swift`、`platform-only/windows/src/{ai,transport}.rs`，配套 CloudGatekeeperTests、IOSCloudConfigurationTests 和 Windows 单元测试。

**Interfaces:** Swift `CloudEndpoint.init(_ raw: String) throws` 提供 `completionsURL: URL`、`modelsURL: URL?` 和 `consentTarget: String`。Windows 复用 `cloud_completion_endpoint`、`cloud_origin` 和 `LocalEndpoint::parse_cloud`，新增等价授权目标，不能仅按 origin 复用不同路径的授权。

- [ ] 统一跨平台输入向量。断言 `XCTAssertEqual(url.path, "/team/v1/chat/completions")`、`XCTAssertNotEqual(oldTarget, changedQueryTarget)`、`assert_eq!(redirected_posts, 0)`。运行 `lingxi_swift_tests shared OfficialCloudProviderTests`、`lingxi_swift_tests ios IOSCloudConfigurationTests`、`lingxi_guarded_cargo test --manifest-path platform-only/windows/Cargo.toml --locked endpoint`，记录旧白名单失败和原本能通过的场景。
- [ ] 结构化解析域名、IPv4、IPv6、端口、路径与非凭据参数。根地址补 v1，完整路径不重复，保留参数编码。远程 HTTPS、回环可 HTTP。拒绝嵌入凭据、片段、控制字符及无效端口。移除供应商限制，预设只便于填写。发送前核对实际最终目标，禁止重定向。变更先关闭发送、取消旧请求、解除旧凭据与目标的绑定，配置持久化成功且重新授权后才可用。保留可证明等价的旧配置。
- [ ] 同命令加 `lingxi_swift_tests macos 'CloudGatekeeperTests|CloudTransportTests|L3PrivacySendTests'`，核对切换端口、查询、同域路径、旧密钥、保存失败、敏感输入和跨用途均零误发。按新规范更新旧白名单断言并保留原安全断言，清除重复判断。提交 `feat(ai): 将云服务授权绑定到用户确认的兼容地址`。

### Task 9 · 协议适配和配置体验

**Files:** `apple/macos/Sources/InputController/{PreferencesWindowController,InputController+Cloud,TranslationSettingsController}.swift`、`apple/macos/Sources/CloudAI/{CloudCodec,CloudAI,CloudQuickReplyService}.swift`、`apple/ios/LingxiApp/SettingsViewController.swift`、`apple/ios/Sources/LingxiIOSVoice/IOSVoiceCloudCodec.swift`、`platform-only/windows/src/{provider,offline_settings}.rs` 及 `apple/macos/Tests/CloudAITests/CloudCodecTests.swift`、`platform-only/windows/tests/host_provider.rs`。

**Interfaces:** 使用任务 8 的地址与现有 config.json。模型列表读取 `data[].id`，聊天响应读取 `choices[0].message.content`，交给各功能已有的严格解码器。

- [ ] 写 `testCustomServiceUsesMinimalBody` 和 `testUnavailableModelListAllowsManualID`，断言 `XCTAssertEqual(Set(body.keys), ["model", "messages", "stream"])`、`XCTAssertEqual(saved.model, typedID)`。先跑 `lingxi_swift_tests macos CloudCodecTests`，看到旧参数污染或模型被重写。
- [ ] 通用接口用非流式 Bearer 请求。已知预设按明确配置启用专属参数。用户主动获取列表或测试连接，列表不可用时支持手填 ID，不自动计费。测试只发固定无个人内容的消息。覆盖已有候选、改写、翻译、语音文本和快捷回复入口，不改变各自授权。
- [ ] 复跑并执行 `lingxi_swift_tests macos 'CloudAITests|CloudAISafetyTests'`、`lingxi_swift_tests ios 'IOSCloudConfigurationTests|IOSVoiceCloudConsentTests'`、`lingxi_guarded_cargo test --manifest-path platform-only/windows/Cargo.toml --locked --test host_provider`。用受控服务验证 401、404、429、超时、畸形和超长返回、模型列表缺失及成功测试后的候选生成，实看设置界面。提交 `feat(ai): 支持通用聊天参数和手填模型`。

### Task 10 · 自动与手动请求共用调度器

**Files:** `core/crates/ai/src/{scheduler,l2_contract}.rs`、`core/crates/ffi/src/host/l2.rs`、`core/crates/ffi/tests/cloud_l2_end_to_end.rs`、`core/tools/cloud-l2-eval/{calibrate,test_calibrate}.py`。

**Interfaces:** `FallbackTrigger::{Automatic, Manual}`，`FallbackAction::{Skip, Wait, Dispatch, Reuse}`，`fn decide_fallback(input: &FallbackInput) -> FallbackAction`。输入使用同一代次的候选摘要、模型结果、权限、可展示位置、请求状态和触发来源。

- [ ] 写 `manual_reuses_inflight_and_rejects_aba`，断言 `assert_eq!(dispatches, 1)`、`assert_eq!(old_token_commits, 0)`。运行 `lingxi_guarded_cargo test --locked -p ffi --test cloud_l2_end_to_end` 证明现有入口缺失。
- [ ] 实现设计第 6 节状态表。自动保留 150 ms 云端防抖，等本地结果或截止，不可用时直接按传统证据判断，云端请求限时 7700 ms。完整稳定偏好、可靠一致、没有位置时不自动请求。手动跳过可信度及剩余等待，不跳过安全、频率和权限，自动每代最多一次。待发升级、在途复用、失败重试换请求身份。旧纠错与固定表达资格独立判断，合并同次派发。
- [ ] 复跑测试及 `lingxi_guarded_cargo test --locked -p ai --lib scheduler`，用注入时钟覆盖改回相同拼音、双击、切换服务和离线。用开发集校准、封存集统计漏触发、付费次数和误改，未校准只对明确缺失自动补查。提交 `feat(ai): 统一低可信自动补查和主动补查`。

### Task 11 · 宿主入口与选择

**Files:** `apple/macos/Sources/InputController/{InputController,PredictionCoordinator,PredictionCoordinator+Cloud}.swift`、`apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift`、`apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift`、`platform-only/windows/tests/host_ai.rs`，逐端沿已有 L2 宿主入口接线。

**Interfaces:** 组合态“AI 补查”动作映射任务 10 的 Manual。桌面用可配置无冲突快捷键与菜单，具备对应能力的移动宿主使用现有工具入口。未提供云候选功能的平台只验证退回。

- [ ] 写 `testManualLookupKeepsSelectionAndFocus` 和 `testLocalModeNeverSendsCloud`，断言 `XCTAssertEqual(cloudPosts, 0)`、`XCTAssertEqual(client.text, selectedText)`。先跑 `lingxi_swift_tests macos 'CloudIntegrationTests|L2SelectionPanelTests'`。
- [ ] 提供短暂等待、无新增、无可用位置和失败反馈。不得抢系统按键或覆盖已选前缀。自动失败静默。核对本地模式、无模型、已满槽、翻页、失焦、旧令牌、连续输入和选择后回读。
- [ ] 复跑 Swift 测试与 `lingxi_guarded_cargo test --manifest-path platform-only/windows/Cargo.toml --locked --test host_ai`。用受控回包记录派发、返回、去重、校验、渲染、选择和实际提交的分项计数，不写入用户文本。提交 `feat(host): 接入组合态 AI 补查和反馈`。

## 阶段六 · 整体验收

### Task 12 · 报告、清理和导航

**Files:** `core/tools/corpus/corpus/accuracy_matrix.py`、`core/tools/corpus/tests/test_accuracy_matrix.py`、`docs/eval/2026-12-29-dictionary-accuracy.md`、`FEATURE_LOCATOR.md`、`docs/reference/FEATURE_LOCATOR.md`、`docs/guides/2026-12-25-system-input-method-checklist.md`。

**Interfaces:** `assess(baseline: dict, candidate: dict, manifest: dict) -> dict` 使用现有 `candidate_quality.compare`，输出每个分桶的原始分子分母、退步 ID、置信检验、性能和放行原因。

- [ ] 先写 `test_missing_bucket_cannot_pass` 与 `test_one_scheme_regression_blocks_default`，断言 `assert not report["eligible"]`。运行 `lingxi_corpus_tests tests/test_accuracy_matrix.py`，确认缺少判定。拒绝样本不配对、分桶缺失和仅报告均值。
- [ ] 按任务 1 冻结清单，比较原版、仅词库、仅算法、二者结合、再加真实神经模型、最后加兜底六组。至少三轮同机交错 A/B，逐桶报 Top-1、首屏、Top-K、字准、入池和可选率。引擎 P99 ≤ 5 ms、按键 P95 ≤ 5 ms、首候选可见 P95 ≤ 20 ms。分列 CLI、宿主、模型、网络及资源占用。未授权的真实云服务和 Windows 交互均标未测。
- [ ] 执行 `lingxi_corpus_tests tests`、`make -C core check-policy`、`lingxi_guarded_cargo fmt --all --check`、`lingxi_guarded_cargo clippy --workspace --all-targets --all-features --locked -- -D warnings`、`lingxi_guarded_cargo test --workspace --locked`、受影响宿主测试和隔离客户端真实交互。记录失败和跳过原因，不放宽基线。
- [ ] 删除已替代的实现和过期说明，核对根索引转发、reference 实现定位、操作指南和实际测试命令。报告各取舍、撤回步骤、性能和代码净变化。更新工作树图谱，运行 `git diff --check` 并逐项复查提交。提交 `docs: 更新输入准确性证据、参考索引与验收说明`。保留专用分支，禁止合并或发布。
