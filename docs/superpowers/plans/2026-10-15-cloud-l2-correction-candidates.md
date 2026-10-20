# Cloud L2 与键入纠错候选 Implementation Plan

> **〔2026-10-18 整体失效声明（Task 0 文档同步）〕** 本 plan **整体为历史旧计划，不得执行**。权威文本为 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - 其中全部 rank/reorder 步骤、独立 Continuation 步骤、旧纠错候选身份/选择/学习步骤与验收，均由 1018 spec §6–§9、§17 取代；不得按本 plan 的任何任务顺序或接口事实实施。
> - 仅保留任务拆解格式作为历史经验；若需实施 L2/L3，必须先按 1018 spec 重新编制计划并获批准。
> - 本文历史身份与修订记录保留。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 L1 即时可用的前提下，接通可切换的 Cloud/Local L2、受键入证据约束的纠错候选、星光与正常选择学习，并用离线测试证明完整控制流。

**Architecture:** Rust Scheduler 独占调度与版本真值，Engine 在异步准备阶段验证、登记纠错，选择阶段复用原 commit/Learner。Swift 负责设置、授权、提供方与最终发送门；候选显示通过准备、安装、发布确认原子切换。保留旧 Track A ABI，以新增 B payload 和入口承载纠错身份。

**Tech Stack:** Rust workspace；Swift 6 严格并发、AppKit、Foundation/URLSession、Security/Keychain；现有 cbindgen。无新第三方依赖。

**Spec:** `docs/superpowers/specs/2026-10-15-cloud-l2-correction-candidates-design.md`（用户已确认）；未修订条款沿用 `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` 与 `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`。

状态：仅实施计划。本文所有测试命令、提交与 worktree 操作均为后续执行步骤，不是已执行记录。当前不调用真实 Cloud/FM、不安装、不提交、不合并。

## Global Constraints

- Track A 完全本地同步，引擎单键 p99 ≤ 5ms；host AI-on 相对 AI-off 增量 p99 ≤1ms。L1 首帧不得等待 AI、快照构造或网络。
- Rust 不联网、不调系统 API、不读时钟、不起线程；时间由宿主注入。`tokio` 不进任何 crate，unsafe 只允许在 format/ffi。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/cli；ai 不新增 engine/dict 依赖，文本读音核验留在 Engine。
- Swift 6 严格并发，无第三方 UI。通信、文档、注释用中文；标识符、命令和提交类型用英文。
- Cloud 为默认模式选择，上传仍需有效授权与隐私证据；任何失败只回退当前 L1，不自动切 Provider、不自动 retry、不触发 C。
- Continuation 独立；Space/数字不接受 suffix。C 的用户显式触发、Edit Transaction、expected_commit/nonce 与本地 FM 物理 slot 纪律沿用。
- 不读取外部文档凑前文，不读取剪贴板；上下文清除沿现有硬边界。未选择/拒绝/stale/仅显示纠错不学习。
- 不复制 `/Volumes/TBU4/Github/qingjian` 的 GPL 代码、词条或固定件；仅采用设计中已记录的异步首帧、序号失效与末尾槽机制。测试文本自行编写。
- 代码执行在独立 worktree，最终只能 `--ff-only` 合并；本计划采用项目既定的 subagent 执行、主 Agent 验收方法。提交只包含任务文件，不加署名行。

## Review Focus

1. 用户鼠标按下后、抬起前发生 AI 排序或窗口换行：必须拒绝旧点击，不选中相同下标的新文本。Task 9/11 的 `staleMouseUpCannotSelectReplacement` 固定此行为。
2. 双拼单键错误碰巧成为另一个合法音节：仍须按实际 schema、全文规范读音与上下文资格验证，不能凭拼音合法放行。Task 1 的 `xiaoheWrongReadingIsRejected` 覆盖。
3. 设置写盘失败、重启或旧版本遗留关闭状态：不能恢复为已授权 Cloud，不能重启已关闭 AI。Task 6 的 `migrationAndFailedSaveStayDisabled` 覆盖。
4. 已发出网络请求后进入安全输入或切换目标：取消传输，同时使发布和学习失效；取消未及时物理返回也无副作用。Task 7/11 的 `secureAfterResumeDropsLateReply` 覆盖。
5. 学习满容量或用户词词典重建使 WordId 过期：正常上屏不能失败、重复或记入错误读音。Task 2 的 `dictionaryEpochAndCapacityPreserveSingleCommit` 覆盖。

## 1. 工作基线、模块与依赖

实施开始时记录 `git rev-parse HEAD`、工作树状态、Rust/Swift/Xcode/cbindgen 版本。根目录当前尚未提交的设计文档必须按明确文件清单复制进新 worktree，不能通过 `git stash -u` 搬走用户状态。执行时用 using-git-worktrees skill 创建 `feat/cloud-l2` / `/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`；若已存在先核对归属，不能覆盖或删除。只在分支内提交确认过的设计和本计划，之后开始 Task 1。

| 用户模块 | 任务 | 交付 |
|---|---|---|
| 1. Cloud L2 Rank/Correction/Continuation Provider | 1–5、7–8 | 先补 Engine/FFI 可信候选契约，再接 Swift adapter |
| 2. 设置 UI 与持久化 | 6 | 模式、1/2 槽、已有关闭状态、授权与错误反馈 |
| 3. ConfigChanged 到 Scheduler | 3–6、8 | 模式与 capability/config revision 生效并使旧任务失效 |
| 4. 脱敏、Keychain、generation、取消、stale | 4、7、11 | 离线 mock、最终发送门与竞态矩阵 |
| 5. 候选重排端到端接线 | 9–11 | 原子显示、星光、统一选择/学习与性能回归 |

```mermaid
flowchart LR
    T1[1 证据与读音] --> T2[2 Engine 身份与学习]
    T2 --> T3[3 B 契约与 FFI]
    T3 --> T4[4 Scheduler]
    T3 --> T5[5 Swift DTO 与桥]
    T5 --> T6[6 设置]
    T5 --> T7[7 隐私与传输]
    T4 --> T8[8 Provider 接线]
    T6 --> T8
    T7 --> T8
    T4 --> T9[9 原子候选与星光]
    T5 --> T9
    T4 --> T10[10 标定工具]
    T8 --> T11[11 集成验收]
    T9 --> T11
    T10 --> T11
```

Task 4/5 可并行，Task 6/7 可并行；同文件的变更由一名 writer 集成，Cargo 与链接构建串行。不得并行修改 `AIHostBridge.swift`、`track_bc.rs` 或 `TrackBCoordinator.swift`。

## 2. 实施前冻结的工程选择

### 2.1 支持矩阵与身份

首版支持 `quanpin` 和 `xiaohe` 的 ASCII 小写键串单字节替换、插入、删除。编辑 offset 为**原始剩余键串的 byte offset**，按原坐标升序重放；from 必须匹配原字节，重复/重叠编辑拒绝。至少 1 次、最多 2 次编辑，且 `4 × edit_count ≤ original_keys.len()`；原键串与纠正键串均 ≤4096 bytes，并受 Engine `max_keys` 更小值限制。纠正文本 ≤1024 UTF-8 bytes，规范音节最多32个，每次最多2个提案。

不支持转置原语、零编辑同音润色、修改已选前缀、撇号/音节边界操作、简拼/半音节猜测。双拼不借全拼规则兜底。重放后用当前 `InputScheme::edges_at(..., &EdgeOptions::PLAIN)` 寻找与声明音节完全一致且覆盖全部键的路径，只接受 `SpellingKind::Exact` 与 exact syllable；DP 状态为 `(byte_offset, syllable_index)`，最多 `(4096+1)×(32+1)` 个，超限拒绝，禁止指数枚举。

首版只接收 `Lexicon::find(canonical_syllables, text)` 命中当前静态/用户词典的完整词。**不新增 OOV 读音库或多词分段推断**；不能核验的生词/整句拒绝，rank 仍可独立成功。这符合设计“没有本地核验能力先拒绝”的边界，但会减少可展示纠错数。

因此可复用真实 `WordId` 和原 `Static/User` 学习来源，无需伪造 User ID，也无需为未知 Owned 文本增加可学习豁免。星光来源记录在临时候选元数据；不改 `TextRef`、旧 `CandidateKind`、`SegmentSource` 或旧 Track A 候选布局。若今后支持 OOV，必须另立可信分词/读音来源设计。

### 2.2 展示、标定与资源

- 默认末尾槽数1，设置可选2；新增项总数 ≤ 槽数，最多1项抢首。原 L1 最多512项，组合展示最多514项；原 rank 排列上限512保持。
- 去重键为 `(text, original_key_span, canonical_syllables, resolved_word_identity)`；匹配 L1 时复用其 stable ID，保留纠错 provenance。不同跨度或读音不得仅按同文本合并。通过门槛后的确定性次序为：本地标定分降序、编辑数升序、Provider建议分降序、文本UTF-8字节序、规范音节序；不以到达顺序决定首选。
- 本地证据门通过才具备末尾展示资格。Provider 的 `confidence_bps` 仅为0–10000范围内的建议，不直接授予首位资格。
- `CalibrationProfile` 按 provider/model revision、prompt revision、schema、编辑类型和键长区间绑定。键长区间固定为4–7、8–15、16–4096；provider/model/prompt revision必须为明确值，禁止通配；其值为独立留出集precision的95% Wilson下界（z=1.96，向下取整成 bps）。抢首阈值9900；缺少有效 profile 一律 tail-only。最少200条原创开发例与每个拟启用分桶至少400条独立留出例；Top1 不低于同例 L1 baseline、越界/自由生成接受数0，才允许激活该桶。质量证据不匹配当前版本即失效。测试 profile 只能通过测试注入，生产不带假标定。
- 当前不采集真实模型结果。Task 10 完成离线标定工具，Task 11 验证端到端功能；生产抢首和真实 Cloud 可用性分别受质量证据与隐私证据阻断，不能以 mock 分支通过代替。

| 预算 | 冻结值 |
|---|---:|
| B debounce / rank deadline / continuation deadline / cohort 总期限 | 100ms / 750ms / 750ms / 1600ms |
| C deadline（沿用） | 30000ms |
| input / result / effect / batch payload | 1MiB / 64KiB / 1MiB / 2MiB |
| batch effects | ≤16 |
| Rust / Swift AI 增量 owned memory | 各 ≤8MiB |
| 单 cohort 物理 operation | rank（含 correction）1次，Continuation 1次，无自动 retry |

所有截止时间取自身与 cohort 期限的较小值；deliver 使用回调当刻独立注入的 now_ms。保留时间倒退、加法溢出、迟到 timer/result 的拒绝语义。Engine snapshot/proposal/注册表、Swift DTO、JSON缓冲、active/prepared/retired 快照一起计入8MiB，不能只统计 registry。最多保留4个版本容器；键入只推进失效戳，不做批量释放，wake/maintenance 清退休容器；容量不足停止新 AI 准备并保留 L1。

### 2.3 统一接口与 wire

下列为新增接口，正文没有声称现有代码已提供。Engine 类型在 `engine::correction` 定义，ai 的 wire DTO 独立定义，由 ffi 做显式 owned 转换，保持 crate 单向依赖。

```rust
// engine::correction：字段构造器不公开，PreparedCorrection/CorrectionToken 不能由宿主伪造。
pub struct KeyboardEdit { pub at: u16, pub from: Option<u8>, pub to: Option<u8> }
pub struct CorrectionProposal {
    pub original_keys: Vec<u8>, pub corrected_keys: Vec<u8>,
    pub text: String, pub syllables: Vec<u16>, pub edits: Vec<KeyboardEdit>,
}
pub struct PreparedCorrection { /* 私有：engine revision/schema/词典 epoch/真实词身份/原跨度 */ }
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct CorrectionToken(u64);
impl Engine {
    pub fn prepare_correction(&self, proposal: &CorrectionProposal)
        -> Result<PreparedCorrection, CorrectionError>;
    pub fn install_corrections(&mut self, prepared: Vec<PreparedCorrection>)
        -> Result<Vec<CorrectionToken>, CorrectionError>;
    pub fn select_correction(&mut self, token: CorrectionToken) -> Frame;
}
```

`CorrectionError` 固定为 `Capacity | Binding | Edit | Schema | Reading | Stale`，不携输入文本。prepare 在非按键阶段完成全部编辑/读音核验；install 只核对版本并登记，select 只消费当前 token 进入原 `select_candidate`/`finish_commit`。生成真实候选时使用核验所得 WordId 与**原始**剩余 key_span，学习读音从词典取得。任何键入/删除/部分选择/reset、schema 或词典 epoch 变化使 token 失效；token checked-add 溢出禁用纠错，不能循环复用。

原 `LX_ABI_VERSION=1`、Track A 头文件与 structs 不改；AI native structs 的 size/version/align 也保持原值。拆开目前 `ai_wire/mod.rs` 同一个 SCHEMA 同时检查 native version 和 payload schema 的逻辑：native version仍1，新 B payload schema为2，旧 payload schema仍1。LE、4-byte padding、UTF-8、长度/尾随字节与 reserved=0 规则沿用。

| 新增 tag | 载荷与用途 |
|---|---|
| event 21 `ConfigChangedV2` | config/capability revision、ai_enabled、mode（Local=0/Cloud=1）、continuation_enabled、tail_slots（1/2）、cloud_policy、consent_revision、cloud_ready |
| event 22 `CandidateChangedV2` | 原 CandidateChangedRecord + Engine 构造的原键串/schema/已选前缀 witness；无上下文或不支持纠错时 witness 可为空 |
| event 23 `OrderInstallV2` | prepared request/publication revision、geometry revision、first_page_count，以及已准备的 L1 order/纠错提案；本地 registry 是真值 |
| effect 16 `RankRequestV2` | 原 rank 请求 + mode/config/capability revision + 可选键入 witness |
| effect 17 `RankPreparedV2` | 已验证完整 L1 顺序 + 纠错提案/证据等级；尚未产生用户 commit |
| effect 18 `RankInstalledV2` | Engine correction token 对应的 stable ID、完整显示条目及安装 receipt |
| effect 19 `ContinuationRequestV2` | 原 Continuation 请求 + 冻结的 mode/config/capability revision；只允许真实 L1 anchor |
| result kind 4 `RankWithCorrections` | optional rank IDs + ≤2纠错提案；仍消费一个 Rank operation，不新建 correction 网络任务 |

旧 event 1–20、effect 1–15、result 1–3 编码不变。新载荷头显式写 schema=2；未知 schema/tag、flag、溢出或错配 native header 全拒绝。旧 Local rank 可使用原 result1，Continuation 可保留原 result2：registry 仍绑定其派发模式与配置。result proof 始终为空，云端不能提供本地 commit proof。

新增函数仅导出到 Track B AI 头：

```rust
pub unsafe extern "C" fn lx_host_select_candidate_v2(
    host: *mut LxHost, event: *const LxAiEvent, out_frame: *mut LxFrame,
) -> LxStatus;
```

该入口仅接受 kind24、schema2 的本地选择记录 `(display_revision:u64, geometry_revision:u64, stable_id:u64)`；同时校验 event.identity 的完整当前身份。stable ID 在 ffi host 内解析成 L1 base index 或 CorrectionToken。选择仍返回原 `LxFrame`，借用有效期与重入/销毁保护沿用；失败零写入、零学习。不得把新的 display index 传给原 `Select(u32)` 猜选。数字、Space、鼠标、AX 最终使用同一入口；无 AI 展示时保留原选择路径。

### 2.4 2026-10-15 修订：Task3 wire 冻结补充

- `RankWithCorrections.rank_ids=None` 使用该请求冻结的完整 L1 原顺序；`Some(ids)` 必须为该快照完整排列，空数组不冒充 None。进入 `merge_display_order` 前归一化。wire kind4 始终映射逻辑 Rank；Failure/Cancelled 的载荷固定为 V2 头后 `error_code:u64`，与 native 值一致，Failure 仅1–5、Cancelled仅6。
- 新增本地冻结的 `ModelIdentity { provider_revision: String, model_revision: String, prompt_revision: String }`；各值非空、无NUL、UTF-8 ≤128 bytes。`ConfigChangedV2`、两个 V2 request 与派发 registry 保存 `Option<ModelIdentity>`，变更属于 capability/config 失效边界；字段由本地提供方能力注册配置，不由网络结果回显覆盖。无法确定版本时为 None，仍可 tail-only，禁止标定抢首。不得为满足标定伪造明确版本。
- `RankInstalledV2` 显式携 `display_revision:u64`、`geometry_revision:u64` 与 receipt、完整显示条目。display_revision 等于本次 receipt.publication_revision（同一 checked 版本，不另起不一致计数器）；geometry_revision 回显已核对的安装几何版本。二者与 stable-ID→可信目标映射原子发布。新纠错 stable ID 来自本地 checked 唯一分配，不直接复用 token 数值，不能碰撞任何 L1 ID；去重命中 L1 则复用该 L1 ID/单一 L1 选择目标，保留纠错 provenance。
- 新 DTO 的 bool、枚举、编辑 offset、音节、编辑单字节均编码为 LE u32，再检查对应窄类型范围；新 optional 以 u32 的0/1表示，None无值。旧嵌套记录保持原布局，包括旧 u8 optional。所有具名 offset、最小长度与 padding 在 Task3 补充合同及黄金字节冻结。
- codec 只拒绝结构破坏：截断、非法UTF-8/padding、未知tag、非0/1 presence、超限counts、窄类型溢出/算术溢出和尾随字节整包拒绝；完整结构后的编辑重放、读音、词典命中、置信度范围或标定资格失败仅移除对应纠错，不抛弃合法 rank。校准缺证据只取消抢首资格，不取消已通过本地证据门的 tail 候选。rank512/proposals2/display514分别限流。

## 3. 文件职责

| 边界 | 主要文件 |
|---|---|
| Engine 核验/注册 | 新 `core/crates/engine/src/correction.rs`；现有 `engine.rs`、`lib.rs`、`constants.rs`、`commit.rs`、`learning.rs` |
| ai 领域/合并 | 新 `core/crates/ai/src/keyboard_correction.rs`；现有 `track_bc.rs`、`types.rs`、`constants.rs`、`runtime/track_bc.rs`、`runtime/track_bc_deliver.rs` |
| ffi 与 codec | 新 `core/crates/ffi/src/ai_wire/correction.rs`；现有 `ai_wire/{mod,event,result,effect,records,write_records}.rs`、`ai_abi.rs`、`ai_host.rs`、host选择层、`lib.rs`、`cbindgen-ai.toml`（必要时在 `cbindgen.toml` 增加对新导出的exclude，Track A生成输出仍必须逐字节不变） |
| Swift 契约 | 新 `apple/macos/Sources/AIHostBridge/CloudL2Contract.swift`；现有 `AIHostBridge.swift`、`RustAIHostBridge.swift`、Swift wire codec、RustHostBridgeFFI 选择桥 |
| 设置 | 新 `apple/macos/Sources/HostSupport/L2SettingsStore.swift`；现有 `InputController/PreferencesWindowController.swift`、`TrackBCoordinator.swift`、`InputController.swift` |
| Cloud B | 新 `apple/macos/Sources/CloudAI/CloudL2{Privacy,Transport,ResponseDecoder}.swift`；新 `AIProvider/CloudLanguageModelProvider.swift`、`L2ProviderRouter.swift`；现有 `AIProviderDispatcher.swift`、`AIProviderPrompt.swift` |
| 显示 | 新 `apple/macos/Sources/CandidatePanelController/CorrectionAccent.swift`；现有 `CandidateLayout.swift`、`CandidatePanelController.swift`、`HostSupport/CandidateSelectionPayload.swift` 与导航协调器 |

现有大文件只添加入口或分派，新增验证/解析代码进新文件，遵守每文件上限800行、函数50行内。测试文件在各任务明确列出；Swift 新文件归现有 SPM target，不新建 UI 框架。

## 4. 任务

Swift测试统一使用现有XCTest；下列反引号内为行为名，实现方法名加 `test` 并大写首字母，例如 `func testStaleMouseUpCannotSelectReplacement()`；每个测试文件使用与文件同名的XCTestCase，过滤按suite名并核对执行数>0。Rust测试行为名转snake_case。所有新增错误断言比较错误类别，不匹配敏感正文。

### Task 1: 本地重放键入编辑并核验读音

**Files:** Create `core/crates/engine/src/correction.rs`、`core/crates/engine/tests/keyboard_correction.rs`；Modify `core/crates/engine/src/{engine,lib,constants,testkit}.rs`。

**Interfaces:** 产出 §2.3 的 `KeyboardEdit`、`CorrectionProposal`、`PreparedCorrection`、`CorrectionError` 与 `Engine::prepare_correction`。测试用 testkit 新增 `correction_engine(scheme: &str) -> Engine`，只用自行编写的“你好”等极小词/读音构造词库；不读取下载的 base.lx。

- [x] **Step 1: 写失败测试。** `replayUsesOriginalByteOffsets` 断言对 `nihap` 的最后字节 `p→o` 可还原 `nihao`；`wrongTextReadingIsRejected` 将相同音节与不对应文本配对，断言 `Err(CorrectionError::Reading)`。`xiaoheWrongReadingIsRejected` 用 `nihao` 当小鹤纠正键串，断言拒绝。另断言零编辑、越界、重叠、比例超限、前缀不符、半音节和 OOV 均拒绝。
- [x] **Step 2: 运行并确认 RED。** 从 `core/` 用下文 Cargo wrapper 运行 `cargo test -p engine --test keyboard_correction --features testkit`；预期新增接口缺失导致编译失败，记录首条诊断。
- [x] **Step 3: 实现 prepare。** 按 §2.1 的受限 DP 和 Lexicon 联合查询构造私有 PreparedCorrection；Engine 内推进修订号，冻结 schema/user_words_epoch/remaining keys，不把本地句子上下文发给模型。无时钟、系统调用、新依赖或 AI trait 调用。
- [x] **Step 4: 同命令 GREEN。** 预期所有新断言通过；再运行既有 `cargo test -p engine --test lattice_prop`，证明没有改变 L1 解码。
- [x] **Step 5: 定向提交。** 仅添加上述文件，提交 `feat: validate keyboard correction evidence`。

验收记录：实现 `ae30cd2`；新增测试14、既有 lattice_prop 1、Engine 单元127与专项回归58通过，独立 spec/质量审查通过。完整命令与 RED 首条诊断记于 SDD Task1 报告；未运行真实性能测量。

### Task 2: Engine 登记可信候选并统一提交学习

**Files:** Modify `core/crates/engine/src/{correction,engine,commit,learning,constants,testkit}.rs`；Create `core/crates/engine/tests/correction_selection.rs`、`core/crates/learning/tests/correction_roundtrip.rs`。

**Interfaces:** 消费 Task1 PreparedCorrection；产出 §2.3 `install_corrections`、`select_correction`、opaque CorrectionToken。L1 `select_candidate` 与纠错选择共用现有上屏段构造/`finish_commit`，Learner trait 不变。

- [x] **Step 1: 写失败测试。** `selectedCorrectionLearnsCanonicalReadingOnce` 用 FakeLearner 断言 commit=`你好`，记录的是 `ni,hao`，绝无 `nihap`；重复 token、仅 install、取消与 stale token 均不新增 commit/on_commit。`preservesSelectedPrefix` 断言最终文本等于实际前缀+纠正词。`dictionaryEpochAndCapacityPreserveSingleCommit` 断言词典 epoch 变化后旧 token 拒绝；学习满容量时新有效选择仍只上屏一次，遵循原学习降级。
- [x] **Step 2: RED。** `cargo test -p engine --test correction_selection --features testkit` 和 `cargo test -p learning --test correction_roundtrip`；预期登记/选择接口缺失。
- [x] **Step 3: 实现登记与消费。** 表最多2项，install 原子校验全部 prepared 的 Engine stamp；若已过期一个也不装。真实词 ID 构造成正常候选，key_span 消费原错键范围，词典提供规范音节。只在真正选择时调用原 on_commit；不新增 Raw 学习许可，不伪造 static/user 来源。所有状态变化使 token 一次性失效，安全输入与学习开关沿宿主/既有 Engine 策略。
- [x] **Step 4: GREEN。** 上述测试以及 `cargo test -p engine --test learning`、`cargo test -p learning --test engine_roundtrip` 通过；检查 TSV 往返只有正确音节/词与真实上下文，无 AI 原始回复。
- [x] **Step 5: 提交。** `feat: commit registered corrections through engine learning`。

验收记录：实现 `1be63ea`；9个选择测试、2个真实 FileLearner TSV 往返测试与 workspace 测试通过，fmt通过；独立 spec/质量审查 Approved。token 耗尽未实测，clippy 仍有既有 navigation_perf 的5条警告；详见 SDD Task2 报告。

### Task 3: 冻结 B v2 DTO、选择入口与双向 wire

**Files:** 按 §3 修改 ai 领域与 ffi codec/AI 头配置；Create `core/crates/ai/src/keyboard_correction.rs`、`core/crates/ffi/src/ai_wire/correction.rs`、`core/crates/ai/tests/keyboard_correction_contract.rs`、`core/crates/ffi/tests/cloud_l2_wire.rs`。

**Interfaces:** 产出 §2.3 的全部 tag 与新增选择入口；领域新增 `L2ProviderMode`、`L2ConfigV2`、`KeyboardWitness`、`KeyboardCorrectionProposal`、`RankWithCorrections`、`DisplayCandidate`、`DisplayOrderV2`。`DisplayCandidate` 的选择目标为 `L1 { base_index:u32 } | Correction { token:u64 }`，来源与文本分开；完整结构和字节顺序写入新 `docs/superpowers/specs/2026-10-15-cloud-l2-wire-contract.md`，作为设计的工程补充。在离线测试第一次运行前冻结其字节顺序与具名offset：所有u32/u64均LE顺序、偏移从payload起计，string/array以u32长度开头并补零至4对齐；V2载荷头为schema:u32=2与record_tag:u32，record_tag必须等于native kind。原records作为嵌套项保持旧布局，不嵌套第二份schema头；optional以u32的0/1前缀表示。将每个field的名称/类型/offset和最小字节数写入补充合同，黄金字节校对不通过不得进入Task4/5。

- [ ] **Step 1: 写失败测试。** 冻结黄金字节：ConfigChangedV2、含2纠错的 rank4、混合显示顺序、kind24选择。对每份逐 byte 截断、错误 schema/native version/padding/UTF-8/reserved、超限 counts、尾随字节均拒绝。`trackAHeaderAndLayoutsRemainIdentical` 比较旧头与 size/align；`unknownDisplayIdentityCannotSelect` 断言零 commit/学习。
- [ ] **Step 2: RED。** `cargo test -p ai --test keyboard_correction_contract`；`cargo test -p ffi --test cloud_l2_wire`，预期新 tags/入口缺失。
- [ ] **Step 3: 实现。** native version与payload schema分离，旧字节输出不变。ffi 转换 Task1/2 对象并只保存 Rust 本地 token；AI 安装只返回无 commit 的新快照，选择入口返回原 LxFrame。追加导出只进 AI 头，不升级 LX_ABI_VERSION，不添加旧 LxCandidate kind/source。wire cap计数先检查再分配，checked arithmetic。
- [ ] **Step 4: GREEN 与头验证。** 运行两组测试、`cargo test -p ffi`；在 `core/` 使用现有 cbindgen 分别生成 Track A/B 头到临时文件，Track A 与仓库版逐字节相同，Track B 只增加预期 tags/函数。不安装缺失 cbindgen，记录阻塞。
- [ ] **Step 5: 提交。** `feat: add cloud l2 wire and trusted selection contract`，包含工程合同和生成的 B 头。

### Task 4: Scheduler 路由、上下文资格与候选发布

**Files:** Modify `core/crates/ai/src/{keyboard_correction,track_bc,types,constants}.rs`、`core/crates/ai/src/runtime/{track_bc,track_bc_deliver}.rs`、`core/crates/ffi/src/ai_host/{mod,install,wake}.rs`；Create `core/crates/ai/tests/cloud_l2_scheduler.rs`。

2026-10-15 修订（任务边界补充）：Task3 冻结 DTO/codec、新选择入口与 Engine 可信目标解析辅助层，并分别验证有效目标/未知目标；它不提前实现 Scheduler 的新请求与发布状态机。Task4 将新状态机、host 观察/安装处理与 Task3 的可信目标层接通，保证发布的 mixed view 与 Engine 登记表原子一致。最终生产路径验证归 Task11；不能将仅有 wire/辅助层通过表述成完整云端选择已接通。

**Interfaces:** 新增 `pub fn merge_display_order(l1: &[Candidate], ranked_ids: &[u64], corrections: &[DisplayCandidate], first_page_count: usize, tail_slots: u8) -> Result<DisplayOrderV2, TrackBCError>`（在 keyboard_correction.rs）；通过新 events/effects 实现 config/capability revision 与 mode routing，registry 保留原完整身份。

- [ ] **Step 1: 写失败测试。** `noOwnContextMeansZeroBRequests`（rank/correction/cont皆0）、`configSwitchDropsPreparedAndInflight`、`lateResultBeforeTimerStillExpires`、`invalidCorrectionKeepsValidPermutation`、`navigationWinsOverAI`。合并测试用 L1 IDs `[1,2,3,4]`、page=4：tail1新项9得到 `[1,2,3,9,4]`；tail2新项8/9得到 `[1,2,8,9,3,4]`；高置信度9得 `[9,1,2,3,4]`。另测短列表、空列表、去重、先rank再插入与L1全集保留。
- [ ] **Step 2: RED。** `cargo test -p ai --test cloud_l2_scheduler`，预期新增状态/合并函数未实现。
- [ ] **Step 3: 实现。** 合格上下文只认已验证自产 commit 或 Engine committed前缀；任一清除边界撤资格。模式不改变 operation quota；correction 属 Rank 的子结果。共同身份/结构错整包拒绝，纠错证据错只丢纠错。ConfigChangedV2 的 enable/mode/槽数/授权/capability 变化撤销在途和prepared/continuation；checked revision溢出关闭AI。L1 revision与display revision分开，install不能自我stale。
- [ ] **Step 4: GREEN。** 同测试及既有 `cargo test -p ai --test track_bc_scheduler`。模拟100/750/1600ms精确边界，Local 不可用不得联网，Cloud 失败不得调用Local；inactive/secure/目标变化时退休表延后释放且总预算不超8MiB。
- [ ] **Step 5: 提交。** `feat: route cloud l2 through versioned scheduler`。

### Task 5: Swift owned DTO、codec 与 Provider 接口

**Files:** Create `apple/macos/Sources/AIHostBridge/CloudL2Contract.swift`、`apple/macos/Sources/HostSupport/L2ProviderMode.swift`、`apple/macos/Tests/AIHostBridgeTests/CloudL2ContractTests.swift`；Modify `apple/macos/Package.swift`、`AIHostBridge.swift`、`RustAIHostBridge.swift` 与现有 Swift codec/RustHostBridgeFFI 选择桥。必要的 source path以Task3工程合同文件地图更新，不改SPM target边界；仅为直接使用该enum的target补已有HostSupport依赖。

**Interfaces:** 在HostSupport唯一地定义 `public enum L2ProviderMode: UInt32, Sendable { case local = 0, cloud = 1 }`，AIHostBridge与设置均引用同一类型；`OwnedRankRequestV2` 包含原 owned rank、mode/config/capability revision、optional owned witness；`OwnedContinuationRequestV2` 同样冻结路由。新增 `L2LanguageModelProvider: Sendable`，方法 `rank(_ request: OwnedRankRequestV2) async -> AIProviderResult`、`continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult`、`cancel(_ stamp: AIRequestStamp) async`。旧 LocalLanguageModelProvider 保留，由本地 adapter 转接；不批量改旧 C/Local 测试签名。

- [ ] **Step 1: 写失败测试。** `rustSwiftGoldenBytesAgree` 对 Task3 黄金 bytes 解码/再编码逐字节一致；`ownedPayloadSurvivesNextFFICall` 证明跨 await 的内容全为 owned。`schemaTwoDoesNotChangeNativeVersion` 和超长/截断反例拒绝；选择返回的 Frame.commit 只能消费一次。
- [ ] **Step 2: RED。** `swift test --package-path apple/macos --filter CloudL2ContractTests`，预期新DTO/codec缺失。
- [ ] **Step 3: 实现。** Swift载荷完全按工程合同，原AIRequestStamp不由网络回显覆盖。桥新增 `selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64, geometryRevision: UInt64, stableID: UInt64) throws -> FrameSnapshot`，仅调用新ffi入口；保留旧六字段 stale 检查并叠加新身份。
- [ ] **Step 4: GREEN。** 新测试及 `--filter AIHostBridgeTests`、`--filter FFIBridgeTests`；按现有 Package.swift 约定先构建ffi静态库再链接，不能用旧产物假通过。
- [ ] **Step 5: 提交。** `feat: bridge owned cloud l2 contracts to swift`。

### Task 6: 模式、槽数、授权设置与持久化

**Files:** Create `apple/macos/Sources/HostSupport/L2SettingsStore.swift`、`apple/macos/Tests/HostSupportTests/L2SettingsStoreTests.swift`；Modify `apple/macos/Sources/InputController/{PreferencesWindowController,TrackBCoordinator,InputController}.swift`；Create `apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift`。

**Interfaces:** `L2Settings` 字段 `schemaVersion:Int=1, aiEnabled:Bool, mode:L2ProviderMode, continuationEnabled:Bool, tailSlots:Int`；HostSupport只依赖自身的共享mode enum，持久化为raw值0/1，不反向依赖AIHostBridge。`@MainActor L2SettingsStore.load() -> L2Settings`、`save(_ value: L2Settings) throws`；整份plist位于现有宿主配置目录的 `l2-settings.plist`，atomic replace，失败保留旧文件/运行配置。key：`schema_version, ai_enabled, provider_mode, continuation_enabled, correction_tail_slots`。

授权单独保存 `origin, policy_revision, field_scope, granted`，不保存正文/凭据；写盘失败不授予本次会话上传权限。新安装 aiEnabled=false、mode=cloud、tailSlots=1，沿用旧默认关闭AI的行为。迁移缺mode取cloud；已存在localEnabled仅迁成aiEnabled，false仍false，continuationEnabled保留；任何旧本地同意都不生成Cloud consent。

- [ ] **Step 1: 写失败测试。** `migrationAndFailedSaveStayDisabled` 断言旧关闭、未知schema/损坏文件、缺授权均不会请求Cloud；故障注入save抛错时UI保留旧值/提示失败，重启恢复旧值。切换模式/槽数只发一次ConfigChangedV2，revision递增并撤旧请求，不重新启用已关闭能力。
- [ ] **Step 2: RED。** `swift test --package-path apple/macos --filter L2SettingsStoreTests` 与 `--filter L2ConfigIntegrationTests`。
- [ ] **Step 3: 实现。** 现有设置页加入 Local/Cloud、末尾1/2槽、已有AI/Continuation开关、当前不可用原因。首次Cloud授权展示origin、将发出的脱敏键入/候选/有界前文与用途；拒绝/撤回保持L1。origin或字段范围改变使授权失效，不借C的一次许可。云配置按钮沿现有偏好入口，候选窗无逐键弹窗。
- [ ] **Step 4: GREEN。** 新测试通过；ConfigChanged后Rust snapshot读回mode/槽数/开关一致，context/candidate/capability revisions不能恒0/1充数。
- [ ] **Step 5: 提交。** `feat: persist l2 mode and consent settings`。

### Task 7: Cloud B 隐私、短期凭据与有界传输

**Files:** Create `apple/macos/Sources/CloudAI/CloudL2Privacy.swift`、`CloudL2Transport.swift`、`CloudL2ResponseDecoder.swift`；Create `apple/macos/Tests/CloudAISafetyTests/CloudL2SafetyTests.swift`、`apple/macos/Tests/CloudAITests/CloudL2TransportTests.swift`；原 `CloudAI.swift` 仅提取可复用接口，不改变 C 权限。

**Interfaces:** `CloudL2CredentialProvider: Sendable` 提供 `sessionToken() async throws -> CloudL2SessionToken`（只在Swift；token最大有效期300秒、不含用户主键）；`CloudL2Transport.send(_ body: CloudL2HTTPBody, stamp: AIRequestStamp) async throws -> Data`。`@MainActor CloudL2SendGate.resume(_ task: URLSessionDataTask, stamp: AIRequestStamp, consentRevision: UInt64) -> Bool` 在同一同步段执行最终校验和resume。

正式凭据来源与服务端无日志证据由外部交付：本任务只实现注入协议、测试token与**默认拒绝**的production实现。Keychain长期API key不当作session token，不直接用于B发送。真实token exchange/服务器改造不在本计划偷做；缺证据时production即使配置好cloud也不resume。approval必须绑定origin/策略与证据记录，不能仅暴露一个可任意勾选的“隐私已通过”开关。

- [ ] **Step 1: 写失败测试。** URLProtocol 全量拦截：secure/无授权/过期token/缺服务端证据/非法origin/redirect/脱敏变化破坏绑定 → resume计数0；`gateAndResumeHaveNoSuspension` 在最后门检查时改变session，断言不发。`secureAfterResumeDropsLateReply` 验证请求cancel但物理回调仍到时不发布/不学习。检测请求body/日志无token、identity、原始上下文；Authorization只为短期token。
- [ ] **Step 2: RED。** `swift test --package-path apple/macos --filter CloudL2SafetyTests`、`--filter CloudL2TransportTests`；预期新传输/门缺失。
- [ ] **Step 3: 实现隐私与传输。** 请求正文只含operation/schema、脱敏后的有界键入/候选文本/上下文，候选用0基临时序号，不发送本地stable ID或生命周期token。复用现有脱敏规则；首版任一必需输入被脱敏改写即跳过请求，禁止证明链与网络内容不一致。ephemeral session，无cookie/cache/持久化，无redirect；在data delegate累计到64KiB上限即cancel，禁止先收无限body再校验。最终安全输入、目标/activation/generation/config、授权revision、endpoint、凭据与服务证明在MainActor同步门中再次核对后resume，无await窗口。
- [ ] **Step 4: 实现严格有界解析并GREEN。** JSON深度≤8、UTF-8合法、未知/重复字段、非法数字、尾随内容、超限项拒绝；有界词法检查后才用JSONDecoder，不引新JSON库。rank必须为完整临时序号排列并映射回冻结registry IDs；纠错结构可解析但证据不成立时仅拒绝纠错。HTTP错误/超时/取消直接失败，无重试。上述测试和既有 `--filter CloudAISafetyTests`、`--filter CloudAITests` 通过，stub未命中的出网一律令测试失败。
- [ ] **Step 5: 提交。** `feat: gate cloud l2 transport with bounded privacy checks`。

### Task 8: Cloud/Local Provider 路由与协调器贯通

**Files:** Create `apple/macos/Sources/AIProvider/{CloudLanguageModelProvider,L2ProviderRouter}.swift`、`apple/macos/Tests/AIProviderTests/CloudLanguageModelProviderTests.swift`；Modify `AIProviderDispatcher.swift`、`AIProviderPrompt.swift`、`apple/macos/Sources/InputController/TrackBCoordinator.swift` 与生产bootstrap注入点；Create `apple/macos/Tests/TrackBTests/CloudL2RoutingTests.swift`。

**Interfaces:** CloudLanguageModelProvider 与 L2ProviderRouter 实现 Task5 协议；router 依据请求冻结的mode派发，cancel按request stamp找到原Provider，不能读取“当前模式”去取消另一个Provider。本地adapter保留原 FM rank/continueText/LocalModelSlot，correction capability=false。

- [ ] **Step 1: 写失败测试。** `cloudModeNeverCallsLocalFallback`、`localModeNeverCreatesNetworkTask`、`modeSwitchCancelsOriginalProvider`、`rankAndContinuationShareCohortQuota`。在Provider暂停时断言已返回L1，首词所有B调用计数0；有自产前文后100ms触发rank一次，750ms过期后旧结果不可发布，1600ms cohort不能延长。
- [ ] **Step 2: RED。** `swift test --package-path apple/macos --filter CloudLanguageModelProviderTests`、`--filter CloudL2RoutingTests`。
- [ ] **Step 3: 实现。** Cloud rank一次返回排序+纠错，Continuation独立operation。Prompt只陈述受键入约束的任务和严格JSON，不把模型置信度当本地校验证据。Dispatcher改依赖L2LanguageModelProvider，保留handle revoke与物理完成纪律；不在Swift创建debounce/retry/另一套stale决策。连接ConfigChangedV2、真实context/candidate revisions、动态provider capability；C bootstrap继续原权限。
- [ ] **Step 4: GREEN。** 新测试及既有 `--filter AIProviderTests`、`--filter TrackBTests`、`--filter TrackCTests`。取消的Local仍等物理返回释放slot；Cloud终止不会释放或占用LocalModelSlot。
- [ ] **Step 5: 提交。** `feat: connect cloud and local l2 provider routing`。

### Task 9: 原子显示、末尾槽、星光与统一选择

**Files:** Create `apple/macos/Sources/CandidatePanelController/CorrectionAccent.swift`、`apple/macos/Tests/PanelGeometryTests/CorrectionAccentTests.swift`、`apple/macos/Tests/NavigationTests/CorrectionSelectionTests.swift`；Modify §3显示文件、现有导航协调器、`TrackBCoordinator.swift`。

**Interfaces:** CandidateSelectionPayload 与 VisibleCandidateSnapshot 新增displayRevision和stableID绑定，旧init默认值仅用于无AI的旧路径；AI激活时必须非空且匹配。`CorrectionAccent` 用原生vector path绘制；文字、编号与辅助描述分开。产出一个包含文本/身份/布局/可见集合的 owned publication，按 Task3 OrderInstallV2 → RankInstalledV2 → 原OrderPublished确认。

- [ ] **Step 1: 写失败测试。** `staleMouseUpCannotSelectReplacement`、`numberSpaceMouseAndAXResolveSameIdentity`；断言尾槽替换后被挤L1仍可翻页选择，布局不足不造空槽。`starDoesNotChangeRowHeightOrShrinkHitTarget` 对比原行高/命中rect，AX保留编号与文本并加“AI 纠错候选”，普通rank/Continuation无星光。
- [ ] **Step 2: RED。** `swift test --package-path apple/macos --filter CorrectionSelectionTests`、`--filter CorrectionAccentTests`。
- [ ] **Step 3: 实现发布与布局。** 继续使用现有横排/竖排packer；first_page_count来自真实首页可见项。新项宽度可能改变页容量：在非按键准备阶段最多3轮“Rust合并→Swift测量→回传P”，P稳定才安装/发布；震荡、超限或身份变化时退为合法rank-only快照，不发布文字/映射半成品。不在Swift自行删L1或截断纠错。将新display index解析为stableID，通过新入口选L1/Correction，禁止把索引直接当base index。
- [ ] **Step 4: 实现标识并GREEN。** 单色使用系统强调色，选中态用可对比前景；vector边长为候选字体pointSize×0.9，文字前间距4pt。只在含纠错的快照预留该leading区域，各行一致；编号不增槽、文字内容不改、行高不增、点击区域不缩。normal/selected、深浅色、Retina/非Retina、横竖排均测；测试截图只用原创候选。纠错抢首即hide旧Continuation，不能伪造其base index。新测试及 `--filter NavigationTests`、`--filter PanelGeometryTests` 通过。
- [ ] **Step 5: 提交。** `feat: publish selectable correction candidates with starlight`。

### Task 10: 离线质量固定件与标定工具

**Files:** Create `docs/eval/cloud-l2/case-format.md`、`docs/eval/cloud-l2/quality-cases.jsonl`、`docs/eval/cloud-l2/calibration-policy.md`、`core/tools/cloud-l2-eval/calibrate.py`、`core/tools/cloud-l2-eval/test_calibrate.py`。

**Interfaces:** 质量记录schema含case_id/split、原创来源、scheme/keys/own_context、L1 baseline、允许编辑/正确读音/预期文本、model/prompt revision；responses另存，以case_id关联。函数 `wilson_lower(successes: int, total: int) -> float`、`evaluate(cases: list[dict], responses: list[dict]) -> dict`；CLI `python3 core/tools/cloud-l2-eval/calibrate.py --cases <file> --responses <file> --out <file>`，只读已录制文件，没有网络/模型调用或密钥参数。

- [ ] **Step 1: 写失败测试。** 固定 `assert int(wilson_lower(400, 400) * 10000) == 9904`；399条桶、版本混用、case重复、缺responses均不能激活。400条全成功仍要通过Top1 baseline/越界数门；测试数据只为算法数值固定件，不作为模型质量证据。
- [ ] **Step 2: RED。** `python3 -m unittest discover -s core/tools/cloud-l2-eval -p test_calibrate.py`，预期导入的函数未实现。
- [ ] **Step 3: 实现工具与原创例。** 创建200条开发例与至少400条留出例，覆盖无错/错键/漏键/多键/双拼/自由联想/同音润色/PII/边界，split在首次测量前冻结；每个拟启用分桶仍须独立满足400条。禁止用留出集调prompt。缺真实responses输出“未标定，禁用抢首”，不能填mock质量分；输出profile只绑定明确版本，生产需要复核后显式纳入，不能在运行时信任任意文件。
- [ ] **Step 4: GREEN。** 相同unittest命令通过，输出样例的precision/Wilson/Top1分开记账；缺响应走确定的未标定结果，不伪造准确率。
- [ ] **Step 5: 提交。** `test: add offline cloud l2 calibration gates`。

### Task 11: 离线端到端与性能收口

**Files:** Create `apple/macos/Tests/TrackBTests/CloudL2EndToEndTests.swift`、`core/crates/ffi/tests/cloud_l2_end_to_end.rs`；Modify 既有导航性能测试与工程合同的验收记录。

**Interfaces:** 消费Task1–10；测试使用生产同一路径的mock transport与可暂停provider，输出按设计§9逐条对应的实际验收表，质量/服务证据缺项与离线功能结果分列。

- [ ] **Step 1: 写失败集成测试。** 同一用例先暂停Provider，证明L1已显示且数字/Space/鼠标可提交一次；另一分支在下一键前交付合法AI结果，证明显示/选择/正确读音学习一致。矩阵覆盖下一键、删除、导航、commit、deactivate、reset、secure、模式/槽数/授权变动、旧geometry、重复callback、超时先于timer。每个拒绝分支都断言零旧发布、零额外commit/学习/自动新请求。
- [ ] **Step 2: RED。** `cargo test -p ffi --test cloud_l2_end_to_end`、`swift test --package-path apple/macos --filter CloudL2EndToEndTests`；预期缺测试支撑或接线缺陷，不能靠假桥绕过真实Rust。
- [ ] **Step 3: 补齐集成。** 测试走真实ffi/Engine/FileLearner临时目录，仅网络与FM为stub。production缺服务端证据时验证0 resume；测试构造的审批/质量profile限于测试注入。所有选择入口最终调用同一Engine提交，只接收实际Frame的commit。
- [ ] **Step 4: GREEN与必要回归。** 执行下文完整离线门；复用既有native导航benchmark，分别采Engine按键p99与host AI增量p99，报告机器/构建参数/样本量。测active+prepared+retired峰值，不把allocator粗估当实测；任一预算超限先修复或停止，不能扩大门槛。生成逐条验收表，质量/服务端证据未具备必须明确标“阻断正式启用”。
- [ ] **Step 5: 提交与分支验收。** `test: verify cloud l2 selection privacy and lifecycle end to end`。独立reviewer核对全分支diff、协议黄金bytes、未覆盖边界；主Agent验收后等待用户对安装/合并的授权，再按项目规则处理。当前阶段到计划交付为止。

## 5. 执行命令与验收解释

所有Cargo命令（包括fmt）从worktree的 `core/` 执行，并套现有 `/tmp/lingxi-cargo-dual-wrap.sh`：它先锁 `/tmp/lingxi-cargo.lock`，再进入 `/tmp/lingxi-cargo-guard.sh` 的build锁与 `(free+inactive+speculative)×page_size ≥4GiB` 门。该wrapper是当前环境临时设施，执行前核对文件与锁顺序；缺失时按core规则恢复等价guard，不能直接裸跑。资源门超时记为环境阻塞，不能记录成测试失败或自动并发重试。

```bash
# cwd: <worktree>/core；每条串行
/tmp/lingxi-cargo-dual-wrap.sh cargo fmt --all --check
/tmp/lingxi-cargo-dual-wrap.sh cargo check -p engine -p learning -p ai -p ffi
/tmp/lingxi-cargo-dual-wrap.sh cargo clippy -p engine -p learning -p ai -p ffi --all-targets --all-features -- -D warnings
/tmp/lingxi-cargo-dual-wrap.sh cargo test --workspace
/tmp/lingxi-cargo-dual-wrap.sh cargo llvm-cov --workspace --fail-under-lines 80
```

执行各Task的Cargo命令时也必须使用相同前缀。新增 `.lx` 固定件只在临时目录生成，不入库。头文件生成使用现有两个cbindgen config，先生成临时输出再比较；AI头和Swift导入对应同一构建，不能更新Track A布局。

Swift从worktree根串行执行：

```bash
swift test --package-path apple/macos --filter CloudL2
swift test --package-path apple/macos --filter AIHostBridgeTests
swift test --package-path apple/macos --filter TrackBTests
swift test --package-path apple/macos --filter TrackCTests
swift test --package-path apple/macos --filter NavigationTests
swift test --package-path apple/macos --filter PanelGeometryTests
swift test --package-path apple/macos --filter CloudAISafetyTests
```

如现有Package.swift要求Rust静态库路径，先按其既有方式构建并显式指向本worktree产物；每份报告记录命令/cwd/退出码，检查测试数>0。已有失败先复现基线，不混入本任务修复；本任务引入的失败必须解决。以上不启动native quality runner、真实FM或云请求，不安装输入法。

验收分层：

| 状态 | 可以证明 | 不可据此宣称 |
|---|---|---|
| Task1–11离线通过 | 排序/纠错/设置/选择学习/失效/隐私拒绝控制流与资源测量 | 模型准确率、真实网络延迟、服务端无日志 |
| 质量profile通过 | 对绑定版本/分桶可激活抢首 | 所有输入都正确、未来模型版本自动通过 |
| 短token与服务端证据齐备且授权后 | 可进入单独获准的真实Cloud测量 | 自动获准安装、合并或发布 |

服务端证据或真实模型授权缺失时，继续完成可验证的离线任务；到相应外部验收门停下，附证据缺项和下一输入，不擅自以cloud、mock或改成Local绕过。

## 6. 计划自审与交付边界

覆盖映射：设计§1–2→Task4/8/9/11；§3→Task4/6/7；§4→Task1/3/7；§5→Task4/9/10；§6→Task2/3/5/9/11；§7→Task7/8/11；§8–9→依赖图与验收表；§10参考机制→Task4/9，代码/数据不迁入。

首版明确未做：OOV独立读音库、多词纠错分段、部分跨度纠错、错键映射学习、纠错项Continuation anchor、云端服务/token exchange实现。既有L1首帧、C权限与端侧FM功能需要回归，不与本计划混做新的FM质量优化。

本计划的任务勾选保持未完成，直到对应代码/实际验证存在。计划审阅通过后按既定subagent方法逐任务执行，接口变更先修正文档再改代码；改变已确认产品行为时回到设计确认。
