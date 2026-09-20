# base.lx / seed.lx 构建配方

本文是 spec §9.4 要求的合规包：任何人按这里的步骤能从钉死的输入复现同一个 `build_id`。

## 前置
- Rust 1.96.0（`rust-toolchain.toml`），`cargo build --release -p lx-build`
- uv ≥ 0.12，Python ≥ 3.12（uv 自动装）
- 网络：huggingface.co 与 github.com；约 2.1GB 下载
- 磁盘约 15GB，内存 16GB 以上（`count` 峰值见 report）

## 步骤
1. `make download` —— 版本全部来自 `tools/corpus/sources.toml`
2. `make corpus` —— 繁转简、切句、去重、留出 1%
3. `make vocab` —— rime-ice → `vocab-base.tsv`；pinyin-data + phrase-pinyin-data → `vocab-seed.tsv`
4. `make counts` —— 两遍一元最大概率切词统计
5. `make seed base keys` —— 打包与留出集按键
6. `make check` —— 体积门禁与冒烟查询

`make all` 串起 5 与 6；`make all LIMIT=3000` 只取前 3000 篇/段做流水线自检（产物不能分发）。
`data/` 下所有目录都由 `dirs` 目标（`download`/`corpus`/`vocab`/`counts`/`seed`/`base`/`keys` 的公共前置）保证存在，全新 checkout 上任何单个目标都能独立跑。

`make clean-data` 删除 `data/corpus`、`data/generated`、`data/out`（清洗结果、词表/统计中间产物与打包产物），但**保留 `data/raw`**（已下载的原始语料与词典），重新 `make all` 时不用重新下载。

## 产物
- `data/out/seed.lx`（随 App 打包，MIT AND Unicode-3.0）与 `data/out/NOTICE-seed.txt`
- `data/out/base.lx`（GPL-3.0-only，**不进 App Store 包**，宿主首启下载）与 `data/out/NOTICE-base.txt`
- `data/generated/report-{seed,base}.md`（副本入库到 `docs/data/reports/`）
- `data/corpus/heldout-{wiki,lccc}.tsv`（评测集，分期 3 用）

## 分发规则
- base.lx 与 NOTICE-base.txt 必须一起分发；下载页要链接本仓库（含配方与 rime-ice 的 GPL 全文）。
- 改 `sources.toml`、`Makefile` 参数或 lx-build 算法都会改变 `build_id`；报告里的 `build_id` 与 `.lx` Header 一致。

## 参数
见 spec 附录 B；Makefile 使用 lx-build 的默认值：λ 0.8、κ 1、二元最小次数 3、每前词最多 512 后继、词条上限 60 万、多音字最小计数 5、切词 2 遍、留出每集 2 万句。
