# FineWeb-2（中文网页语料）

- 上游：Hugging Face 数据集 `HuggingFaceFW/fineweb-2`，子集 `cmn_Hani`（简繁中文）。
- 钉死版本：HF revision `af9c13333eb981300149d5ca60a8e9d659b276b9`；只取一个分片
  `data/cmn_Hani/train/000_00000.parquet`（1,973,000 篇网页，4,841,624,662 B，
  LFS sha256 `3e43fefabc3ee500f9874655ece1776f96b81568cf33e0a6376835425ce42598`），
  见 `tools/corpus/sources.toml`。
- 许可：Open Data Commons Attribution License (ODC-By) v1.0。依据：2026-12-16 核验
  `https://huggingface.co/datasets/HuggingFaceFW/fineweb-2/resolve/af9c13333eb981300149d5ca60a8e9d659b276b9/README.md`，
  frontmatter `license: odc-by`；正文写明「The use of this dataset is also subject to
  CommonCrawl's Terms of Use」（https://commoncrawl.org/terms-of-use）。
- 本目录 `LICENSE-ODC-By-1.0.txt` 取自 2026-12-16 的
  `https://opendatacommons.org/licenses/by/odc_by_1.0_public_text.txt`
  （sha256 `11a6d83734845ad09d809667aa219857a5b985b28c258a2eebf5677668a6bd3b`）。
- 取用范围：清洗成一行一句的 `data/corpus/web.txt` 后，只经 `lx-build count --bigram-corpus`
  进入 `base.lx` 的词间转移（bigram）统计。一元词频、词表与读音都不用它；原句不进入产物。
- 为什么只进 bigram：与只用维基 + LCCC 相比，网页语料的一元频率会把常见拼音的单词首选
  推向网页高频词（词召回 dev 93.83% → 93.00%）；只取转移统计时，8 种输入方案 × 3 个
  手写评测集首选总数 1856 → 1936，词召回不退（见 `docs/eval/2026-12-16-web-bigram-base.md`）。
