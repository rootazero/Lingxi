# CSpell software-terms 词典

- 上游：https://github.com/streetsidesoftware/cspell-dicts
- 钉死版本：commit `65f28f9681c3ad24947357769e7f593aea3bec12`，取
  `dictionaries/software-terms/dict/` 下的五个词表文件：`softwareTerms.txt`、
  `software-tools.txt`、`networkingTerms.txt`、`webServices.txt`、
  `computing-acronyms.txt`
- 许可：MIT（依据：上游仓库根 `LICENSE` 是 **GPL-3.0，不可用**；只有子目录
  `dictionaries/software-terms/LICENSE` 覆盖本词典，为 MIT，`Copyright (c) 2017-2025
  Street Side Software`。2026-10-21 核对
  `https://raw.githubusercontent.com/streetsidesoftware/cspell-dicts/65f28f9681c3ad24947357769e7f593aea3bec12/dictionaries/software-terms/LICENSE`，
  与本目录 `LICENSE` 逐字一致）
- 取用范围：上述五个文件的词条，产出英文词表数据资产（`english-words`）。
- 说明：只取 `software-terms` 这一个子词典，不取同一仓库里的其他词典（各自许可不同），
  也不引入任何 CSpell 代码。
