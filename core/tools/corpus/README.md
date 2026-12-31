# corpus

语料流水线：下载（HF 数据集按 revision、git 仓库按 commit）、OpenCC 繁转简、切句、过滤、去重、留出。
语料清洗产出纯文本，离线发现另产出待审词表和审计清单。切词、统计、打包见 `core/tools/lx-build`，构建入口为 [core/Makefile](../../Makefile)。

在仓库根目录先构建 `lx-build`，再运行测试。测试优先读取 `LXB` 指定的工具，其次读取
`$CARGO_TARGET_DIR/debug/lx-build`，默认使用 `core/target/debug/lx-build`。覆盖路径时请使用绝对路径。

```bash
bash apple/Scripts/cargo-guarded.sh cargo build --locked -p lx-build
uv run --directory core/tools/corpus pytest -q
uv run --directory core/tools/corpus python -m corpus.cli download --sources sources.toml --raw ../../data/raw
```

`sources.toml` 是唯一的版本来源；改它就是换数据。

## 准确性评测与冻结（2026-12-31 修订）

`corpus.accuracy_matrix` 的冻结清单记录样本和评分脚本的摘要。修改 `accuracy_matrix.py` 或
`candidate_quality.py` 后，保留旧清单及其原始证据。新一轮评测须在调参前用已审核的来源分组、
独立验收样本和预定种子执行 `python -m corpus.accuracy_matrix rows.json --seed SEED`，将输出另存为新版清单。
两侧均按该版本生成证据并用 `--assess` 配对，禁止回填旧清单、替换摘要或将开发样本转入验收。

使用默认构建路径时，在 `core/tools/corpus` 下执行
`python -m corpus.accuracy_matrix --assess baseline.json candidate.json manifest.json --lx-build ../../target/debug/lx-build`。
程序逐方案调用 `lx-build syllable-table --scheme 方案名`，命令失败、空表或格式错误均停止。
直接调用 `assess(baseline, candidate, manifest, tables)` 时，用 `syllable_tables(lx_build)` 从独立工具取表，禁止从两侧报告取表。

验收行按冻结音节拼接全拼并核对全拼规范键。全拼实际按键须等于全拼，七种双拼实际按键须逐键匹配各自的编码，
小鹤还须核对小鹤规范键。缺表、缺音节、跳过的验收行均拒绝。留出集没有相应的冻结音节，沿用配对和分数检查。
验收只核对正向编码，不反解同键音节（如小鹤的 `lo` 与 `luo`），无法验证报告中的「已评测」状态是否属实。
评测报告不含加载时的词库摘要，评测后同时替换文件和声明无法发现。`focus` 回放行不含词库文件身份。

### 离线发现与词库对照

`lexicon discover` 使用同版评分脚本、样本和冻结清单，要求全新的输出目录。来源、版本、权限及摘要须符合
[用途清单](sources.toml)。发现结果不自动进入词库。审核后才可在隔离的 `DATA` 目录下通过 `APPROVED_VOCAB`
显式加入相对路径。`python -m corpus.accuracy_matrix --ablation ROOT` 可核对 `control`、`name`、`work`、`both`
四组已生成的评测报告。机器上的文件和统计不能代替独立验收样本。
参见[开发实验、逐项分母和复算命令](../../../docs/eval/2026-12-29-dictionary-accuracy.md)。

## 词表转换（lexicon）

把下载好的原始词表转成「去重 + 分类」的 TSV：两列 `text<TAB>categories`，UTF-8 / LF / 无表头，按 `text` 的 UTF-8 字节序排序。一个词只出现一次，并携带它命中的全部类别。

```bash
# 中文领域词表（THUOCL）：<raw>/thuocl/data/THUOCL_*.txt，丢弃 DF 值
uv run --directory tools/corpus python -m corpus.cli lexicon thuocl \
  --raw ../../data/raw --out ../../data/lexicon/thuocl.tsv --report ../../data/lexicon/thuocl.md

# 英文词表（ESDB + CSpell + typos）：默认产出 english-resource-v2（带版本头六列）
uv run --directory tools/corpus python -m corpus.cli lexicon english \
  --raw ../../data/raw --out ../../data/lexicon/english-words.tsv \
  --typos-out ../../data/lexicon/english-typos.tsv --report ../../data/lexicon/english.md

# 只在对照旧的两列解析器时才需要历史布局
uv run --directory tools/corpus python -m corpus.cli lexicon english \
  --raw ../../data/raw --out ../../data/lexicon/english-words-v1.tsv --format v1
```

类别：THUOCL 用文件名（`it` / `caijing` / `chengyu` / `diming` / `lishimingren` / `poem` / `medical` / `food` / `law` / `car` / `animal`）；英文用 `esdb-<size>`、`cspell-software-terms`、`typos-english`、`typos-correct`、`typos-allowed`。`--report` 输出逐文件行数、拒收原因与类别直方图。`english-typos.tsv` 为 `typo<TAB>correct` 纠正对表。

### 英文资源格式 `--format`

| 值 | 布局 | 谁在读 |
| --- | --- | --- |
| `v2`（默认） | 版本头 + 六列（见下） | Rust `EnglishIndex`；宿主 `EnglishLexicon`（缺头 / 未知版本走空资源回退） |
| `v1` | 两列 `词形<TAB>类别`，无版本头 | 仅旧的两列解析器；`--format v1` 对照用 |

`v2` 的首行是版本头（单行 ASCII、**不含 TAB**，旧的两列解析器会整行跳过而不是误读成词条）：

```text
# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories
```

六列语义：

| 列 | 内容 |
| --- | --- |
| `key` | 查询键：词形的 ASCII 小写折叠，唯一、按字节序排序，只允许 `[a-z0-9'.-]`、字母/数字开头、含字母、≤ 128 字节 |
| `display` | canonical 词形：同一折叠键的多个大小写变体里，按 `ESDB > CSpell > typos-correct > typos-english > typos-allowed` 取优先级最高者 |
| `frequency_milli` | 频率列。真实频率源未审计前固定为哨兵 `-`，**不是**测量词频 |
| `frequency_source` | 频率来源。未审计时固定为 `rank-fallback`，下游只能按 `categories` 派生 rank |
| `provenance` | 上游数据集 id，封闭集合 `esdb` / `cspell-software-terms` / `typos`（与 `core/dictionaries.toml` 的 `sources` 一致），用于许可证审计对账 |
| `categories` | 类别清单，与 `v1` 的第二列相同 |

生成端会按 `MAX_ENGLISH_ENTRIES = 250_000`、`MAX_ENGLISH_FILE_BYTES = 16 MiB`、`MAX_ENGLISH_WORD_BYTES = 128` 先一步拒绝超限资源（与计划 Phase 1 要交给 Rust 加载器的上限同名同值），并丢弃非 ASCII / 非法字符 / 超长词条并计入报告，避免产出宿主会整层丢弃的资源。未登记的类别直接报错，不做字符串猜测。

默认是 `v2`：Rust `EnglishIndex` 与宿主的 Swift `EnglishLexicon` 都已支持版本头（后者对缺头 / 未知版本走空资源回退，不会静默误读）。`v1` 只作为 `--format v1` 的逃生舱，用于对照旧的两列解析器。频率列仍是哨兵 `-` / `rank-fallback`：真实频率源（wordfreq）审计未通过，默认只出 rank-fallback，下游只能按类别派生 rank，见 `docs/data/reports/2026-10-24-wordfreq-frequency-source-audit.md`。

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
