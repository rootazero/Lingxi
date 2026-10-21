# ESDB（en-wl/wordlist 英文拼写词典）

- 上游：https://github.com/en-wl/wordlist （分支 `v2`）
- 钉死版本：commit `1e5b7d3a72f47a71da5d28686c1dd4b397178485`
- 许可：MIT-like（依据：上游仓库根目录**没有** `LICENSE` 文件，授权文本在上游根目录的
  `Copyright` 文件中，`Copyright 2000-2026 by Kevin Atkinson`——允许使用/复制/修改/
  分发/销售，条件是所有副本保留该版权声明、且声明随文档一起分发；上游 README 称其为
  MIT-like license，并说明其多数来源属公有领域，部分来自 COCA）。2026-10-21 核对
  `https://raw.githubusercontent.com/en-wl/wordlist/1e5b7d3a72f47a71da5d28686c1dd4b397178485/Copyright`，
  与本目录 `LICENSE` 逐字一致。
- 取用范围：`data/scowl-pre.txt` 的词条，产出英文词表数据资产（`english-words`）。
- 说明：
  - 英文词表只作数据资产，不进任何 `.lx`——`.lx` 键空间只有 414 个无声调拼音音节，装不下
    拉丁字母词。要进产品必须先给引擎加拉丁字母键通路。
  - 授权文本带 notice 义务：分发英文词表时必须履行本目录 `LICENSE` 的声明保留义务。
