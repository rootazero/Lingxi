# 离线实验工具

2026-10-06 修订（单仓库迁移）：以下命令与 `--repo .` 均从 Rust workspace `core/` 执行；提交与干净校验覆盖整个单仓库，锁文件从 `core/Cargo.lock` 读取。`--source-root` 指包含 `assets/`、`data/` 的 Rust workspace，而非单仓库顶层。历史独立检出与收据仍保留原身份，迁移后重建新收据，不改历史索引。

E 批完整真实数据入口（先在干净提交构建，不复用旧提交的收据）：

```sh
PYTHONPATH=tools/experiments python3 -m experiments.prepare_evaluation --repo . --source-root /path/to/main-checkout/core --build-record data/e-batch/build-inputs/build.json --output data/e-batch/inputs
```

该入口以 `lx-build syllable-table` 的 Rust 编码表恢复历史双方案键对，生成固定分区、规范读音与完整句子扰动；输出中保留原始行号和已暴露数据角色。完整开发分区保留，eligible 派生仅排除清单已登记的验收同文本，验证器重新计算排除行。简拼/半音节仅适用全拼，另一列保持canonical；half-syllable删除后可能碰撞合法整音节，不能据此假称全部命中Partial。

真实拼写矩阵可用 `grid.clean_datasets`（canonical开发ID数组）及 `grid.target_datasets`（轴名到typed开发ID数组）声明独立约束。所有请求ID须恰好覆盖这些组，不重复；仅这种显式矩阵按集合的applicable_schemes过滤目标。既有普通run仍拒绝不适用方案。选择按方案分别检查干净输入不降；K/μ跨域下降与独立cold相比，聚合和逐方案都不得超过0.4pp。

运行需要 Python 3.12 或更新版本，仅使用标准库。Rust CLI 承接正式拼音编码、教学与评分；Python 不复制拼音算法。

```sh
PYTHONPATH=tools/experiments python3 -m experiments validate --config data/experiments/local.json
PYTHONPATH=tools/experiments python3 -m unittest discover -s tools/experiments/tests -v
```

## 配置与输入身份

复制 `configs/*.example.json`，填写本地词库路径和 SHA-256。路径相对配置文件解析，移动配置时须一起调整相对路径。提交的示例不含外部词库或用户路径。

配置固定 `schema_version=1`、`recipe_version=1`，包含清单、带哈希词库、集合 ID、方案、用途、学习模式、引擎参数和种子。未知字段、重复 JSON 键、非有限值、`limit` 均拒绝。`learning_mode` 为 `cold`、`learn` 或 `learner`；后两者可加 `learner_config`，仅含 `personal_k` 与 `personal_mu_cap`。只读源 `learner` 包含 `path` 及 `hashes`（`words.tsv`、`counts.tsv`、`ngram.tsv`），源目录只允许这三个文件。

清单数据角色为 `development`、`acceptance`、`historical`。扫参仅接受开发集，验收仅接受验收集。已有扰动和派生数据必须继承源角色。全量历史对照用 `historical`，不能称作封存验收。`spelling-dev` 的 typed 键只适用全拼；小鹤列是规范键。

本地外部集合可在配置 `external_datasets` 数组中添加与清单相同的完整对象，路径相对配置；ID 不得覆盖清单 ID。外部集合内容和运行产物放忽略的 `data/`。

## 固定外部分区

外部完整集合登记为根节点 `historical`。以原句分组，用 SHA-256(`20260930` + 换行 + 原句) 首 8 字节的大端整数 mod 5，余数 0 为开发，其余为最终验收。重复文本始终同区，不能按结果更换种子。

派生集合必须登记 `parent`、`partition`（`development` 或 `acceptance`）、`source_data_rows`（父集合从 1 起的数据行号，按原顺序）、`partition_recipe`：

```json
{"version":1,"seed":20260930,"algorithm":"sha256-first8-big-endian-mod5","development_remainder":0}
```

工具重新计算全部选中行，核对来源行号及句子，拒绝角色重标或不完整分区。注释、空行不占数据行号。TSV 使用参考句、全拼键、小鹤键三列；可带第四列，沿用 CLI 格式。读音文件必须覆盖每个数据行，标签和句子不可错位。

## 输出约束

输出不得覆盖输入、标注、配置、字典或学习表，也不能使用容纳输入文件的目录。成功记录只在子运行、输入和二进制哈希复核完成后写入。本批交付扫描工具，不选择生产常数。

## 构建与单次运行

```sh
PYTHONPATH=tools/experiments python3 -m experiments build --repo . --output data/experiments/build-d
PYTHONPATH=tools/experiments python3 -m experiments run --config data/experiments/local.json --build-record data/experiments/build-d/build.json --dataset hand-200 --scheme quanpin --output data/experiments/hand-q
```

构建目录必须为空。工具检查 tracked 文件与未跟踪文件均干净，在专用 target 执行 `cargo build --release --locked --offline -p cli -p lx-build`，记录提交、锁文件、编译参数、环境、工具链及两个二进制哈希；缺离线依赖时失败并保留日志。新提交须重建，即使只改文档也一样。历史报告可继续引用原构建提交。

每次 run 使用独立目录，非空目录拒绝；失败重试请换目录。`--resume` 仅接受身份和全部产物哈希一致的成功目录。开始与结束均复核源输入和二进制，失败保存 `failure.json` 与命令日志。教学从空目录开始；只读挂载使用源学习表副本。参数数组调用不经过 shell。

延迟运行须串行，运行期间排除其他构建与扫描。工具记录此约束，无法保证机器上其他应用不会造成负载；测量结果仍受环境影响。`build-success.json` 是本地完成收据，用于拒绝缺失构建链的记录；它不是对敌意篡改的数字签名。

## 扫描与选择

```sh
PYTHONPATH=tools/experiments python3 -m experiments scan --config data/experiments/spelling-local.json --build-record data/experiments/build-d/build.json --output data/experiments/spelling-scan
PYTHONPATH=tools/experiments python3 -m experiments summarize --config data/experiments/local.json --dataset hand-200 --run data/experiments/hand-q --output data/experiments/hand-q-summary
```

`configs/spelling-scan.json` 提供四轴组合示例；单轴用 `grid: {"kind":"spelling","axis":"abbrev_penalty","target_subset":"abbrev"}`。多轴用 `axes` 数组，目标子集名默认取参数去掉 `_penalty`。每点固定其他参数，分别评估 typed 与 canonical 输入；选择先满足干净输入匹配数不降，再比较目标匹配数、整句数、距默认配置距离、数值顺序。多轴完成后只在开发集复核组合，不合格时保留默认。

六组初始网格及外扩边界见 D 批设计 §9。低惩罚边界仍单调改善时添加 -9.2、-11.5；靠近零的点最好时增加 0 诊断；K 最优仍在上边界时添加 1024、2048。μ 保持约束范围，仅报告边界。外扩不收敛就报告 `boundary_unconverged`。零有效目标样本拒绝扫描，不产生收益结论。

`configs/learning-scan.json` 需要补入本地开发集合对象。`training_dataset` 唯一指定教学集合，`cross_domain_datasets` 列出其他独立开发集合，训练与跨域参考句不得重复。K×μ 各点在两方案分别冷评、教学、重开；跨域读评使用该点教学表的副本。跨域下降须 ≤0.4 个百分点；同分先比较 μ 的默认距离，再比较 K；无合格或样本无差异时保留默认。本工具称为“重建学习实验”，不声称恢复已丢失的原脚本。

扫描生成 `matrix.json`、每点完整 JSON/Markdown/日志、学习表哈希、`selection.json`、`summary.json/.csv/.md`，最后才写 `success.json`。`--resume` 可复用身份与产物哈希一致的完整成功子运行；失败点在新的 retry 子目录重跑，旧记录保留。汇总核对逐句整数总计，列出多音字、长句、changed 子集。canonical 诊断不计入 changed。

## 扰动生成与旧脚本替代

```sh
PYTHONPATH=tools/experiments python3 -m experiments generate --config data/experiments/local.json --dataset hand-200 --build-record data/experiments/build-d/build.json --vocab data/generated/vocab-base.tsv --unigram data/generated/counts/base/unigram.tsv --perturb neighbor --neighbor-scheme xiaohe --seed 20260930 --output data/experiments/hand-neighbor-xiaohe
```

生成入口调用已验证构建中的 Rust lx-build，保存原始生成记录、输入/词表哈希、工具来源及继承角色的 `dataset.json`。邻键只标记实际被扰动方案，fuzzy 规则沿用 Rust 表。将该对象加入本地清单或 `external_datasets` 时，路径相对新所在文件调整，并保留 parent 及 generation_record。

旧 `data/plan35/run1`、`t13a-sweep`、`t13-rerun` 临时脚本分别由版本化 `build → run → summarize`、`scan`、严格标注的 `generate → run/scan` 替代。旧结果保留历史身份，新的结果不能冒充原实验。`make hand-keys` 校验完整标注复编码；`make hand-typo NEIGHBOR_SCHEME=xiaohe` 与 `make hand-fuzzy` 需要本地 `EXPERIMENT_CONFIG` 和 `BUILD_RECORD`，新输出只在 `data/experiments/`。

## 历史公开索引

历史索引入口只读归档，不调用 `load_build` 的当前 HEAD 校验。原收据和机器路径保持原字节；公开表示另算 SHA。映射 JSON 的键是原目录前缀，值是本地目标目录；采用最长完整组件前缀，拒绝未知根和越界。

```sh
PYTHONPATH=tools/experiments python3 -m experiments.evidence_index extract --batch d --repo . --archive /path/to/data/d-sdd --mapping data/f-sdd/d/mapping.json --output ../docs/eval/indexes/2026-09-30-d-evidence.json
PYTHONPATH=tools/experiments python3 -m experiments.evidence_index verify --index ../docs/eval/indexes/2026-09-30-d-evidence.json --roots data/f-sdd/d/roots.json --scope public --report data/f-sdd/d/public-verification.json
PYTHONPATH=tools/experiments python3 -m experiments.evidence_index verify --index ../docs/eval/indexes/2026-09-30-d-evidence.json --roots data/f-sdd/d/roots.json --scope full --report data/f-sdd/d/full-verification.json
PYTHONPATH=tools/experiments python3 -m experiments.evidence_index materialize --config ../docs/eval/indexes/configs/d/selected-group.json --roots data/f-sdd/reproduction-roots.json --output data/f-sdd/new-config.json
```

roots JSON 为符号根名称到本地绝对目录的映射，只有本地保存；verify 的 `INDEX` 默认是索引所在目录，materialize 的 roots 必须显式登记 `INDEX` 为公开索引目录。public 检查公开配置和清单；full 还核验全部原证据、输入、二进制与结果，缺失或失配退出非零。materialize 保留实际子运行参数，将 `${ROOT}` 展开到登记路径，生成新的配置及同目录清单，拒绝未知根和已有目标。原始 SHA 与公开表示 SHA 分开记录，相同相对清单在不同目录的解析位置分别保留。相对dict、learner及内嵌集合路径先按原配置目录定位；cold配置省略不适用的learner设置。

extract提交公开包前核验所有原始引用、显式index/matrix选择及覆盖，然后核验暂存公开文件；失败保留已有包。verify报告拒绝索引、roots及任何原引用/别名或归档内路径，暂存后原子写入。库调用publish_index必须提供roots以完成同样验证。

E 批使用同一入口，将 `--batch` 设为 `e`，对应归档为 `data/e-sdd`。D/E 索引覆盖旧尝试和最终结果；缺失原始 argv 的辅助步骤标为重建调用。归档校验不执行历史命令，也不改变质量结论。

## 历史产物登记与隔离

候选文件和保护路径分别为本地JSON路径数组。inventory 默认保留未知用途；可选 decisions 是相对路径前缀到purpose、rebuild和preserved_copy的映射，只有副本尺寸/SHA相同、重建入口已登记且不受保护的文件才登记quarantine。历史字节由归档副本及恢复日志保留，新的版本化实验不冒充旧配方。

```sh
PYTHONPATH=tools/experiments python3 -m experiments.evidence_cleanup inventory --repo /path/to/checkout --candidates data/f-sdd/candidates.json --protected data/f-sdd/protected.json --decisions data/f-sdd/decisions.json --output data/f-sdd/inventory.json
PYTHONPATH=tools/experiments python3 -m experiments.evidence_cleanup quarantine --repo /path/to/checkout --manifest data/f-sdd/inventory.json --destination data/f-sdd/quarantine --log data/f-sdd/quarantine-log.json
PYTHONPATH=tools/experiments python3 -m experiments.evidence_cleanup restore --repo /path/to/checkout --log data/f-sdd/quarantine-log.json
```

全部候选先核对尺寸、SHA及路径边界；硬链接、符号链接、缺失副本或被修改的文件拒绝移动。每次移动与回滚再核对身份，使用原子不替换的文件重命名；恢复期间出现新文件也不会覆盖。macOS使用文件I/O的RENAME_EXCL，Linux使用RENAME_NOREPLACE，缺少原子支持时拒绝操作；其他平台未实测。输出清单和日志必须使用新路径。隔离只计quarantined_bytes，freed_bytes保持0；没有递归永久删除命令。整理前后均执行D/E完整核验，并核对有效base及需要保护的用户文件。

复跑时先检出组内构建源码提交，设置新检出的源码根与指定外部数据根，再materialize；按上文build生成新收据。测量子运行使用独立evidence_replay入口，并按组内reproduction.variant显式传入typed或canonical，避免既有run默认typed改变canonical控制语义：

```sh
PYTHONPATH=/path/to/F-tools/experiments python3 -m experiments.evidence_replay --config data/f-sdd/new-config.json --build-record /path/to/fresh-source/data/build/build.json --output /path/to/fresh-source/data/new-run --dataset selected-id --scheme quanpin --variant canonical
```

F驱动调用既有RunConfig.variant及runner，不修改旧CLI或评分协议；构建记录仍核验其中repo的干净源码与HEAD。输入、报告、规范键及配置按既有runner校验，生成新的provenance/success。generation和完整scan使用各自入口。归档success不能直接复用；新二进制SHA另存新记录。外部语料和学习表须先按索引SHA取得。
