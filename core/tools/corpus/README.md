# lingxi-corpus

语料流水线：下载（HF 数据集按 revision、git 仓库按 commit）、OpenCC 繁转简、切句、过滤、去重、留出。
只产出纯文本；切词、统计、打包在 `tools/lx-build`。入口是仓库根的 `Makefile`。

```bash
uv run --directory tools/corpus pytest -q
uv run --directory tools/corpus python -m lingxi_corpus.cli download --sources sources.toml --raw ../../data/raw
```

`sources.toml` 是唯一的版本来源；改它就是换数据。
