# Unicode License v3

- 上游：https://www.unicode.org/license.txt
- 取得：2026-09-20，直接从上面的 URL 下载原文，逐字保存为本目录 `LICENSE`
- 许可：Unicode License v3，SPDX 标识符 `Unicode-3.0`
- 覆盖范围：pinyin-data 的 `kTGHZ2013.txt`、`kMandarin_8105.txt` 两个文件——它们的内容
  来自 Unihan 数据库，版权与许可遵循 Unicode 使用条款（不是 pinyin-data 仓库本身的
  MIT 许可覆盖的对象，见 `assets/licenses/pinyin-data/SOURCE.md` 的说明）。这两个文件
  经 `lx-build import-seed --tghz --primary` 进入 `vocab-seed.tsv`，是 `seed.lx` 字级
  读音的来源之一，这也是 `Makefile` 里 `seed` 目标以 `--license "MIT AND Unicode-3.0"`
  组合许可分发 `seed.lx` 的原因。
