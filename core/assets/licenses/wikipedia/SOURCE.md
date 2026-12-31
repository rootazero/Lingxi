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

## 2026-12-29 修订 · 发现和本地训练

上文记录原有统计配方。新流程仅使用 `20231101.zh` 固定版本的六个原始 train 分片，
按 `sources.toml` 的 `[wikipedia.accuracy]` 和 `[wikipedia.sha256]` 核准用途和内容。

- [固定版本数据集卡](https://huggingface.co/datasets/wikimedia/wikipedia/blob/b04c8d1ceb2f5cd4588862100d08de323dccfbaa/README.md)
  列 CC BY-SA 3.0 和 GFDL，也注明部分文本仅有 CC 许可。
- [维基媒体使用条款](https://foundation.wikimedia.org/wiki/Policy:Terms_of_Use) 2023-06-07
  生效后，新贡献采用 CC BY-SA 4.0 和 GFDL。依 Meta 的 CC 4.0 FAQ，生效后编辑过的页面
  适用 4.0，之前的修订仍为 3.0。[转储许可说明](https://dumps.wikimedia.org/legal.html)
  现列 4.0。本快照缺少逐页末次编辑时间，按 3.0、4.0 逐页混合处理，走 CC 许可路径。
- 允许本地提取专名及作品类型组合、简化与切句去重、本地训练和独立包试构建。
  [3.0 第 4(b)(ii) 条](https://creativecommons.org/licenses/by-sa/3.0/legalcode)
  允许改编物采用相同许可要素的后续版本。保守地把权重视作改编物，拟按
  [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/legalcode) 第 3 节履约。
  该判断不改变原始文本许可。权重对外分发没有获批。
- 本地包须署名 Wikipedia contributors，保留快照、来源链接、页面来源和历史
  （可用 `https://zh.wikipedia.org/?curid=` 加原始文档 ID 定位），注明简化、过滤、
  聚合或训练等变更，附适用许可全文与 NOTICE，按相同条件共享，不增加法律或技术限制。
  不发布训练语句。原有 NOTICE 和本目录现有两份许可不足以覆盖新增分发用途。
