# 2026-10-12 Track B/C Task 4 范围例外（Lead 裁决，未询问用户，记为假设）

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 本历史裁决保留供审计；其中旧 Track B/C 的候选/Continuation 产品语义已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` §16 覆盖，当前接口以新 spec 为准。仅不冲突的文件拆分、ABI 稳定性和测试范围约束继续有效。


背景：`core/crates/ffi/src/host.rs` 在 T4 前已 1545 行（生产约 915 行 + `#[cfg(test)] mod tests`），超过 core/CLAUDE.md 800 行上限，为既有基线。plan Task 4 要求修改 host.rs 并新建 `ai_host.rs`。

裁决：
1. `ffi::ai_host` 可实现为目录模块 `core/crates/ffi/src/ai_host/`（mod.rs + 按职责子文件：export 实现、wake/snapshot 构建、install/publication、continuation accept），模块路径不变，每文件 ≤800 行。
2. host.rs 只做最小接入：在 `LxHostInner` 增加 AI 状态字段、在每个同 handle 入口开始处使 AI borrowed batch 失效、在既有入口中调用 ai_host 的钩子、对 ai_host 暴露 `pub(crate)`/`pub(super)` 访问。新增逻辑放 ai_host；host.rs 净增量目标 ≤120 行，不重构既有代码。
3. 测试可拆为 `core/crates/ffi/tests/ai_host.rs` 加一个共享 helper `core/crates/ffi/tests/ai_host_support/mod.rs`（如需要）。
4. 旧 Track A ABI、旧 header、`lingxi_track_b_ai.h` 结构不变；若 cbindgen 重新生成 b_ai header 产生差异，仅允许文档注释差异并须报告。
5. T3 复核 M3（effect 1MiB 纯总长门禁）在 T4 batch 聚合测试中补齐。
若用户否决，可调整。

## 补充：4b wake snapshot（Lead 假设，未问用户）

- 允许在 `core/crates/ai/src/runtime/track_bc.rs` 新增一个只读查询 `AiRuntime::track_bc_awaiting_snapshot(&self) -> Option<TrackBCIdentity>`（cohort 已 debounce wake、尚未 started 时返回 cohort identity）。理由：ffi 只在 runtime 确认 wake 有效时才构造完整 snapshot，避免对 stale Timer 也做 O(N) 物化；不改状态机语义。
- ffi 自持 `candidate_revision`（初值 1，每次 `invalidate_candidates` 加一，checked）与 stable ID 分配器（初值 1，单调不复用）；`stable_id → base_index` 映射保存在 `AiHostState`，供 4c install 使用。
- `phonetic` = owned preedit 中全部非 `Committed` 段文本按序拼接（规范化按键字节）；`phonetic_len`/`key_span` 同单位。
- L1 anchor 取 base_index 0 的候选，仅当其 `key_span == phonetic.len()`（full-span）；`expected_preedit` = 全部 preedit 段显示文本拼接；`marked_range` = `{location: 0, length: expected_preedit 的 UTF-16 长度}`，即相对当前 marked text 的范围，由 Swift 换算文档坐标。
- 容量检查在构建 Some 之前：count > 512、任一 text > 1024 bytes、phonetic > 4096 bytes、估算 encoded/owned 超 `TRACK_BC_INPUT_BYTES`/`TRACK_BC_OWNED_BYTES` 任一成立 → `snapshot=None`，只为合法 anchor 分配 ID。

## 补充：4b 修订（2026-10-13，用户裁决）

接手审查发现上节实现与原假设有偏差，经用户裁决（选项 A）修订如下；上节与本节冲突处以本节为准。

- **candidate_revision 归 host 所有（用户确认）**：ffi 自持计数，初值 1，每次 `invalidate_candidates` checked 加一；checked 溢出后计数置为「耗尽」，此后注入 0，使 Rank/Continuation 的 `validate_request` 拒绝、只禁 AI 不影响 L1（契约 §9「checked 加法溢出禁用该 AI 请求而不影响 L1」）。
- **注入点**：只在会新建 cohort 的输入摄取事件 `KeyInput` / `Delete` 上注入。Swift 在这两类事件的 identity 中必须把 `candidate_revision` 填 0，非 0 一律 `InvalidArgument`（不静默覆盖 Swift 的值）；其余事件（Timer、OrderInstall、OrderPublished 等）必须回显 effect 中的 retained identity，不注入。`composition_revision`、`publication_revision` 仍由 Swift 维护；`frame_generation` 仍由 Swift 从旧 `LxFrame.generation` 采样（契约 §3 原文）。
- **wake 过期判定**：Debounce Timer 本次调用把 cohort 从未唤醒变为已唤醒时，若 host 当前 revision 与 cohort identity 的 `candidate_revision` 不等（或已耗尽），视为候选集已在 KeyInput 后变化，不构造 snapshot、不发 CandidateChanged。
- **删除计划外的 `AiRuntime::track_bc_wake_by_token`**：它只按 token 唤醒、绕过 `timer()` 的整 identity 比较，违反契约 §11.1「针对 retained request 的 Result 与 Cancel/Timer 必须匹配原 stamp」。失败测试的真实原因之一是测试用 KeyInput 的 identity（cohort_id=0）发 Timer；修正测试夹具为回显 RankWake effect 的 identity，而不是放宽 runtime。
- **不绕过 `CandidateChanged::from_wake`**：前任代理称其 validate 存在「引用比较 bug」，经核对 `Option<&FullSpanAnchor>` 的 `!=` 是按值比较，该说法不成立。wake 在构建前完成全表 cap/编码/owned 预检，通过才分配全表 ID 并经 `from_wake` 组装；未通过用 `capacity_skip` 并显式覆盖 candidate_revision。
- **数据来源**：完整候选表复用 host 已物化的 `cached_candidate_snapshot`（`ensure_candidates`），不再重算 `Engine::candidates`；`phonetic`、Committed 前缀、`expected_preedit` 取 host 已缓存的 owned preedit（Pending/Raw 段即原始按键字节，与 `key_span` 同单位）。
- **stable ID**：单调分配器初值 1、跨 wake 不重置、不复用；Some 时为全表分配，None 时只为合法 anchor 分配。stable_id→base_index 映射在 4c 安装需要时再落地（4b 不保存未使用状态）。

## 补充：4c 修正 T2 runtime 重排锚点缺陷（2026-10-13，Lead 发现，需告知用户）

- **缺陷**：已提交的 T2 `deliver_rank` 把 wake 时 base_index 0 的 L1 anchor 原样放进 prepared order，而 `CandidateOrder::validate_against` 要求 `ids.first()` 等于 anchor 候选。结果：只要 snapshot 有 anchor，任何改变首选的合法重排都被当 `StaleDropped` 丢弃——与产品已确认的「AI 重排更新默认首选」直接冲突。T2 测试只排过 `[1]`/`[1,2]`，未覆盖。证据：`.local/track-bc/task4/red-4c-ai-reanchor.log`。
- **修正（范围例外，改 `core/crates/ai/src/runtime/track_bc_deliver.rs` 与 `track_bc.rs` 的 install）**：prepared order 的 anchor 改为「新首选」的 full-span anchor——沿用 wake anchor 的 Committed 前缀（`expected_commit` 去掉原候选文本后缀）、`marked_range`、`expected_preedit`、`phonetic_len`，只换候选；新首选不覆盖全部按键或 wake 时本无 anchor 则为 None（rank 仍可安装，只是不续写）。安装成功时 cohort anchor 同步为已安装 order 的 anchor，使 OrderPublished 之后的续写锚定已发布的新首选（契约 §4.1「当前锚点」）。
- 不改 wire、不改其他 runtime 语义；`anchor_revision` 不在安装时推进（该 cohort 在安装前不可能已有续写结果，无旧结果需撤销）。
- **安装不推进 host generation**：runtime 的 `RankInstalled.receipt.frame_generation` 取 cohort identity 的 frame_generation，`OrderPublished` 校验 `payload.frame_generation == identity.frame_generation`。因此 ffi 安装只在同一同步段内原子换序并置 (0,0)/view_limit=45，不推进 generation；receipt 即安装后的真实 generation，随后同 tuple 的 `lx_host_set_view` 也不推进（契约 §5 receipt 注释与 §11.3）。安装前 ffi 闸门要求 host generation 与 candidate_revision 仍等于 cohort 的值，用户导航（会推进 generation）或候选集变化时不安装、不重置 tuple。

## 补充：Task 4 收尾的范围与偏差（2026-10-13，Lead 记录，需告知用户）

- **测试目标拆分**：plan 只列 `core/crates/ffi/tests/ai_host.rs`；为控制单文件行数，4c/4d 集成测试另建 `tests/ai_host_install.rs`（安装、ack、Space/数字选择、600 条分页）与 `tests/ai_host_continuation.rs`（ContinuationAccept、learning 字节比对、物理 now_ms deliver），共享夹具在 `tests/ai_host_support/{mod,wire,flow}.rs`。clippy 指定目标集相应追加 `--test ai_host_install --test ai_host_continuation`。
- **生产模块拆分**：`ai_host/` 目录在 4a 的 `batch/exports/mod` 之外新增 `wake.rs`（4b）、`install.rs`（4c）、`accept.rs`（4d），均在 ≤800 行上限内（wake.rs 586 行含约 280 行单测，高于 200–400 目标）。
- **host.rs 净增 +150 行**（+174/−24，1545→1695），超出 t4 决策「最小接入、目标 ≤120」：新增 `display_to_base` 安装态、`install_ready`/`install_display_order`/`base_index`、`base_candidate_matches`/`select_base`、`wake_change`，并把 `process_impl` 的按键分支抽为 `handle_key`（Space/Select 经 display→base 映射）。这些依赖 `LxHostInner` 私有字段，移出需公开更多内部状态，故留在 host.rs；`process_impl` 仍 68 行（既有基线即 >50，本次已缩短）。
- **AI 头文件重新生成**：`cbindgen --config crates/ffi/cbindgen-ai.toml --crate ffi --output crates/ffi/include/lingxi_track_b_ai.h` 与 T3 提交版差异仅为三个 export 的文档注释（T3 占位说明→真实语义）与参数名去掉下划线前缀（`_host`→`host` 等）；类型、顺序、结构布局零变化，ABI 中性。`lingxi_track_a.h` 字节不变（cbindgen Track A 配置未重跑也无需重跑）。
- **外部 `CandidateChanged` 一律拒绝**（复核 L3 后的 Lead 决定）：契约 §6 将其 caller 定为「host timer wake 后」，按裁决 A 完整快照与 candidate_revision/stable ID 只由 ffi 在 Debounce wake 后构造。Swift 经 `lx_host_ai_process` 送 tag 5 返回 `InvalidArgument`，不进入 runtime。
