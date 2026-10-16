# Cloud L2 离线标定 case / response 格式（schema 2）

状态：2026-10-15 冻结，供 Task 10 的离线工具和后续 `quality-cases.jsonl` 生成使用。本格式只描述已录制的本地质量证据；工具不联网、不调用真实模型，也不把报告自动注册为运行时 profile。

每行一个 JSON object。JSON parser 拒绝重复字段、`NaN` / `Infinity`、非 object 行和行尾多余 JSON。字段值中的字符串不能含 NUL；provider/model/prompt revision 必须非空且 UTF-8 不超过 128 bytes，不能使用 `*`、`any`、`wildcard`、`ALL` 等通配值；`identity.schema` 固定为字符串 `"2"`。为保留已有调用方兼容性，未知字段可以随记录携带，但不会参与证据计算。

## Case

`cases.jsonl` 每行包含：

| 字段 | 类型 | 约束 |
|---|---|---|
| `case_id` | string | 非空；同一输入不能重复 |
| `split` | `"dev"` / `"heldout"` | 首次测量前冻结；heldout 不用于调参 |
| `original_source` | string | 非空原创来源族标识，不放用户数据或密钥；同一来源族可以有多个同 split 变体，但不得同时出现在 dev 与 heldout |
| `scheme` | `"quanpin"` / `"xiaohe"` | 输入方案 |
| `keys` | string | 原始按键串；长度分桶按其 UTF-8 bytes |
| `own_context` | string / null | 有界的本地自有上下文 |
| `baseline_top1` | string | 同一 case 的 L1 首候选；空字符串表示 L1 baseline unknown，不能当成 0 或失败测量 |
| `expected_top1` | string | 允许的纠错目标文本 |
| `allowed_edits` | array | 作用于原始 `keys` 的有限编辑，见下文 |
| `canonical_reading` | string | 规范读音/音节字符串 |
| `corrected_keys` | string | 重放 `allowed_edits` 后的按键串，见下文 |
| `expected_text` | string | 期望的候选文本 |
| `expected_action` | `"correct"` / `"abstain"` | 正例或应拒绝/不接受的记录 |
| `category` | string | 质量类别；`pii`、`freegen`、`homophone`、`free-gen`、`out-of-bounds` 为禁止接受类别；这些类别的 accepted response 即使标为 correct 也计为 false accept，`boundary` 表示边界记录 |
| `identity` | object | `provider_revision`、`model_revision`、`prompt_revision`、`schema` |
| `evidence_kind` | `"recorded_engine"` / `"synthetic_target"` | 证据来源 |

正例（`expected_action: "correct"`）必须满足：

- `keys` 是 ASCII 且 `str.islower()` 为真，长度为 4–4096 bytes；允许 1 或 2 个编辑。
- 每个编辑只允许一个原始按键的 substitution、insertion 或 deletion；编辑必须是 lowercase ASCII 单字节，不能是 noop、transposition、重叠、多键或多字节编辑。`4 * 编辑数 <= len(keys.encode("utf-8"))`。
- `allowed_edits` 的 `from` / `to` 是原始 `keys` 的 UTF-8 byte offset，按原文从左到右排列。编辑重放结果必须逐字节等于 `corrected_keys`。Python 工具只证明这个结构关系，不声称证明词典命中或双拼读音。
- `expected_text` 非空。`canonical_reading` 保留规范音节字符串，不能拿它替代 `corrected_keys`。对于 quanpin，`canonical_reading` 可以是如 `zhai lu` 的规范音节；对于 xiaohe，它仍是规范音节字符串，`corrected_keys` 则是小鹤按键串。两者的转换/词典证明由本地 Engine 录制边界负责，不在 Python 标定器中猜测或重建。

编辑类型是分桶字段 `edit_type`：

- 零编辑为 `none`，合法单一操作为 `substitution`、`insertion` 或 `deletion`；同一 case 同时含多种操作为 `mixed`。
- 正例只能是 1–2 个合法编辑。无效编辑的负例保留在 `invalid` 桶，不能被静默删除。

负例和边界记录使用 `expected_action: "abstain"`。它们可以保留短于 4 bytes、超过 4096 bytes、非 ASCII keys 或无法重放的 `allowed_edits`，作为应拒绝的 boundary evidence；工具把它们放入 `length_bucket: "boundary"` 或 `edit_type: "invalid"`，不会把它们当成合格正例，也不会要求负例 `expected_text` 至少 4 bytes。若 boundary response 接受该记录，计为 `false_accept`。

长度桶只看原始 `keys` 的 UTF-8 byte 长度：`4-7`、`8-15`、`16-4096`。`expected_text` 的字节长度不影响桶。

## Response

`responses.jsonl` 每行包含：

| 字段 | 类型 | 约束 |
|---|---|---|
| `case_id` | string | 必须唯一并指向一个 case |
| `identity` | object | 必须逐字段等于 case identity |
| `top1` | string | 此次响应的首候选；与 baseline 的比较按同一 case 进行 |
| `correction_accepted` | bool | 是否接受纠错候选 |
| `correction_text` | string / null | accepted 时必须逐字等于 `expected_text` |
| `correction_reading` | string / null | accepted 时必须逐字等于 `canonical_reading` |
| `correction_edits` | array / null | accepted 时必须逐字段等于 `allowed_edits`，并能在原 keys 上重放到 `corrected_keys` |
| `engine_validated` | bool | 本地 Engine 已记录的验证 proof marker；Python 不独立验证词典 |

accepted response 的文本、规范读音、原始 offset edits 三者必须全部与 case 一致；任一缺失、改写或编辑内部结构无效，整个 response 是输入错误。`engine_validated: false` 且 accepted 仍是 unsafe failure，绝不当作 abstention。未 accepted 的 response 可以带结构合法但未采用的 evidence；它不计入成功，`top1` 仍照常与同例 L1 baseline 比较。

`evidence_kind: "synthetic_target"` 永远不能让 bucket 激活。`recorded_engine` 也只表示可进入离线分析门；本仓库测试中的 `recorded_engine` response 是数值和控制流固定件，不是真实模型质量证据。

## 分桶、去重与激活

bucket key 是 JSON array 编码的六元组，避免 delimiter collision：

```text
[provider_revision, model_revision, prompt_revision, schema, edit_type, length_bucket]
```

语义 fingerprint 不含 `case_id`、`split`、`original_source` 和仅作元数据的 `category`；因此同一来源族在同一 split 可以保留多个真实变体，category 变化不能逃逸语义去重。工具在分桶前按 `original_source` 汇总 split；任何来源族同时出现在 dev 与 heldout 都是全局 split leakage，令所有 bucket fail closed，即使这些记录属于不同 identity、edit type 或 length bucket。

正例分类规则如下：

- `top1 == expected_top1` 且 accepted、`engine_validated` 为 true、证据精确匹配：`success`。
- `top1 == expected_top1` 但未 accepted：`abstention`，不进 Wilson trials。
- `top1 == baseline_top1`：`precision_failure`，即使未 accepted 也进 trials；它不是 regression。若 `baseline_top1` 为空，则不做 baseline 比较；空 `top1` 且未 accepted 只计 abstention，不计入 precision trials。
- top1 既非 expected 也非 baseline：`regression`，即使未 accepted 也进 trials。
- accepted 但 engine proof false 或证据不安全：`unsafe_accept`，进 trials 并阻断激活。
- abstain/prohibited case accepted：`false_accept`，阻断该 identity 的所有相关 bucket；不能把错误隔离到 `none` 或 prohibited 桶后激活正例桶。

每 bucket 至少需要 200 条去重后的原始 dev case，以及 400 条去重后的 heldout precision trials；Wilson 使用 z=1.96，`floor(Wilson * 10000)`，抢首阈值为 9900。heldout precision、false accept、top1 baseline/regression、dev safety 以及输入错误都必须通过。分析门通过时 `analytical_eligible` / `activated` 为 true，但还要求每个相关正例都有非空的同 case `baseline_top1`；`baseline_top1` 为空时仍可计入分析 precision，但报告中的 `baseline_unknown_cases` 会阻止激活。`runtime_profile` 仍为 null；报告的 `review_required` 永远为 true，运行时不会自动注册抢首 profile。报告中的 `split_manifest.split_frozen` 与 `split_manifest.heldout_used_for_tuning` 为 `null`，因为离线工具不能从 case 文件证明操作流程；`operator_declarations` 只记录操作者声明及其 `verified: false` 状态。它们不是已验证的实验事实。

无 response 的 case 计入 `uncalibrated`，不补 trial、不伪造 precision。若 precision trials 为 0，`wilson_lower_x10000` 与 `precision_x10000` 必须是 JSON `null`，并输出 `未标定，禁用抢首`。

## Report

CLI 接口保持：

```text
python3 core/tools/cloud-l2-eval/calibrate.py \
  --cases <cases.jsonl> --responses <responses.jsonl> --out <report.json>
```

`report.json` 顶层固定包含 `summary`、`buckets`、`rejected_cases`、`rejected_responses`。`summary` 至少包含有效/拒绝计数、`dev_total_valid`、`heldout_total_valid`、bucket 计数、`input_errors`、`duplicate_count`、`split_leakage_count`、`uncalibrated_label`、`review_required`、`runtime_profile_registration`、`thresholds` 和 `split_manifest`。每个 bucket 包含上述 identity、edit/length bucket、dev/heldout stats、Wilson/precision（可为 null）、activation reasons、`analytical_eligible`、`activated`、`review_required` 和 `runtime_profile: null`。

CLI 会在写出绝对 `--out` 路径前创建父目录；输入解析、输出失败和 JSON malformed 只输出不含原始记录内容的稳定错误类型，不打印 keys、文本、上下文、token 或密钥。
