# Windows TSF 本地 L2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 仅在有字段级非敏感证明的真实外部 TSF 宿主提供默认关闭的离线 L2.A/L2.B；不具备证明时保持纯 L1。

**Architecture:** 先分别证明 `.lx` 模型质量与真实 TSF 字段契约，才接入开关和运行时。共享代码只负责只读评分、校验及 AI 调度；Windows TIP 负责字段证明、撤权、候选视图和最终编辑。依赖 [系统 L1 计划](2026-11-25-windows-tsf-candidate-l1.md) 的视图/点击接口，不依赖工作台 L2 布局。

**Tech Stack:** Rust `engine`/`lm`/`ai`、Windows TSF/COM、NSH Windows 设置、既有独立分发 `.lx`。

**Spec:** [`2026-11-25-windows-tsf-candidate-layout-local-l2-design.md`](../specs/2026-11-25-windows-tsf-candidate-layout-local-l2-design.md)、[键盘 v2.0 §2/§9–11](2026-10-20-keyboard-input-v2-spec.md)。

## Global Constraints

- 默认关闭，需系统专用同意 + `ai_master_enabled` + L2 已启用 + `provider=local` + 受验证模型及当前字段证明。无 URL/密钥进入 TIP；无 ORT/新模型包、loopback HTTP、网络、学习、历史、宿主文本或选区字符串读取。
- 最多 64 字符、当前字段本会话真实 L1 上屏自产上下文；敏感检测/决策缺失即拒绝。不为排障记录内容；共享资源保留独立分发；未知、敏感、`IS_DEFAULT`、非合作宿主不派发。系统 L1 始终独立；不以 Workbench 权限授权 TIP。
- 单路复用 `AiRuntime`/Scheduler 的 Track B debounce 与取消，不每键建任务；完成检查/应用 P95 ≤ 2 ms、本地推理 P95 尽量 ≤ 30 ms，记录实机 P50/P95/P99。受保护 UI 线程不等待 worker 或配置 IO。
- 签名信任、安装另需针对产物的授权；不改默认输入法、推送或发布。各任务提交前 `git diff --check`、精确暂存文件。

## Review Focus

- 普通 `IS_TEXT`、伪造/搬移声明、重用旧 context：没有正确的身份绑定就不派发（任务 2）。
- 设置保存失败/运行时跨进程关闭：即使旧快照仍为 enabled，也不能派发或提交（任务 3、4）。
- 正向模型样例之外：多义、罕见词、原首选正确、重复和缺字词证据均须有负例（任务 1）。
- L1 画面不动而 L2 晚到、焦点或 DPI 已变：保持原选择，过期 token 不可用（任务 4）。
- 测试宿主的真上屏不代表未标注应用生产可用：对外可用范围只列实际证明过的契约（任务 2、5）。

---

### Task 1: 用现行 `.lx` 建立两条独立质量门

**Files:** `core/crates/engine/src/{base,scorer,lib}.rs`、`core/crates/ai/src/lib.rs`，新增 `core/crates/engine/src/local_l2.rs`、`core/crates/ai/src/local_lx_l2.rs` 与 `core/crates/ai/tests/windows_lx_l2_quality.rs`；报告 `docs/superpowers/verification/2026-11-25-windows-tsf-lx-quality.md`。参考 `core/crates/ffi/src/host/{l2,local_context_score}.rs` 的有限预览、严格读音证明和发布门，不引入整个 FFI host。

**Interfaces:** `engine::local_l2::score_lx_l2(base: &Base, candidates: &[Candidate], l1_first_row_len: usize, own_context: &str) -> Option<Vec<LxCandidateEvidence>>`，在 worker 处理中最多 12 个不可变候选，输出读音/词 ID、上下文与对照分数等中立证据；`ai::local_lx_l2::qualify_lx_l2(evidence: &[LxScoredCandidate], stamp: &L2RequestStamp, policy: &LxL2Policy) -> Option<L2Result>` 使用 `ai` 自有只读证据类型，由 Windows 适配器从 engine 中立输出转换，不新增 `engine`↔`ai` 生产依赖。补充和置换分别输出。需要从 FFI 复用的确定性纯验证抽到 `ai`/`engine`，严谨度不降；不新增公网 ABI。结果必须经过 `L2Result::validate_against` 以及共享的候选/置换 gate，不自行签发注册或 accept token。

- [ ] 写 `lx_scores_require_real_context_gain_and_strict_reading_proof`：证据缺失/弱/并列、前后缀不符、非有限数、非当前模型身份、重复首行及弱意图不产出补充或置换；另测首行外已证实词的合法补充与非首项稳定提升。小型合成 fixture 仅测机制，不计产品质量。
- [ ] `cargo test --manifest-path Cargo.toml --locked -p ai --test windows_lx_l2_quality`，新门未实现时回归不通过。
- [ ] 只读访问已验证的 `.lx`，比较真实前词上下文与无上下文，并与完整截定窗口竞争者比较。首行外仅允许同编码、严格读音/组合跨度证明且有上下文增益的合法补充；不把第二页冒充 AI。置换沿用 `local_context_winner` 的证据原则及 `l2_promotion::evaluate` 的候选、风险、审计门，新增模型专属身份和阈值，不复用 macOS ORT 的校准或把 `.lx` 冒充已核定 clue。L1 引擎查询、词序与资源装载输出保持不变。
- [ ] 在仓外当前签验资源上量化：先记录 release、SHA-256、许可、策略、分组与分母；用按来源隔离的开发/校准/冻结 final 数据。L2.A：至少一次首行外正确补回且冻结安全/歧义负例零错误补充，报告精确命中/所有显示补充以及空上下文对照。L2.B：冻结 final 净救回 >0、原正确变错为 0、按 source 分组的 paired bootstrap 95% CI 下界 >0，并满足现有共享 promotion gate 对该风险桶的校准预算（包括样本数和 Wilson 上界）；报告 wrong→wrong 和实际变更分母。借用现有校准**评测方法**，不借用参数。冻结后跑一次；`起床→la` 与多义 `参考→shili` 是检查例而非特判。
- [ ] `cargo test --manifest-path Cargo.toml --locked -p engine -p ai -p ffi`，记录测试和冻结质量结果。只有获准的模型/能力可进入运行时；任一不达标，保留系统 L1、报告模型差距并停在对应门，不降阈值、添加个案规则、换模型或把部分成功算完成。提交 `feat: qualify offline lx evidence for Windows TSF L2`（若仅负证据则只提交可复查实验和报告）。

### Task 2: 验证一个外部合作宿主的字段资格

**Files:** `platform-only/windows/tsf/src/{target,target_tests,field,field_tests}.rs`，新增 `platform-only/windows/tsf/src/l2_target.rs` 与 `platform-only/windows/tsf/tests/l2_field_contract.rs`；沿用原 COM 证据工具建立独立合作 fixture，隔离于产品构建。

**Interfaces:** `prove_l2_target(manager: &ITfThreadMgr, context: &ITfContext, cookie: u32, range: &ITfRange, epoch: u64) -> Option<L2FieldProof>`，只在 apartment 持有；`L2FieldProof::same_target(&self, current: &L2FieldProof) -> bool` 对比当前 document/context/view/HWND、控件代际、宿主证据、范围绑定及 epoch。给 worker 的只有不可反推宿主文本的数字会话代际。

- [ ] 写 `l2_rejects_unsafe_scope_and_unbound_or_forged_declaration`：未标注、`IS_DEFAULT`、单独 `IS_TEXT`、混合密码/私密/支付/验证码、读失败、换字段/焦点、伪宿主、另字段移植/旧声明均拒绝；只有当前可写且被验证的合作字段通过。`cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked l2_` 应在新增契约-负例与正例门未实现时失败。
- [ ] 使用合作宿主自有 TSF 文本存储，做可核验的范围级字段声明：当前 edit cookie 下只读一项版本化自定义 TSF 属性及 `GUID_PROP_INPUTSCOPE`，用 context/view/活动 HWND 与同进程受信任宿主身份交叉核对；签名/安装身份须校验到实际运行映像，不能只比 basename、可改路径或属性。字段声明绑定当前控件、范围及代际；不读取宿主字符。身份预验证在按键外，身份不明保持拒绝。
- [ ] 在真实第二进程 TSF fixture 验证声明能、且只有合法字段能跨当前 edit session 得到并再验证；用克隆属性、untrusted host、替换 HWND/context、外部修改及安全字段复现反例。若 TSF 属性或映像绑定实际上不能成立，记录并阻断接入；不加入替代的 HWND 类/`IS_TEXT` allowlist。测试身份不能写进产品 trust list；仅 QA 构建允许显式授权的 fixture 身份，生产只允许另经核验的合作宿主，无候选时明确记录未对第三方开放。
- [ ] 跑 TSF 全量及真实 fixture，确认原 `admits_offline` 正负例不变，L1 不受 L2 证明失败影响。提交 `feat: require verifiable cooperative TSF field proof for local L2`，或提交阻断证据而不开放功能。

### Task 3: 实现设置、无密钥快照及立即撤销

**Files:** `platform-only/windows/offline-settings/src/{lib,tests}.rs`，`platform-only/windows/src/{ai,config,host,offline_settings}.rs`，`platform-only/windows/tsf/src/offline.rs`，`nsh/desktop/{native.ts,src/lib.rs,Preferences.tsx,Preferences.test.tsx}`。

**Interfaces:** 配置字段 `tsfLocalL2Enabled: bool` 缺省 false，显示「系统输入法本地 AI 候选（仅已验证字段）」；新增无敏感数据的 `TsfLocalL2Policy { revision: u64, enabled: bool, replacement_slots: u8 }`（旧版本解为关闭，`replacement_slots` 只接受 1–2）；`try_current_tsf_l2_policy` 为不等待的撤权读取，读不到/冲突返回 `None`。TIP 永不解析 AI 完整配置。

- [ ] 写 `tsf_l2_defaults_off_and_revokes_old_snapshots_before_saving` 与 `tsf_l2_publish_failure_cannot_enable_another_process`：旧版本/损坏、master/l2/provider 不满足、1/2 槽、key/URL 不进快照；模拟两进程持旧缓存、撤权、保存故障与配置重启；断言旧缓存不能重新派发/发布/提交。设置挂载测试验证默认关闭和措辞。
- [ ] 运行 `cargo test --manifest-path platform-only/windows/offline-settings/Cargo.toml --locked`、`cargo test --manifest-path platform-only/windows/Cargo.toml --locked`、`nsh test nsh/desktop/Preferences.test.tsx`；旧行为应在撤权、开关或策略断言失败。
- [ ] 由现有 AI 保存入口完成配置持久化与发布，始终先撤销跨进程许可、取消在途，再保存并按有效 provider/master/L2/独立开关计算策略，全部成功后才发布。使用仅当前用户会话可见的版本化许可，读侧不阻塞；用活的发布者租约为失败兜底，缺发布者/中断/版本不符禁用系统 L2，不能仅凭旧磁盘 enabled 重新打开。跨进程状态使用当前用户、会话隔离的只读策略与短时原子许可，撤销与发布/消费线性化；接收侧获取不到许可即失败，并用撤销通知立即移除 UI 槽、废弃 token。本计划拟让首期系统 L2 依赖桌面设置发布者在线，请在评审时确认此取舍；发布者不参与推理，不接收输入。单独记录每种持久化故障，不能覆盖成普通资源设置的「已生效但未保存」。
- [ ] 重跑上述三组及 `nsh check nsh/desktop`；验证发布开关的 UI 不能使 Workbench permission 隐式转移，测试 shutdown/崩溃亦使 L2 关闭。提交 `feat: publish revocable settings for system local L2`。

### Task 4: 将经过校准的 L2 接到候选视图及写入门

**Files:** `platform-only/windows/tsf/src/{l1,keys,candidate_view,candidate,candidate_layout,candidate_popup,runtime,transaction}.rs`，新增 `platform-only/windows/tsf/src/local_l2.rs`；测试用现有各模块测试与独立 `platform-only/windows/tsf/tests/l2_field_contract.rs`。

**Interfaces:** `LocalL2Session::invalidate(&mut self)`；`LocalL2Session::try_schedule(&mut self, proof: &L2FieldProof, view: &CandidateView, policy: TsfLocalL2Policy)`；完成/提交沿用携带 generation 和一次性 accept token 的共享契约，视图动作使用 `CandidateChoice::L1(usize)` 或 `CandidateChoice::L2(L2AcceptToken)`，`CandidateHit` 外层仍校验 `view_id`。worker 只接收有界候选快照、只读模型引用、自产上下文、stamp 和 deadline；不持任何 COM，任务 1 的度量评分不放在按键线程。

- [ ] 写 `local_l2_never_moves_l1_or_accepts_stale_results`：对 0/1/2 项、独立行、超宽、扩展、竖排、无模型、旧结果、焦点、外部编辑、撤权、DPI、翻页、选择冻结测无副作用；补充不重编号 L1。再写 `local_l2_promotion_retains_old_first_and_accepts_once`：保留原首项、同词移动不复制、过宽 veto、Space/点击严格命中当前可见选择、旧 token 或同 token 第二次不写入、替换后不把 AI 上屏加入自产 L1 上文。加入 `l2_context_only_tracks_owned_accepted_l1` 覆盖原码、粘贴、敏感、切换范围和 64 字符边界。
- [ ] `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked`；先在新交互/状态回归复现旧代码无 L2 或不拒绝旧状态。
- [ ] 用任务 2、3 的实时证明建立 bounded own-context，在 `AiRuntime` 的 Track B 调度入口复用 debounce/freeze/cancel，单 worker、最多当前一条待处理请求；旧任务被替换、超期丢弃。L1 先发布；派发、apply、消费前均重验配置、目标、epoch、generation、view ID、模型版本、deadline、冻结与敏感状态；外部编辑通过 TSF 通知失效，不能读取宿主周边。通知经 apartment 队列返回，COM edit session 由现有口申请；撤权清空暂存并让旧结果失效，不下探已取消结果。
- [ ] 用纯 L1 几何确定首行去重，只追加星标 slots；收起可扩至工作区，余项/竖排/展开走独立行，屏幕空间不足可少显示，不减 L1。L2.B 稳定提升，L1 首选和其他项均保留；只有可呈现且未冻结才替换视图。Tab/方向键可到可见补充，Space/点击走一次性 token，数字只选 L1；一致发布 COM 选择与分页，表达不了 L2 的路径只发布 L1。任何写入仍限制在当前自有组合且调用同一写入闸门。
- [ ] 跑 TSF 全量、`cargo fmt --manifest-path platform-only/windows/tsf/Cargo.toml -- --check` 和 `cargo tree --manifest-path platform-only/windows/tsf/Cargo.toml --locked -e normal`，确认不引入桌面/provider transport/HTTP 或学习入口；提交 `feat: show and accept qualified offline L2 in Windows TSF`。

### Task 5: 安装后验收系统 L2 正负路径

**Files:** `platform-only/windows/README.md`，`docs/superpowers/verification/2026-11-25-windows-tsf-local-l2.md`。

- [ ] 用 L1 计划签名 QA 流程从最终 checkout 生成私有构建和收据，核对 signer/内嵌 DLL/registrar 哈希；待获当前用户临时信任和同范围安装授权后才装。确认新进程实际加载新 DLL。
- [ ] 外部已认证 TSF fixture 用真实已验证 `.lx`（不用 mock）输入并提交至少一次补充和一次置换，比较开关前后、原首项可达、星标、溢出、数字/键盘/点击/读屏、空/慢模型及失效。Notepad/Edge、未标注敏感/显式敏感 fixture、错误权限与发布者离线均需证明无派发、无网络、无文本记录/学习、L1 可用（敏感目标遵守原直通拓扑）。复测 rapid typing 与切焦点、撤权及过期写入拒绝。
- [ ] 记录 P50/P95/P99（按键、首次 L1、评分、校验/应用，含采集办法及采样数）、支持矩阵与缺口；实测能力只属于有证明的宿主，不给生产测试身份颁发通用资格。确认授权清理、默认未改、没有正式发布；提交 `docs: verify offline TSF L2 in a cooperating Windows host`。未获授权或质量/安全正路径不通过时保留相应任务未完成，不报告功能已验收。
