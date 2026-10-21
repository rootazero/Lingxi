# pinyin-data

- 上游：https://github.com/mozillazg/pinyin-data
- 钉死版本：commit `923b108dc5d45dee061324c011b478fb649f8b73`
- 许可：MIT（依据：仓库 `LICENSE` 文件，2026-09-20 从
  `https://raw.githubusercontent.com/mozillazg/pinyin-data/923b108dc5d45dee061324c011b478fb649f8b73/LICENSE`
  取得，见本目录 `LICENSE`）
- 取用范围：
  - `kTGHZ2013.txt`、`kMandarin_8105.txt` —— 内容来自 Unihan 数据库（版权与许可遵循
    Unicode 使用条款，SPDX `Unicode-3.0`，不是 mozillazg 的 MIT 许可覆盖的对象），经
    `lx-build import-seed --tghz --primary` 进入 `vocab-seed.tsv`，用于 `seed.lx` 的
    字级读音（这也是 `seed.lx` 以 `MIT AND Unicode-3.0` 组合许可分发的原因）。
  - `pinyin.txt` —— 只用于 `base.lx` 词表的字级读音回退（`lx-build import-rime
    --char-fallback`），当 rime-wanxiang 字表缺失读音时补齐。
- 说明：本目录的 `LICENSE` 文件是 mozillazg 对该仓库聚合代码/数据的 MIT 许可声明；
  `kTGHZ2013.txt` / `kMandarin_8105.txt` 的实际版权人是 Unicode, Inc.（Unihan），不受
  这份 MIT 许可约束，二者的许可关系在 `Makefile` 的 `--license "MIT AND Unicode-3.0"`
  中体现。
