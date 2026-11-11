# Local Context Reranker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 macOS 已启用 local L2 的用户提供不阻塞 L1 的跨上屏首词置换，在封存验收前不授予生产执行权。

**Architecture:** Swift 原生 ORT 只计算固定真实候选的完整/空上下文分，Rust 执行独立 `local-context-v1` 策略并复用既有 pending/readiness/apply 展示投影。沿用唯一 Scheduler 和 envelope dispatcher；通用/cloud decision 不能获得本机数值权限。

**Tech Stack:** Rust workspace (`ai`, `format`, `ffi`), Swift 6 strict concurrency, macOS-only Objective-C++ ORT bridge, official ONNX Runtime 1.24.2 CPU, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-10-local-context-reranker-design.md`

## Global Constraints

- 原实施范围：当前 `local-context-reranker` worktree；不改原始 checkout，不自动 commit/push/merge/install。**2026-11-11 收尾授权修订**：用户现明确要求提交本次工作、`--ff-only` 合入本地 main、保全忽略证据后删除本 worktree/分支，并为下一会话保存接手 prompt/plan；仅这些 Git/清理操作获准，不含 push、发布或安装。下文先前「不提交/合并」「保留工作树」是各阶段历史状态，不撤销本次明确授权。
- 所有 Cargo（含 fmt）经 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo ...`，从 worktree 的 `core/` 执行，遵循 `core/CLAUDE.md`。
- Rust 不读时钟、不联网、不起线程、不引 tokio/ORT/Apple 类型；unsafe 仅 ffi/format。
- 模型 25M SHA `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f`，ORT 1.24.2；GPL 仓库不复制、不链接、不运行。
- 策略固定 Top-12 后同字长过滤、首选 1–4 Unicode scalar、上下文末尾 64 scalar、sum log-prob、beta=0、全竞争者间隔≥2.0、相对空上文偏好增益>0。
- cloud 与旧 FM 请求最多5项；不扩大 cloud 授权或增加默认请求；仅 `ai_master_enabled && l2_enabled && provider=local` 可准入。
- 无跨请求 KV 缓存、无多模型 fallback、无新模型管理 UI；只影响显示首选，不持久污染 L1 排名。
- final 163条只在实现和策略冻结后评一次；LCCC test 不解封；性能报 P50/P95/P99。

## Review Focus

- 上文含 emoji/混合脚本或 candidate 有 OOV：不能把 unk 分数当强语义证据（Task 4）。
- 同文候选部分覆盖/多音读音：完整 raw span 与本地读音证据必须绑定，不能只用字符串定位（Task 3）。
- 快速输入取消时 ORT 尚未返回：物理单 slot，不积压每击键任务，不阻塞 L1（Task 4/5）。
- 首行几何刷新或导航发生在 score 和 apply 之间：既有 readiness 重新核验且不闪回（Task 5）。
- 模型缺失、旧 bundle 与新 wire 混用：失败维持 L1，不转云、不默认启用（Task 2/4/6）。

---

## File Structure

- `core/crates/ai/src/local_context_score.rs`：纯数值评分门及单元测试；`ai/src/constants.rs` 集中策略常数；`ai/src/lib.rs` 最小导出。
- `core/crates/ffi/src/ai_wire/local_context_score.rs`：独立有界 numeric wire，不加入通用 JSON decision。
- `core/crates/ffi/src/host/local_context_score.rs`：pending local 请求、完整 context/preview 身份核对与既有 promotion 安装。
- 既有 `format/constants.rs`, `ai/l2_contract.rs`, `ffi/ai_wire/{l2_codec.rs,contract/l2.rs}`, `ffi/host/l2.rs`：preview local12/cloud5 与 dispatch 来源绑定。
- `apple/macos/Sources/AIHostBridge/AILocalContextScores.swift`：Sendable score DTO 与独立 kind 编码；既有 result delivery/wire 类型保持旧调用默认值。
- `apple/macos/Sources/LocalContextModel/`：Swift scorer、tokenizer、只读资源清单；`Sources/ORTContextBridge/`：Session/Tensor/Run 及错误边界。
- `AIProvider/ProviderDispatcher.swift` 与 `InputController/InputController+Cloud.swift`：唯一生产注入；`PredictionCoordinator.swift`：promote-only 终结通知。
- `apple/macos/Tests/{AIHostBridgeTests,AIProviderTests,TrackBTests,FrameGateTests}/`：wire、原生运行、取消/投递/应用；不创建新的产品框架。
- `docs/eval/2026-11-10-local-context-reranker.json` 与 `-manifest.json`：校准聚合指标、hash、冻结策略和失败；实验原始词库候选不入库。2026-11-11 修订：原校准字节保持不变，Task7 使用独立 `-final.json` / `-final-manifest.json`，补修验证另附记录。

### Task 1: Pure Rust local score policy

**Files:** Create `core/crates/ai/src/local_context_score.rs`; modify `ai/src/{constants.rs,lib.rs}`.

**Interfaces:**
- `LocalContextScore<'a> { text: &'a str, with_context: f32, without_context: f32 }`。
- `local_context_winner(context: &str, scores: &[LocalContextScore<'_>]) -> Option<usize>`，返回输入窗口 index，无身份/权限含义。
- 边界负责保证 score 与候选对齐；纯门拒绝超12项、无有限数值、空上下文、不在1–4字范围。纯门不读词表：上游一旦发现候选 OOV，必须不调用本函数；后续 Task 3 负责本地完整读音/身份与权限。

- [x] 写测试：`promotes_clear_contextual_winner`：`原词(-4,-2), 新词(-1,-2), 他词(-5,-4)`→Some(1)；同分/最高原词→None。
- [x] 写测试：`compares_every_same_length_rival`：分`[-8,-1,-1.1]`→None，即使相对首词足够大；不同字长高分不参与，但窗口外同长度不得补入。
- [x] 写测试：`requires_positive_context_gain`：`[-4,-1], e=[-5,-1]`→None，增益恰为0也拒绝；margin恰2.0允许。
- [x] 写测试：空/全空白上下文、0/1/13项、1–4字边界、NaN/Inf、有限极值运算不得误准入、重复文本→None。
- [x] 跑 `... cargo test -p ai local_context_score --lib`，确认 RED（缺符号或未实现），保留失败证据。
- [x] 在 constants 定义 preview=12、min/max length=1/4、min margin=2.0、context scalars=64；纯门保持同分原序并拒绝非法输入，不接旧 `RiskSignal`。
- [x] 同一命令 GREEN，再跑 `... cargo test -p ai --lib`，只在二者通过后勾选本任务。

### Task 2: Local12 preview and independent score wire

**Files:** modify preview/codec paths from File Structure; create `ffi/src/ai_wire/local_context_score.rs`, `AIHostBridge/AILocalContextScores.swift`; tests in `ffi/src/ai_wire` and `AIHostBridgeTests/AILocalContextScoreWireTests.swift`.

**Interfaces:**
- Rust `LocalContextScoreResult { request: L2RequestStamp, model_digest: [u8;32], policy_version: u32, context_digest: [u8;32], scores: Vec<LocalCandidateScore> }`。
- `LocalCandidateScore { source_digest: [u8;32], with_context: f32, without_context: f32 }`。
- 独立 envelope schema=4/kind=6（与旧 L2 result kind=5 不同）；先全仓核验 result kind6 没有其它生产占用，再固定并文档化。`LxAiResult.kind` 顶层与 L2 envelope 内部 schema/tag 必须精确一致为 4/6，Rust ingress 两处均校验。
- Swift 对应 `AILocalContextScores` 和 `AILocalCandidateScore`，`AILocalContextScoreWireCodec.encode(_:) -> Data`；`AIL2ResultDelivery.kind` 默认5。只扩 delivery kind 存储，不造 factory；Task5 再由内建 local scorer 所在边界新增 private `localContextScoreDelivery(_:owner:)`，cloud/provider 通用路径拿不到该 factory。
- wire 字段按上述顺序、所有 f32 IEEE754 little-endian，score项最小40bytes，list≤12、payload≤16KiB、禁止 trailing/pad/NaN/Inf/重复source。

- [x] 写 Rust/Swift相同 fixture round-trip：12通过、13拒绝、truncated/trailing/nonfinite拒绝、旧kind5不能解析score；保留RED（初始中断部分无可见RED的限制已在 task-2-report 披露）。
- [x] Rust本地 preview12、cloud5 在 bind处选择；结构decoder cap12不代表cloud可发12，追加cloud6拒绝测试。旧FM adapter在调用原CloudCodec前显式取5。统一结构 wire cap 12，cloud语义cap 5在source privacy branch与encoder各验证一次。
- [x] 编写双端编解码，抽取复用已有 stamp reader/writer，不重写整个L2 codec；顶层/内部kind一致（native decoder 已校验，生产 ingress 路由归 Task3）。
- [x] 2026-11-10 修订：普通合法空结果也发送现有 kind28 空 overlay 终结；先测 no-token/no-promotion/L1不变和同输入 follow-up 可继续。旧 slow-FM 固定件须明确断言回复不在 FM 可见前5项，另测重复回复正常终结；不放宽去重/身份/时限。
- [x] `... cargo test -p ffi local_context`；`swift test --package-path apple/macos --filter AILocalContextScoreWire`，GREEN后跑已有L2 wire测试。

### Task 3: Rust local provenance and shared promotion application

**Files:** create `ffi/src/host/local_context_score.rs`; modify `ffi/src/{host.rs,host/l2.rs,ai_host/exports.rs}`（实际module声明随现有布局）；tests `host/local_context_score/tests.rs`。2026-11-10 Task3 复审修订：如需读取 Engine 私有词典证据，允许在 `engine/src/engine/l2.rs` 及其 tests 添加最小只读严格读音证明入口；不得更改旧 `prove_l2_candidate` 的 OOV 准入或 L1 排名。

**Interfaces:**
- `LxHostInner::publish_local_context_scores(result: LocalContextScoreResult, identity: TrackBCIdentity, now_ms: u64) -> Result<(), LxStatus>`。
- pending本地证据保留从Engine重建的有序preview与模型输入context摘要，直接使用Task2 DTO，不另建通用 registry。
- 常量 `LOCAL_CONTEXT_PROFILE_APPROVED=false`，仅Task7准入报告通过后改变。测试注入approved只在cfg(test)。

- [x] 测试local/approved正确stamp能建pending；cloud pending即使相同model hash也拒绝，FM通用kind5不能触发此门。
- [x] 测试任一request/config/privacy/context/generation/candidate source变更、未知模型/策略、deadline、缺首行度量、导航、显式选词冲突、重复投递均不能申请promotion。
- [x] 测试preview项映射回完整L1 index、部分span/不严格读音拒绝、原首选不合法拒绝；稳定移动保留旧首选且不制造L2token。
- [x] 跑RED，接入独立kind6 ingress。Engine证明、selection veto和readiness/apply沿既有函数复用，不把新策略伪装成旧 `LocalRule`，不更改旧cloud risk门。
- [x] promote-only仅发布既有空overlay终结effect；准确none仍清请求不改L1。
- [x] 跑GREEN和 `... cargo test -p ffi`；初次及严格证明/handler移动的独立security review均已完成，无达到门槛的新增HIGH/MEDIUM；后续native/宿主集成须另行审查。

### Task 4: macOS-only native ORT scorer and resource delivery

**Files:** create `apple/macos/Sources/{LocalContextModel,ORTContextBridge}`; modify `apple/macos/Package.swift` and macOS resource preparation/build scripts（先定位现有脚本再最小扩展）；create `Tests/AIProviderTests/LocalContextModelTests.swift`；resource manifest + Apache/MIT notices。

**Interfaces:**
- `public protocol AILocalContextScoring: Sendable { func score(_ request: AIL2Request) async throws -> AILocalContextScores; func cancel(request_id: UInt64) async }`，置于AIProvider并由LocalContextModel实现（避免循环：若target依赖需要，以AIHostBridge为协议归属）。
- 原生 `LocalContextModel` actor持有一个Session与物理执行slot；score返回Task2 DTO，既有bounded request拥有数据。
- `ORTContextBridge`仅导出session创建/释放、typed tensor Run与output拷贝，Bool维持Bool；typed错误不含原文。

- [x] 先测试标量截断64、标点保留、候选OOV拒绝、上下文编码固定、同请求对齐；不使用GPL实现或脚本。
- [x] 以临时探针验证过的官方ORT API独立实现桥；在Package固定官方binary/runtime1.24.2与checksum；真实图加载失败/资源hash不符返回unavailable。
- [x] 完整与空上文两臂按全量契约评分，禁止跨请求缓存；IO和Run不在MainActor，不每次请求重载Session。
- [x] RED/GREEN测试取消后旧Run未退出不并发第二Run、不排无限队列、取消结果不会交付；未知字符不会获准promotion。
- [x] `swift build --package-path apple/macos`；`swift test ... --filter LocalContextModel`，并用真实已固定模型测原生分数/策略，不用Python分数当逐值金标。
- [x] 模型不入Rust或iOS shared target；build显式复制到macOS签名包并带NOTICE，运行中不下载。记录准确资源/ORT build hash；实际模型签名包/resource seal验收仍待Task7，不以脚本复制测试冒充。

### Task 5: Unique dispatcher, promotion-only notification and live L1 isolation

**Files:** `AIProvider/ProviderDispatcher.swift`, `InputController/{InputController+Cloud.swift,PredictionCoordinator.swift}`, `AIHostBridge/RustAIHostBridge.swift`；test `AIProviderTests/LocalContextDispatchTests.swift`, `TrackBTests/CoordinatorTests.swift`, `FrameGateTests/PromotionControllerTests.swift`。2026-11-10 接缝修订：允许最小修改 `core/crates/ffi/src/ai_host/wake.rs`、`host/local_context_score.rs` 的同一注册谓词可见性/只读查询及现有 FFI wake/host 测试，使精确原生身份进入 kind27；其他 local/cloud 路由、profile/数值策略/权限不变。

**Interfaces:**
- Dispatcher新增独立 `localScorer: (any AILocalContextScoring)?` init参数，默认nil保持旧caller兼容；local请求只选scorer或旧FM其中一条，不同时执行。
- score结果用Task2专用encoder，由AIProvider内建scorer分支的private `localContextScoreDelivery(_:owner:)`封装；cloud/通用Provider只走原raw encoder，不能使用该factory。Entry取消目标保留原请求的provider/scorer，不按当前设置查找。
- `deliverL2`使用delivery.kind；默认5保持旧编码，6使用独立完整envelope。

- [x] 测试local一次物理调用、cloud绝不调用scorer、AI关闭/模型缺失只保留L1、不额外fallback、旧FM最多5项；RED。
- [x] 生产`InputController+Cloud.swift`注入scorer，替换默认FM键盘local入口，不启用ProviderSeam；原语音/旧TrackBC provider不改。
- [x] 空overlay终结effect继续到InputController readiness权威，而不是提前continue；无pending时仍清普通空overlay。
- [x] 测试focus/config/generation变化后旧callback、timeout、几何刷新、导航freeze、人工偏好、重复通知不会错误安装；继续编辑触发新generation后可重算（复用既有权威路径；Task6仍须补全数值链与新逻辑覆盖证据）。
- [x] 2026-11-10 隐私边界修订：新 native local 在 dispatch、callback-to-Rust 和 readiness/apply 前复用当前完整宿主隐私策略；缺策略/未知目标/`privacyAllowsAI != true`/secure 均拒绝。敏感判定变化同步清除 Rust pending/readiness（现有 reset/失效路径），不止取消 Swift task；测初始未知、允许→敏感、敏感→允许旧回包不复活。Rust 不新增虚假敏感测量值。
- [x] 运行相关Swift套件GREEN；跑全Swift测试前确认FFI静态库是本worktree新构建，不能误链main旧库。

### Task 6: Product-equivalent calibration replay and coverage

**Files:** `docs/eval/2026-11-10-local-context-reranker.json` 与 `-manifest.json`；测试/离线replay放入现有实验工具边界，不输出第三方候选明文到仓库。2026-11-11 修订：完整当前批次冻结按 spec §2.7，保留历史不等输入诊断；审查补修只处理离线 replay 最终 flush 错误传播及 cloud 恰5项成功回归，不改数值策略或原校准文件字节，另记代码/验证 addendum。

**Interfaces:** 冻结输入清单（model/runtime/dictionary/code/policy hashes）、source分组、产品同构scorer/纯门调用与聚合report，不新增评测模型。

- [x] 用生产 C API scorer 对 calibration154 + directed26 同构回放探针：逐项分数 abs diff≤1e-5，winner/margin/gain sign/admission每例全等；否则停止，不解封final。
- [x] 校准集真实原生评分+Rust门结果与既有冻结策略逐例核对；输入契约变化则记录新结果，不复用旧百分比冒充产品分数。
- [x] 报top1/MRR/pool hit/rescues/breaks/wrong_changed/changed，以及有无完整上下文差异；全部无目标也必须记入分母。实现spec §2.6 冻结的 92-source paired case-weighted bootstrap：10,000轮，seed 20261110、NumPy 2.5.4 default_rng multinomial、双侧percentile95% linear quantile；逐例用唯一精确gold target，单列 `accuracy_when_changed=rescued/changed`，changed=0时N/A。
- [x] 运行Cargo fmt/check/clippy/相关workspace tests；Swift相关+全量test；Rust新逻辑llvm-cov与Swiftenable-code-coverage≥80%，供应商二进制除外。
- [x] 分开记录冷加载、评分、校验/应用P50/P95/P99与RSS/footprint，按键/L1可见只可来自真实IMK测量；不可用离线sum替代。
- [x] 对实际diff做独立review/security review并修复确认问题；final仍不读取。2026-11-11 完成：原审查与补修复审均 Compliant/Approved，安全初审/跟进无新增达到门槛问题；补修聚焦15/15、workspace2,205通过/7忽略，原校准证据未改。完整证据与边界见本计划 SDD ledger/addendum；未验证实机 IMK、模型独占内存或签名模型包。

### Task 7: One-shot sealed final and explicit profile admission

**Files:** `docs/eval/2026-11-10-local-context-reranker-final.json` 与 `-final-manifest.json`；Task3 profile常量（仅通过时）及最小必要的 cfg(test) 显式 false/true override。2026-11-11 修订：保留原 Task6 JSON/manifest 字节不变并链接其 hash 与补修记录；评分前代码冻结与之后准入/测试专用修改分开记录。Task6 正式完成前不启动；一次性排他预留输出，部分失败不得静默重跑；LCCC test 不解封。若 final 失败不做额外准入接缝改动。可按 spec §8.3 的既有非安装开发路线验证携带模型的签名开发包，但不能称生产发布、绕 release/receipt gate 或代替 IMK 实测。

- [x] 冻结模型/hash/运行库/代码与策略，记录final输入hash；不更改原始封存文件。2026-11-11 执行澄清：若既有 parity runner 必须输入 reference vectors，先在现有 LocalContextModelTests 边界新增最小测试专用 production-score 导出 runner，用原创 toy 验证输出排他预留与错误路径并冻结代码；不虚构 final reference，也不为 final 额外运行探针。所有保存 final 的输出排他新建并保留部分失败，后续普通回归必须取消 final 专用 env，不能再次评分。
- [x] 一次运行163条原创final，保存不可覆写的新输出和source聚类bootstrap；LCCC test不运行。
- [x] 检查净救回>0、baseline-correct breaks=0、源句聚类增益95%CI下界>0。失败即保持profile未准入，不调阈值后宣称同一final通过。
- [x] 独立披露wrong_changed/changed和定向集残余失败，包括“参考→示例”未解决；更新report状态。
- [x] 通过才将profile标记准入，仍不改变l2_enabled默认false；重跑准入与禁用/模型缺失回归，不以final继续调参。
- [x] 若无法真实安装/打字测量，明确剩余验收，不替换已安装输入法bundle、不提交/合并。2026-11-11 完成：独立规格/质量 Compliant/Approved、无 Critical/Important/Minor；安全审查无新增达到门槛的 HIGH/MEDIUM。保存分数独立复算134→143/163、9救回/0弄坏/0错误改动、93来源簇95%CI +1.948..+9.525pp。profile准入不改变L2默认关闭；原校准字节保持不变。9项固定资源缺失，未构建携带模型的签名开发包、未验证资源签名或实机输入延迟/内存；整分支终审另行执行。

## Final whole-branch review follow-up（2026-11-11）

- [x] 修复终审确认的两项打包缺陷：固定模型资源与 bundle 验证器精确白名单/清单校验闭环；静态链接 ORT 的 L1-only 包亦始终附带固定 MIT/ThirdPartyNotices。先测行为 RED 再最小修复，覆盖复制、实际 bundle 验证及缺失/损坏/未知资源拒绝。保留所有 release/receipt/签名门禁，不重跑模型/final，不改冻结数值代码或原始报告字节。
- [x] 一次聚焦复审上述修复及受影响消费者，完成新快照/hash/回归核验；仍单列未交付签名模型包与实机测量。终审初轮 Needs fixes，不以 Task1–7 已完成冒充整分支批准。2026-11-11 收尾：独立聚焦复审 Approved，两项原始缺陷均解决、无遗留阻断代码问题；六文件修复快照与固定证据核验一致。控制器新鲜验证两条打包成功路径通过；此前新鲜既有 bundle28通过，新打包测试8项=7通过+1真实资源具名跳过。最终完整 Swift 日志独立核对为2,002通过/36跳过/0失败。控制器重新运行 shell 发布/安装夹具门禁仍26/27：`test_full_dictionaries_are_copied_hashed_and_verified` 的既有17B `base.lx` 触发未改40MiB门槛；失败在复制许可之后、最终bundle验证之前，非本修复引入。不宣称全部门禁通过，不进入集成/发布。9项固定词库/辅助资源仍缺失，未构建真实携带模型的签名包、未测liveIMK/模型独占内存。保留工作树与证据，不提交/合并/安装；评分与封存final不重跑。

## 2026-11-11 集成前补验证（取代上节门禁未绿的当前状态）

- 用户明确要求本次提交、合入 main、保全证据后清理 worktree，并编写下一会话 prompt/plan；不含 push 或安装。
- 针对既有 `test_full_dictionaries_are_copied_hashed_and_verified`，先新鲜复现17B夹具触发40MiB门槛，再仅将测试文件稀疏扩到 `40 * 1024 * 1024 + 1` bytes。复制字节一致、manifest SHA与篡改拒绝断言全部保留；生产尺寸门槛、策略、模型及冻结报告未改。最小差异已逐行复核，不引入新的产品行为。
- 修复后新鲜 shell 全量 **27/27通过**；Rust workspace **2,206通过、7忽略、0失败**；普通 macOS Swift **2,002通过、36跳过、0失败**。Swift 跳过包括明确未设置的封存 final，未发生模型/final/replay/performance重跑。
- 新鲜 `cargo fmt --all --check`、`cargo check --all-targets --locked --offline`、`cargo clippy --all-targets --all-features --locked --offline -- -D warnings` 全部通过；Cargo均从core经排他锁与既有guard执行。release `libffi.a` 前后仍为 `d1aef1349ded096b8d9c3a9b6a2b3efbb904d48463ad44d8d250beba10e5e96f`。
- 证据日志位于忽略SDD目录的 `whole-branch-fix-integration-{fixture-red,fixture-green,shell-green,rust-green,swift-green,rust-checks}.log`；清理前必须保全它们与旧原始评测/审查证据，不提交原始上下文、候选或分数。
- `/verify` 已调用：通用detector列出Cargo build/lint与基于origin/main的pregate，runner信任状态为untrusted。本轮不修改全局信任、不执行可能外发的startup/sync/telemetry、不用未包guard的通用Cargo命令；以上为本机项目命令验证，不冒称gstack全门禁认证。
- 资源澄清：九项资源缺的是原worktree副本，主checkout的 `core/data/out/` 九项均存在，`core/data/levels/` 两项亦存在。主checkout的base/domain SHA与Task6冻结清单一致，但下一任务仍须核验完整来源/许可/构建契约后才显式materialize；本轮未复制词库强做开发包。
- 仍未验收：真实携带模型的签名开发包与resource seal、live IMK按键到可见延迟、打字体验及模型独占内存。`actualPinnedModelPackagePassesWithoutInference`仍具名跳过。下一计划承接这些交付缺口，不重新执行已完成Tasks1–7或封存final。

## Self-review

- Spec §§1/3/6：Tasks4–5保持平台/线程/授权与许可证边界；§§4–5：Tasks1–3；§8：Tasks6–7。
- 数值index仅为建议，授权与稳定candidate身份属于Task3；全链readiness属于Task5，不把纯门测试当端到端验收。
- physical slot与逻辑取消分别测试；cloud5与local12分别测试；未批准profile与AI默认关闭分别测试。
- 原生协议的最终target归属以无环依赖为准，不能让AIProvider和LocalContextModel相互依赖；推荐协议与DTO均归AIHostBridge。
- 提交步骤遵守用户“未请求不commit”，每个任务以测试+diff review作检查点。
