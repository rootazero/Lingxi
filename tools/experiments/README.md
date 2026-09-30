# 离线实验工具

运行需要 Python 3.12 或更新版本，仅使用标准库。Rust CLI 承接正式拼音编码、教学与评分；Python 不复制拼音算法。

```sh
PYTHONPATH=tools/experiments python3 -m lingxi_experiments validate --config data/experiments/local.json
python3 -m unittest discover -s tools/experiments/tests -v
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

输出不得覆盖输入、标注、配置、字典或学习表，也不能使用容纳输入文件的目录。成功记录只在子运行、输入和二进制哈希复核完成后写入。矩阵执行入口在后续任务接入；本批不选择生产常数。

## 构建与单次运行

```sh
PYTHONPATH=tools/experiments python3 -m lingxi_experiments build --repo . --output data/experiments/build-d
PYTHONPATH=tools/experiments python3 -m lingxi_experiments run --config data/experiments/local.json --build-record data/experiments/build-d/build.json --dataset hand-200 --scheme quanpin --output data/experiments/hand-q
```

构建目录必须为空。工具检查 tracked 文件与未跟踪文件均干净，在专用 target 执行 `cargo build --release --locked --offline -p lingxi-cli -p lx-build`，记录提交、锁文件、编译参数、环境、工具链及两个二进制哈希；缺离线依赖时失败并保留日志。新提交须重建，即使只改文档也一样。历史报告可继续引用原构建提交。

每次 run 使用独立目录，非空目录拒绝；失败重试请换目录。`--resume` 仅接受身份和全部产物哈希一致的成功目录。开始与结束均复核源输入和二进制，失败保存 `failure.json` 与命令日志。教学从空目录开始；只读挂载使用源学习表副本。参数数组调用不经过 shell。

延迟运行须串行，运行期间排除其他构建与扫描。工具记录此约束，无法保证机器上其他应用不会造成负载；测量结果仍受环境影响。`build-success.json` 是本地完成收据，用于拒绝缺失构建链的记录；它不是对敌意篡改的数字签名。
