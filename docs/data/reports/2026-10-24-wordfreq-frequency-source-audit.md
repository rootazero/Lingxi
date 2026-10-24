# wordfreq 作为英语频率源的可再分发审计（2026-10-24）

> 本文是工程合规取证记录，**不构成法律意见**。审计对象是 `rspeer/wordfreq` 是否能作为
> `docs/superpowers/plans/2026-10-24-unified-english-frequency-refactor.md` Phase 0 所要的
> 「可再分发的真实英语频率源」，把 `zipf_frequency` 写进 `english-resource-v2` 的
> `frequency_milli` 并把 `frequency_source` 标为 `wordfreq`。

## 0. 结论

**BLOCKED：不接生产流水线。** 保留 `frequency_source=rank-fallback` 默认路径不变。

阻塞由三个彼此独立的条件构成，任一未解除都不能落地：

| 编号 | 阻塞点 | 性质 |
| --- | --- | --- |
| B1 | 上游**明确拒绝**「把频率数据转成 CSV/表格」这一变换；数据为 CC BY-SA 4.0，而我们仓库的 `english-words` 实际打进安装包 | 许可/治理 |
| B2 | `sources.toml` + `corpus/download.py` 没有 PyPI 来源类型、无法钉死 sha256，converter gate 要求**只读 `data/raw/` 离线复跑** | 工程下载契约 |
| B3 | 覆盖与语义缺口（连字符/撇号/产品名 key 缺失、缺失值语义、与中文计数不可比）未定义，先接线等于**偷偷声称真实词频** | 产品语义 |

其中 B1 的措辞是上游自己写出来的，不是我们的推断（见 §4）。

本次改动只有：本审计文档 + 一个把「当前只能出 rank-fallback」钉死的回归测试与 fixture +
计划文档 Phase 0 的一行指针。**没有**改 `english.py`、`core/Makefile`、`dictionaries.toml`、
`sources.toml`、`pyproject.toml`/`uv.lock`。

## 1. 取证对象与指纹

| 项目 | 值 |
| --- | --- |
| PyPI 最新版本 | `wordfreq` 3.1.1（`requires_python >=3.8,<4`） |
| wheel | `wordfreq-3.1.1-py3-none-any.whl`，56,834,549 B |
| sdist | `wordfreq-3.1.1.tar.gz`，56,846,562 B |
| sdist sha256 | `7943098975f25c2a70e1151ee5a62083b14a5f86f6cc5703cc9526f716ceb408` |
| `LICENSE.txt` sha256 | `8990c551671a51765c4dfe9428f3e1d58dc327f49aca346a32d28cc0fcc7aa88`（675 B） |
| `README.md` sha256 | `0f1db058e1df2e6bda2db5d0ea851a7111d2390ec16a9939d971ef53ea24f684`（27,642 B） |
| PyPI 元数据 `info.license` | `'Apache-2.0'` |

取证路径：`https://raw.githubusercontent.com/rspeer/wordfreq/master/{LICENSE.txt,README.md}`
（master 分支，**未钉死提交**，见 §5 说明）；sdist 来自 PyPI，解包后逐条列出 80 个条目。

本机 `core/tools/corpus/.venv` **未安装** wordfreq（`import wordfreq` → `ModuleNotFoundError`），
所以本文不含任何运行时行为取证（见 §7 的「未验证」清单）。

## 2. 代码许可：Apache-2.0（可用，但不是障碍点）

`LICENSE.txt` 全文为 Apache-2.0 标准样板，末尾追加两句原文：

```
This license applies to the code only. See NOTICE.md for particular details
about the licensing of the code and the data.
```

即：代码 Apache-2.0，**数据不在这份许可覆盖范围内**，另行约定。

## 3. 数据许可：CC BY-SA 4.0

`README.md` §License（第 460 行起）原文：

```
`wordfreq` is freely redistributable under the Apache license (see
`LICENSE.txt`), and it includes data files that may be
redistributed under a Creative Commons Attribution-ShareAlike 4.0
license (<https://creativecommons.org/licenses/by-sa/4.0/>).
```

数据是**多来源合并**的，README 随后逐条列出义务：

- Google Books Ngrams / Syntactic Ngrams：「may be freely used for any purpose, although
  acknowledgement of Google Books Ngram Viewer as the source ... would be appreciated.」
- CC 授权来源：The Leeds Internet Corpus、Wikipedia、ParaCrawl。
- OPUS OpenSubtitles 2018：「may be used with attribution to OpenSubtitles」。
- SUBTLEX-US/UK/CH/DE/NL：作者邮件授权，条件是
  「Wordfreq and code derived from it must credit the SUBTLEX authors」
  「It must remain clear that SUBTLEX is freely available data」，
  并注明「These terms are similar to the Creative Commons Attribution-ShareAlike license」。
- Twitter 流式 API 统计（Twitter Developer Agreement & Policy）。

结论：即使只取 `zipf_frequency` 一个数，它也是**上列所有语料合并后的派生统计**，
署名义务必须随派生数据一起传播，无法只保留 Apache-2.0 部分。

## 4. 决定性证据：上游明确拒绝这种变换

`README.md` 第 510 行起的章节标题与正文原文：

```
## Can I convert wordfreq to a more convenient form for my purposes, like a CSV file?

No. The CSV format does not have any space for attribution or license
information, and therefore does not follow the CC-By-SA license. Even if you
tried to include the proper attribution in a header or in another file, someone
would likely just strip it out.

wordfreq isn't particularly separable from its code, anyway. It depends on its
normalization and word segmentation process, which is implemented in Python
code, to give appropriate results.

A reasonable way to transform wordfreq would be to port the library to another
programming language, with all credits included and packaged in the usual way
for that language.
```

我们要做的事与这段拒绝**逐字对得上**：把 `zipf_frequency` 结果写成 `english-words.tsv` 的
一列（本质就是 CSV/TSV 形式的频率表），而且该文件会被 `apple/macos/Scripts/build-input-method.sh:272`
`cp` 进 app 包，使用者拿到的是剥离了署名上下文的裸表格。

上游给出的唯一「合理变换」是**移植整个库并保留完整署名**，那与「构建期跑一次
`wordfreq.zipf_frequency` 抽出一列」是两回事。

## 5. NOTICE 缺口：`LICENSE.txt` 指向的文件不分发

- sdist 3.1.1 共 80 个条目，构成为 `wordfreq-3.1.1/{LICENSE.txt, README.md, pyproject.toml,
  wordfreq/*.py, wordfreq/data/{_chinese_mapping.msgpack.gz, jieba_zh.txt, jieba_zh_orig.txt,
  large_*.msgpack.gz, small_*.msgpack.gz}}`——**不含任何 `NOTICE*` 文件**。
- 以下 URL 均返回 404：`raw.githubusercontent.com/rspeer/wordfreq/master/NOTICE.txt`、
  `.../master/NOTICE.md`、`.../v3.1.1/NOTICE.md`。
- `.../v3.1.1/LICENSE.txt` 与 `.../v3.1.1/README.md` 也 404（该 tag 路径不存在；只有 master 可取），
  因此 §1/§2/§3 的证据来自**分支快照而非发布 tag**。GitHub API 未认证访问被限流，
  未能枚举 tag 列表。

后果：`LICENSE.txt` 让我们「See NOTICE.md」，而 NOTICE.md 不在发布物里。
要么这是一处上游遗漏（需向其确认），要么署名细节只存在于仓库历史中。
无论哪种，我们**无法引用一份权威的、可随产品分发的义务清单**。

## 6. 与仓库治理的冲突

### B1 许可 / 交付方式

- `core/dictionaries.toml` 中 `[[asset]] id = "english-words"`：`license = "MIT"`，
  `delivery = "asset"`，`notice = ["esdb","cspell-software-terms","typos"]`，`size_limit = 0`。
- 但 `core/Makefile:172-178`（`english-pack`）把 `$(GEN)/english-words.tsv` 拷到 `$(OUT)/`，
  `apple/macos/Scripts/build-input-method.sh:272` 再拷进 `Contents/Resources/`，
  `apple/macos/Scripts/verify-navigation-bundle.sh:334,415` 对它的 sha256 做校验。
  **实际交付方式等同于打进安装包**，而 `docs/governance/dictionary-management.md` §1.1
  仍写「仅数据资产，不打包（`asset`）」——该表已 stale。
- `docs/governance/licensing-redlines.md`「安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方
  服务器下载」，即**share-alike 数据只允许走 `download` 交付**。把 CC BY-SA 4.0 的派生频率
  打进安装包，等于把 share-alike 义务压到整个 app 分发物上。
- `core/dictionaries.toml` 头注释要求「整体许可按最严格者收敛」→ 一旦引入，`english-words`
  必须收敛为 `MIT AND CC-BY-SA-4.0`，并且需要在安装包内新增英语 NOTICE 汇总
  （今天只有 `NOTICE-seed.txt`，没有任何英语 NOTICE）。
- 机器护栏不存在：`core/tools/corpus/corpus/policy.py` 的
  `COPYLEFT_KEYWORDS = ("GPL", "AGPL", "LGPL", "SSPL")` **不含 CC-BY-SA**，
  `NOTICE_VAR_BY_DICTIONARY` 也只覆盖 basic/category/comprehensive/domain。
  也就是说这类引入不会被现有 check 拦住，只能靠人工审计——这正是本文存在的理由。

### B2 下载与可复现契约

- `core/tools/corpus/sources.toml` 现在只有 `hf` / `git` / `raw` 三类来源；`corpus/download.py`
  的分支也只有 `if source.kind == "hf": ... elif source.kind == "git":`。
  **没有 PyPI/wheel/sdist 类型，也就没有 sha256 钉死机制**。
- `docs/governance/dictionary-management.md` §3 步骤 3 明确「版本钉死只通过 `sources.toml`」；
  步骤 5 的 converter gate 要求「确定性、**可离线复跑（只读 `data/raw/`，不联网）**、有 pytest 覆盖」。
  现方案需要在构建期 `import wordfreq` 现场调用 `zipf_frequency`，与「只读 `data/raw/`」冲突。
- 代价：wordfreq 自身运行时依赖 `langcodes`、`msgpack`、`regex`，载荷 56.8 MB（sdist）；
  放进 corpus 工具链会同时污染 `pyproject.toml`/`uv.lock` 与 CI 缓存。

### B3 覆盖与语义缺口

- wordfreq 是**语料统计**结果，不保证覆盖我们 key 空间的形态：连字符词、撇号词、
  产品名/术语（cspell-software-terms）、`typos-allowed` 类专有词，很可能缺席或只有
  平滑后的地板值。上述配置里 `key` 允许 `^[a-z0-9][a-z0-9'.-]*$`，比 wordfreq 的词表宽。
- 缺失值该写什么（`-`？地板值？）尚未定义。v2 现在的约定是
  `frequency_milli == "-"` ⇔ `frequency_source == "rank-fallback"`（Rust 侧
  `FrequencySourceMismatch` 校验）。如果实测源只覆盖一部分 key，就必须新增
  「部分实测 + 部分 fallback」的混合资源语义，否则要么伪造成地板值，要么整表退回 fallback。
- wordfreq 的 zipf 值经过跨语料平滑，与我们中文词频的计数口径不可比；
  `docs/superpowers/plans/2026-10-24-unified-english-frequency-refactor.md` 里的
  `clamp((zipf_milli / 1000 - 9) * ln(10), -20, 0)` 与 `ENGLISH_SOURCE_PENALTY = -3.0`
  只在「英语内部排序」意义上成立，不能当作跨语言可比分数使用。

## 7. 未验证清单（诚实标注）

- **未做**覆盖率实测：本机没有安装 wordfreq，也没有跑过 `zipf_frequency`，因此
  「多少比例的现有 key 能拿到非地板值」是未知数（未验证）。
- **未验证** wordfreq 对未登录词返回 0.0 还是其它地板值、`zipf_frequency` 的具体截断行为。
- **未验证**上游是否愿意为「只要一列频率 + 完整署名文件」的用法单独授权（未联系作者）。
- **未验证** NOTICE.md 是遗漏还是仅存在于 git 历史（GitHub API 限流，未枚举 tag）。
- **未验证** CC BY-SA 4.0 义务在我们「安装包 + 首启下载 `base.lx`」混合交付模型下的确切边界。

## 8. 解除阻塞的条件

要重新开启这条路径，至少需要同时满足：

1. 拿到上游对「抽取一列频率并随产品分发」的**书面许可**，或拿到可随安装包分发的权威
   NOTICE/署名清单（两者都要能对应到 §4 的拒绝段落被解除）。
2. `sources.toml` 增加可钉死的 PyPI 来源类型（含 sha256）且 `corpus/download.py` 落地该分支，
   或者改为「先把上游数据落到 `data/raw/`，再由离线 converter 读取」——后者更符合现有 gate。
3. 明确实测/缺失混合语义（`frequency_source` 是否新增 `wordfreq`、部分缺失如何表达），
   并同步 Rust `EnglishIndex` 的配对校验、`dictionaries.toml` 的 `license` 收敛与安装包英语 NOTICE。
4. 覆盖率与地板值用真实数据实测并记录（见 §7）。
5. 把 CC-BY-SA 类 share-alike 加入 `policy.py` 的机器护栏，避免同类引入再次绕过 check。

在此之前，Phase 0 的既定退路生效：**保留 category rank 作为明确标记的临时 fallback**，
`frequency_source` 只允许 `rank-fallback`，不得声称真实词频。

## 9. 本次改动范围

- 新增本文档。
- 新增 `core/tools/corpus/tests/fixtures/wordfreq-v2-measured-sample.tsv`：
  **合成**样例（不含任何 wordfreq 原始数据，避免审计对象本身被再分发），
  用于固定「若将来接线，v2 行会长什么样」以及「当前流水线不得产出这种行」。
- 新增回归测试 `test_v2_frequency_source_stays_rank_fallback_until_wordfreq_unblocks`
  与 `test_english_words_asset_license_still_blocks_measured_frequency`，
  把「默认只出 rank-fallback」和「english-words 仍是 MIT/asset」钉死。
- `docs/superpowers/plans/2026-10-24-unified-english-frequency-refactor.md` Phase 0 增加一行指针。
- **未改动**：`english.py`、`core/Makefile`、`dictionaries.toml`、`sources.toml`、
  `pyproject.toml`、`uv.lock`、任何 Rust/Swift 代码。
