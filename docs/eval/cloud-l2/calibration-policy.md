# Cloud L2 校准政策

## 数据证据边界

`quality-cases.jsonl` 是由 `original-targets.tsv` 和仓库内 Xiaohe Rust 表确定性生成的合成目标集。600 条记录的 `evidence_kind` 全部是 `synthetic_target`，`baseline_top1` 全部为空字符串，表示 UNKNOWN。生成器不读取 GPL 词表、用户数据、真实模型响应或网络资源。

这些样例用于验证 case schema、编辑坐标重放、输入长度门禁、split 家族隔离和 abstain 边界。它们不证明词典存在性、引擎候选质量、模型 precision、Top-1 或 Wilson 区间。

## 覆盖与固定计数

- 总量 600：dev 200，heldout 400。
- 全拼 400：100 个完整词族各有 substitution、missing-key、extra-key、clean 四个变体；每类 100，dev 34 个词族、heldout 66 个词族。
- Xiaohe 合法单编辑 50：dev 16，heldout 34；编码由 `core/crates/pinyin/src/shuangpin/xiaohe.rs` 的实际表反向生成。
- freegen abstain 50：dev 16，heldout 34。
- homophone abstain 25：dev 8，heldout 17。
- PII fake abstain 25：dev 8，heldout 17；仅使用 `user@example.invalid` 保留域。
- boundary abstain 50：dev 16，heldout 34，覆盖短键、4096/4097、零/三编辑、密度、重叠、越界、转置和标点见证。

同一 `original_source` 的所有派生记录保持在来源 TSV 的同一 split。全拼 400 条是 100 个词族的四种覆盖变体，不应解释为 400 个独立 per-bucket 质量样本；不得降低最小样本门槛或用本文件推导生产精度。

## 校准门禁

在真实 Engine baseline 和经过审核的独立模型响应写入前，校准、precision、Top-1 和 Wilson 区间均禁用。未来录制时必须：

1. 冻结本文件 SHA256 后再关联外部响应；
2. 保留每条响应的 provider/model/prompt revision、generation 和原始证据；
3. 先分别报告 dev 与 heldout，再按类别和 scheme 报告，并注明四变体共用原始词族；
4. 把固定件中的编辑回放 400/400 等结果与真实质量证据分开；
5. 任何 baseline UNKNOWN、synthetic_target 或缺少可审计响应的记录都不得进入生产精度分母。

## 可重复命令

在 worktree `/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl` 中运行：

```sh
python3 docs/eval/cloud-l2/build_cases.py
python3 docs/eval/cloud-l2/validate_cases.py
```

当前生成文件 SHA256：

```text
f212b697d011644219408671e622c1324e91401d7527dc1f55a2bae05e48e7bc  docs/eval/cloud-l2/quality-cases.jsonl
```

验证输出为 600 条、dev 200、heldout 400；scheme 为 quanpin 400、xiaohe 200；所有 baseline 为 UNKNOWN，所有 evidence 为 synthetic_target，calibration disabled。

2026-10-16 主流程已对当前数据哈希复跑空响应 CLI，exit 0：`cases_valid=600`、`cases_rejected=0`、`responses_valid=0`、`buckets_activated=0/12`，各桶 precision/Wilson 指标为空，`runtime_profile_registration=disabled`、`review_required=true`。此前并发修改期间的 `NameError: name 'response_by_case' is not defined` 已修复，不再是当前阻塞。未提供操作者冻结声明时，`declared=false`、`verified=false`，冻结/调参状态保持 null。
