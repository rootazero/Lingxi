# Chinese Wikipedia (via wikimedia/wikipedia on Hugging Face)

- 上游：https://huggingface.co/datasets/wikimedia/wikipedia（目录 `20231101.zh`，6 个
  parquet 分片，见 `tools/corpus/sources.toml`）
- 钉死版本：HF revision `b04c8d1ceb2f5cd4588862100d08de323dccfbaa`
- 许可：`CC-BY-SA-3.0 AND GFDL-1.3-or-later`（依据：`tools/corpus/sources.toml` 记录的
  维基百科内容双许可惯例）。本目录只取到了 CC-BY-SA-3.0 的法律文本（2026-09-20 从
  `https://creativecommons.org/licenses/by-sa/3.0/legalcode.txt` 取得，见本目录
  `LICENSE-CC-BY-SA-3.0.txt`）；本任务范围不包含抓取 GFDL 全文，未获取，如实记录。
- 取用范围：只进入 `base.lx` 的统计计数（`lx-build count`，unigram/bigram 语言模型），
  不复制原文词条或整句进产物。
- 说明：CC-BY-SA 3.0 → GPLv3 的单向兼容规则只对 CC-BY-SA **4.0** 成立，3.0 版本文本
  本身不会被复制进 `base.lx`（`base.lx` 以 GPL-3.0-only 分发），只有从维基百科语料统计
  出的词频/语言模型数字进入产物，因此不构成许可冲突。`base.lx` 的 NOTICE
  （`data/out/NOTICE-base.txt`，由 `lx-build pack --notice` 生成）中对维基百科贡献者
  署名。
