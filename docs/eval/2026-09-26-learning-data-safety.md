# 学习数据安全与句首保留标记验收

- 验证日期：2026-09-27。
- 代码：`976f127`；实现范围 `b7c947a..976f127`，规范/计划及独立审查范围 `dac05ba..74d7d0c`。
- 设计：[学习数据安全与句首保留标记](../superpowers/specs/2026-09-26-learning-data-safety-design.md)。
- 工具链：rustc 1.96.0 (`ac68faa20`)、cargo 1.96.0、cargo-llvm-cov 0.9.1、CPython 3.12.10；macOS 本机执行。

## 实施结果

读取错误与内容损坏分开处理。非 NotFound 读取失败、未知数字版本、隔离失败均保留原文件，并使该 FileLearner 在整个生命周期内拒绝保存。任一表受阻时，保存预检早于渲染、文件写入和压缩；已加载的表仍供查询，内存学习可继续。

CLI 显示受阻文件、原因及“本会话学习未保存，需重新加载，内存新增学习不自动合并”。宿主修复环境后须重建 learner；旧实例不会因权限恢复而自动解锁。正常缺文件、成功隔离和正常 v1 文件仍能学习并保存。

`<s>` 仅在 lingxi-format 定义，engine 的两条公开路径与 lx-build 别名继续可用。学习读写及内存入表共用合法位置校验。词库读写和严格 TSV 导入拒绝保留词文本，写前校验不覆盖已有输出；Rime/seed 在读音处理前丢弃保留项，并按原始行单独统计。

## 验证矩阵

| 契约 | 直接证据 |
|---|---|
| PermissionDenied、Other、读取 API 返回 InvalidData 均不隔离 | `read_errors_block_without_quarantine` 的三种错误矩阵 |
| 未来版本、超大版本、v01 保留；坏 v1 按损坏处理 | `header_versions_are_classified_without_integer_conversion` |
| 备份名称检查失败、rename 失败保全文件 | `quarantine_probe_error_preserves_every_file`、`quarantine_rename_failure_is_reported` |
| 任意一表受阻，另外两表、.tmp、.corrupt 不变 | `blocked_persist_never_writes_any_table`、`engine_blocked_persist_preserves_directory` 三表轮换快照 |
| 旧实例持续禁写、新实例可恢复，增量不自动迁移 | `permission_recovery_requires_a_new_learner`、`old_instance_stays_blocked_new_instance_reloads` |
| 正常全拼/小鹤选择、落盘、重新加载 | `healthy_learning_roundtrip_supports_both_schemes`；重开后句首“豪”为首选 |
| CLI learning on/off 诊断且不泄露表正文 | `eval_reports_blocked_learning_without_modifying_files` |
| `<s>` 非法位置拒绝，合法二元/三元往返 | `reserved_marker_is_only_a_leading_context`、`reserved_marker_read_matrix_roundtrips`；原 Raw 清链测试 |
| 严格导入/直接 pack 不覆盖已有结果 | `reserved_vocab_is_rejected_before_output_changes`、`import_tsv_reserved_text_keeps_output`、`pack_cannot_bypass_reserved_vocab_check` |
| 无编码/坏编码保留行优先计数，报告合计正确 | `rime_reserved_rows_are_counted_before_reading_inference`、`seed_reserved_phrases_are_counted_before_length_checks`、`push_reserved_text_counts_once`、`reserved_counts_are_per_file_and_total` |

回归测试按 RED→GREEN 执行：旧实现接受未知版本和非法写出标记，严格导入与 pack 接受保留词条，seed 将保留词误计为 mismatch/unmappable；相应断言在修复前失败、修复后通过。原正常构建和句首统计测试保持通过。

## 最终门禁

| 命令 | 结果 |
|---|---|
| `cargo fmt --all --check` | 退出 0 |
| `cargo clippy --all-targets --all-features -- -D warnings` | 退出 0 |
| `cargo test --workspace` | 退出 0；544 passed，0 failed，0 ignored |
| `cargo llvm-cov --workspace --fail-under-lines 80` | 退出 0；行覆盖 97.44%（12103 行，310 行未覆盖）；区域 96.75%，函数 97.10% |
| `cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios` | 退出 0 |
| `cargo audit` | 退出 0；1271 条公告，扫描 73 项 crate 依赖，无已知漏洞报告 |
| `uv run --directory tools/corpus pytest -q` | 退出 0；13 passed |
| `git diff --check` | 退出 0 |

首次 audit 与 uv 因沙盒禁止写用户缓存失败；获授权后使用原命令成功。未修改 Cargo.lock 或依赖版本。审查修补后重跑 fmt、clippy、workspace tests、llvm-cov 与 iOS check；audit/pytest 的依赖和 Python 源码未变，结果仍对应本次交付。iOS 检查只验证目标编译，不代表真机锁屏/解锁实测；权限分类由可注入 I/O 和真实临时文件快照验证。修改涉及的 Rust 文件均低于 800 行。

## 实施裁决与独立审查

实施时两项小调整：

1. 原“写失败清除提示计数”测试改为在 open 后制造文件阻塞。新契约要求 open 时已存在的阻塞返回 LoadBlocked；调整后继续覆盖真正的 Persist 写入失败。判断错误的代价是一条提示节奏测试的覆盖偏差。
2. 删除 crate 私有的 `write::text_ok` 旧路径，调用者统一使用位置专用校验。保留无人使用的重导出会触发 unused_import；公开 API 未变。判断错误的代价是内部调用点需调整导入。

独立审查使用 fresh-context gpt-6-astra，范围 `dac05ba..74d7d0c`。发现一个 Important 与两个 Minor；按本批安全影响重新定级后，三项均在 `976f127` 修复，未留下本批 Minor：

| 发现 | 处理与证据 |
|---|---|
| I1：公开 `Tables::from_rows` 接受非法保留文本 | 驻留/插入前调用共同校验，拒绝行计 dropped；`from_rows_rejects_reserved_positions_before_interning` RED→GREEN |
| M1：悬空 `.corrupt` 链接被覆盖 | 上调 Important：链接包含备份恢复关联。改用 symlink_metadata 判断目录项占用，先同步计划/spec；`quarantine_preserves_dangling_backup_links` RED→GREEN。若判断过严，代价仅多占一个隔离名称 |
| M2：两条原测试提前返回 LoadBlocked | 上调 Important：丢失真实落盘失败的验收覆盖。open 后制造 blocker，明确断言 Persist；两条断言 RED→GREEN。加载受阻另有专门矩阵 |

修补测试先运行：86 passed、4 failed；修补后学习库 90 passed；全仓 544 passed。按执行流程仅做一次独立审查与一次修补波，修补由失败回归和全套门禁验证，不宣称经过第二次独立复审。

审查员列出的边界逐项裁决：

1. 多实例竞态与跨文件事务保持既有排除范围。代价：不能承诺多个写入者或中途失败时三表整体一致。
2. 手工非法 `.lx` 与通用字典 API 不新增扫描。代价：绕过 lx-build 的词库仍需调用者保证文本合法。
3. 未来版本正文不是 UTF-8 时，按获批顺序先归内容损坏并隔离，保留原字节。代价：未来非 UTF-8 格式需人工恢复隔离文件。
4. Rime 非法权重沿用整次解析失败。代价：即使文本是保留标记，非法权重仍可能使整个导入失败；本批早期分类针对读音与长度。
5. 普通条目的其他数值/序列化约束不扩大重构。代价：手工 Rows 的其他非法字段仍由调用者负责。
6. 本报告由主代理完成，B–F 不在本次审查范围。代价：本批验收不能用来宣称候选、性能、完整语料评测和交付已完成。

## 范围与限制

本批完成加载保护、TableSizes 规范字段、共同句首符号与正式数据生产入口保护；Raw 断链语义已回写正文。正常保存仍是三个文件各自原子写，未增加跨表事务或多实例并发支持。受阻实例的未保存增量在销毁时丢弃，不提供自动合并。

未重建真实词库、重扫参数、运行真实语料六基线、重做 140 条错例分类或测量满容量延迟/内存。全拼/小鹤临时固定件学习往返不能替代完整评测门槛。候选身份、补全可达性、容量与性能、评测数据和远端交付仍属后续批次；缺失的历史 Minor 编号不能据此关闭。主检出 data/ 保持原样；本批不推送、不创建 PR。

## 本地交付

2026-09-27 已 fast-forward 合入公开仓库本地 main（验收文档提交 `4ad5224`），合入后在主检出再次执行 `cargo test --workspace`：544 passed、0 failed。最终代码仍为 `976f127`，后续提交仅更新文档。工作树代码与主分支一致，无远端写入。
