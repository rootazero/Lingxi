# THUOCL（清华大学开放中文词库）

- 上游：https://github.com/thunlp/THUOCL
- 钉死版本：commit `a30ce79d895d01ab5132a5c74c29703ff7efb4cc`
- 许可：MIT（依据：仓库根 `LICENSE` 文件，`Copyright (c) 2018 THUNLP`；2026-10-21 核对
  `https://raw.githubusercontent.com/thunlp/THUOCL/a30ce79d895d01ab5132a5c74c29703ff7efb4cc/LICENSE`，
  与本目录 `LICENSE` 逐字一致）。上游 README 的「开源协议」节说明可免费用于研究与商业
  使用，并要求引用「使用了清华大学开放中文词库」（Han Shiyi et al. 2016）。
- 取用范围：`data/THUOCL_{IT,caijing,chengyu,diming,lishimingren,poem,medical,food,law,car,animal}.txt`
  共 11 个文件的词形，经 `lx-build` 进入 `category.lx`（类别词库）与 `base.lx`
  （大而全词库）。
- 说明：
  - 上游的词频列（文档频 DF）不随词入库；词频一律由灵犀自有语料重算。
  - THUOCL 词条不含读音，读音来自 pinyin-data / phrase-pinyin-data。
  - MIT 数据并入以 GPL-3.0-only 分发的 `base.lx` 属许可兼容，但 `base.lx` 的 NOTICE
    必须完整收录本目录的 `LICENSE` 文本。
