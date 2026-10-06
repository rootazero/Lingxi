# 引擎修订与验收追溯

日期：2026-10-01。A–E 已合入本地 main；F 索引完成，产物整理、终审和远端交付分别登记。这里记录技术依据，质量未通过的项目保持开放。

## 规范、修复与回归

| 问题 | 规范 | 修复提交 | 具名回归 | 实测或验收 |
|---|---|---|---|---|
| 读取受阻时误隔离并覆盖学习表 | [加载安全](../../superpowers/specs/2026-09-26-learning-data-safety-design.md) | `289767b`、`976f127` | [engine_blocked_persist_preserves_directory](../../../crates/lingxi-learning/tests/data_safety.rs) | [A 验收](../2026-09-26-learning-data-safety.md) |
| 句首标记定义及词条合法性 | 同上 | `42b04b1`、`0bda4d9`、`74d7d0c` | [pack_cannot_bypass_reserved_vocab_check](../../../tools/lx-build/tests/reserved_text.rs) | A 验收；正常句首统计保留 |
| 同文本整句遮住用户词身份 | [候选身份](../../superpowers/specs/2026-09-27-candidate-identity-design.md) | `2fc67f7`、`f5adc26` | [same_text_sentence_commits_as_one_selected_user_word](../../../crates/lingxi-engine/tests/learning.rs) | [B 验收](../2026-09-27-candidate-identity.md) |
| 句首建词、热度与隐藏词复活 | 同上 | `07fe22f`、`f626aab` | [both_schemes_reopen_a_new_word_with_the_same_user_identity](../../../crates/lingxi-learning/tests/engine_roundtrip.rs)、hidden_word_requires_manual_rejoin_before_promotion | [E 句首实词库探针](../2026-09-30-final-evaluation.md)；只覆盖所测用例 |
| 满表同步重建耗时 | [容量与维护](../../superpowers/specs/2026-09-27-learning-capacity-performance-design.md) | `f2e4f92`、`5053401` | [maintain_preserves_promoted_identity_learning_and_last_word_in_both_schemes](../../../crates/lingxi-learning/tests/engine_roundtrip.rs) | [C 验收](../2026-09-27-learning-capacity-performance.md)、E 四容量夹具双方案延迟 |
| 淘汰、槽复用、驻留内存 | 同上 | `af26795`、`6640ce4`、`31c3f7e`、`b39bf48` | [学习属性与容量回归](../../../crates/lingxi-learning/tests/properties.rs)；内部高水位测试由 E 索引命令定位 | C 与 E 活堆/物理峰值分别统计；iOS 真机未测 |
| 教学读音与人工多音字丢失 | [可复现评测](../../superpowers/specs/2026-09-30-evaluation-reproducibility-design.md) | `fadde4a`、`bede80f` | [annotated_keys_preserve_low_prior_reading](../../../tools/lx-build/tests/readings.rs)、neighbor_xiaohe_changes_only_its_encoded_column | [D 索引](2026-09-30-d-evidence.md)：181–200 子集、两次扰动一致 |
| 长句桶为空 | 同上 | `79e69cf` | [严格输入与标注](../../../tools/experiments/tests/test_data.py) | D 原创两桶各30句；48键排除与96键诊断分别报告 |
| fuzzy 常量盲区及正惩罚 | 同上 | `8dd5e42` | [引擎配置与规则回归](../../../crates/lingxi-engine/src/config.rs) | D 合法音节×2048掩码、11规则双方案；默认开关保持 |
| CLI 测试文件接近上限 | 同上 | `c151961` | [imports](../../../tools/lx-build/tests/imports.rs)、[build](../../../tools/lx-build/tests/build.rs)、[keys](../../../tools/lx-build/tests/keys.rs) | 原19具名测试各一次，D 报告保存执行清单 |
| 扫描工具丢失、来源与角色不明 | 同上 | `e7143c8`、`47c6c4b`、`59dc426` | [test_acceptance_alias_copy_and_unparented_subset_cannot_scan](../../../tools/experiments/tests/test_review_regressions.py) | D 控制链12/150；[E 索引](2026-09-30-e-evidence.md)真实214/152/14 |
| 方案回退与跨域约束失真 | [最终评测](../../superpowers/specs/2026-09-30-final-evaluation-design.md) | `f0363dc`、`78b14e9` | [test_cross_domain_drop_is_compared_with_cold_not_default_trained](../../../tools/experiments/tests/test_real_scan_constraints.py)、test_flat_learning_target_keeps_only_defaults_that_meet_cross_constraint | [冻结默认与失败](../2026-09-30-parameter-scan.md) |
| 旧140错例与小鹤门槛未复测 | 同上 | 产品测量源 `e944b2d` | 原始逐例复核与命令见 E 索引，分类是观察证据 | [错例报告](../2026-09-30-error-analysis.md)、[双方案质量](../2026-09-30-quality-gates.md) |
| D 报告缺逐组配置、命令及 SHA | [F 设计](../../superpowers/specs/2026-10-01-evidence-index-delivery-design.md) | `b0e452f`、`6e492a5` | [test_distinct_raw_and_public_hashes](../../../tools/experiments/tests/test_evidence_publish.py)、[test_receipt_hash_beats_current_file_hash](../../../tools/experiments/tests/test_evidence_verify.py) | D556组：full6539/public537引用；E633组：full6439/public494引用，全通过 |

完整源码身份以索引 build 收据为准。后续文档提交不替代原始测量源，原始与公开路径表示各有 SHA；外部输入、学习表、二进制和完整日志保持本地忽略归档。缺少独立原始 argv 的辅助步骤明确标记重建调用。

## 历史证据缺口与提交分类

历史终审 Minor #3/#6/#13 及两处措辞问题的正文未恢复。已检索公开及父仓库留存的 .superpowers 文档、决策文档、公开 Git 全部分支的相关 docs/CLAUDE 历史；只找回编号及后来的交接描述。当前已修的 TableSizes、排序或阶段措辞不能替代这些缺失正文，保持未关闭。

`4fb2699574c48c9bde02cfd4623895c99f1244be` 使用 docs 类型却修改 eval/metrics.rs 的注释及 eval/report.rs 的统计分母。登记为提交分类偏差，保留已合入历史；F 不改写该提交。

## 仍开放的质量与后续工作

- 历史 LCCC 全拼131027→131026，门槛“字符不降”仍失败，不增加一般容差。
- 开发 LCCC 教学跨域损失全拼1.506869pp、小鹤1.315073pp，超过0.4pp；冻结默认，后续另立学习泛化设计。
- 完整 SpanCache、iOS 真机内存，以及 AI、FFI、macOS、语音、iOS 子项目独立规划。时间由宿主注入；AI术语表与iOS动态热区关系仍待各自规范。
- 哈希提供本地身份核验，不提供敌意联合伪造的签名保证。D 原始调用缺口、历史审查缺口与质量失败分别保留。

## 历史产物与交付状态

D/E 必要归档、有效 base、语料与计数、唯一历史对照保持。F 整理后在此分别记录隔离、保留与实际释放字节；移动到隔离目录不算释放空间。

已登记100文件、167,769,893字节：98项56,201,429字节隔离，2项111,568,464字节原位保留，实际释放0字节。plan35的8份脚本及其他历史结果先保存完整副本并核验；eval-tmp同样归档。base-s256与有效base逐字节相同，移入隔离；base-b4及base-default-pre18是唯一历史对照，原位保留。副本归档增加占用，隔离不计空间回收。

有效base SHA、用户文件及D/E完整引用在整理后复核。隔离清单记录每个原路径/现路径、尺寸和SHA，可通过离线restore恢复，原位已有新文件时拒绝覆盖。没有永久删除历史证据。

当前公开索引及上述整理完成；F终审/本地合入和具体远端发布仍待各自执行证据。
