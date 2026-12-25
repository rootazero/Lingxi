# Chinese Wikipedia (via wikimedia/wikipedia on Hugging Face)

- 上游：https://huggingface.co/datasets/wikimedia/wikipedia（目录 `20231101.zh`，6 个
  parquet 分片，见 `tools/corpus/sources.toml`）
- 钉死版本：HF revision `b04c8d1ceb2f5cd4588862100d08de323dccfbaa`
- 许可：`CC-BY-SA-3.0 AND GFDL-1.3-or-later`（依据：`tools/corpus/sources.toml` 记录的
  维基百科内容双许可惯例）。本目录附两份全文：`LICENSE-CC-BY-SA-3.0.txt`（2026-09-20 取自
  `https://creativecommons.org/licenses/by-sa/3.0/legalcode.txt`）和 `LICENSE-GFDL-1.3.txt`
  （2026-12-25 取自 SPDX `license-list-data` 的 `text/GFDL-1.3-or-later.txt`）。
- 取用范围：只进入 `base.lx` 的统计计数（`lx-build count`，unigram/bigram 语言模型），
  不复制原文词条或整句进产物。
- 说明：`base.lx` 整体按 `core/dictionaries.toml` 登记的许可分发，其中含
  `CC-BY-SA-3.0 AND GFDL-1.3-or-later`（2026-12-25 修订；早期以 GPL-3.0-only 分发的说法已
  作废）。`base.lx` 的 NOTICE（`data/out/NOTICE-base.txt`）对维基百科贡献者署名，并附
  上述两份全文。
