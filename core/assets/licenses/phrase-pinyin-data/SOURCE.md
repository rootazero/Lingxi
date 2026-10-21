# phrase-pinyin-data

- 上游：https://github.com/mozillazg/phrase-pinyin-data
- 钉死版本：commit `cee0ed6e6e4898580cafd2bd5e3723e20b214aa0`
- 许可：MIT（依据：仓库 `LICENSE` 文件，2026-09-20 从
  `https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/cee0ed6e6e4898580cafd2bd5e3723e20b214aa0/LICENSE`
  取得，见本目录 `LICENSE`）
- 取用范围：只用 `pinyin.txt`（短语读音）。经 `lx-build import-seed --phrases` 进入
  `vocab-seed.tsv`，经 `lx-build import-rime --phrases` 在为 rime-wanxiang 无注音词推音时
  优先于按字笛卡尔积。**不使用** `large_pinyin.txt`。
- 说明：`large_pinyin.txt` 内含 CC-CEDICT（CC-BY-SA）的内容，许可与仓库自身的 MIT
  声明不一致，为避免许可混杂本项目不引用该文件，只取 `pinyin.txt`。
