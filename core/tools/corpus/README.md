# corpus

语料流水线：下载（HF 数据集按 revision、git 仓库按 commit）、OpenCC 繁转简、切句、过滤、去重、留出。
只产出纯文本；切词、统计、打包在 `tools/lx-build`。入口是仓库根的 `Makefile`。

```bash
uv run --directory tools/corpus pytest -q
uv run --directory tools/corpus python -m corpus.cli download --sources sources.toml --raw ../../data/raw
```

`sources.toml` 是唯一的版本来源；改它就是换数据。

## 词表转换（lexicon）

把下载好的原始词表转成「去重 + 分类」的 TSV：两列 `text<TAB>categories`，UTF-8 / LF / 无表头，按 `text` 的 UTF-8 字节序排序。一个词只出现一次，并携带它命中的全部类别。

```bash
# 中文领域词表（THUOCL）：<raw>/thuocl/data/THUOCL_*.txt，丢弃 DF 值
uv run --directory tools/corpus python -m corpus.cli lexicon thuocl \
  --raw ../../data/raw --out ../../data/lexicon/thuocl.tsv --report ../../data/lexicon/thuocl.md

# 英文词表（ESDB + CSpell + typos）
uv run --directory tools/corpus python -m corpus.cli lexicon english \
  --raw ../../data/raw --out ../../data/lexicon/english-words.tsv \
  --typos-out ../../data/lexicon/english-typos.tsv --report ../../data/lexicon/english.md
```

类别：THUOCL 用文件名（`it` / `caijing` / `chengyu` / `diming` / `lishimingren` / `poem` / `medical` / `food` / `law` / `car` / `animal`）；英文用 `esdb-<size>`、`cspell-software-terms`、`typos-english`、`typos-correct`、`typos-allowed`。`--report` 输出逐文件行数、拒收原因与类别直方图。`english-typos.tsv` 为 `typo<TAB>correct` 纠正对表。

## 下载来源的两种取法

`sources.toml` 的 `kind` 有三种：

- `hf` —— HuggingFace 数据集（`repo` + `revision` + `files`）
- `git` —— git 仓库（`url` + `revision`），浅克隆到指定 commit
- `raw` —— 散文件直链（`url` + `files` + 逐文件 `sha256`），用于「只取仓库里某几个文件、不必克隆整仓」的场景（例如 CSpell 的 `software-terms` 子目录）。下载后写 `SHA256SUMS` 清单，校验不过直接失败；`.lingxi-revision` 指纹含 url + files + sha256，指纹没变就跳过重下。

## 策略校验（check-policy）

`check-policy` 只读仓库里的静态文件（不联网、不读 `data/` 下的产物），校验「注册表 ↔ Makefile ↔ sources.toml ↔ 许可目录」的一致性，10 项检查：

```bash
uv run --directory tools/corpus python -m corpus.cli check-policy --core-dir core
make -C core check-policy
```

检查项清单与判定口径见 `docs/governance/dictionary-management.md` §6.1；新增词库来源或改注册表后必须跑通。
