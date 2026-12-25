# base.lx / seed.lx / category.lx 构建配方

现行 App 词库独立分发。基础与扩展的下载、选择与加载以[平台资源契约](../architecture/platform-boundary.md#资源契约)为准。本文保留原三层配方的历史背景。

本文是 spec §9.4 要求的合规包：任何人按这里的步骤能从钉死的输入复现同一个 `build_id`。

## 三本词库的层级（嵌套）

三层是**嵌套**关系，不是并列的三本独立词库：

```
基础词库 basic ⊂ 类别词库 category ⊂ 大而全词库 comprehensive
```

架构口径（用户拍板）：**灵犀维护一个不断优化的基础词库，其它所有词库都是在此基础上的扩充**；基础词库**允许用户替换**。因此任何一层的词条集合都必须包含基础词库的全部词条。

| 层级 id（META `name`） | 产物 | 中文名 | 词条构成 | 许可 | 分发 |
|---|---|---|---|---|---|
| `basic` | `seed.lx` | 基础词库 | pinyin-data（kTGHZ2013 / kMandarin_8105）+ phrase-pinyin-data，实测 55,679 条词条 / 55,205 词形 | MIT AND Unicode-3.0 | 随安装包内分发（允许用户替换） |
| `category` | `category.lx` | 类别词库 | **基础词库 + THUOCL 领域类别词**（MIT）：基础 55,205 词形 + 约 140,901 个基础词库没有的类别词 | MIT AND Unicode-3.0 | 数据层，当前引擎不加载 |
| `comprehensive` | `base.lx` | 大而全词库 | **rime-wanxiang 全量词 + 基础词库 + 类别词** = 1,630,244 + 9,030 + 84,986 ≈ 1,724,260 条 | CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0 | 不进包，宿主首启下载 |

文件名 `seed.lx` / `category.lx` / `base.lx` 是 macOS 宿主与下载契约的一部分，**不随层级改名**；层级只体现在 `.lx` META 的 `name`（以及 `display-name` / `description`）里。

### 为什么大而全要 merge 基础词库

rime-wanxiang 词表（1,630,244 条 / 1,624,223 词形）并不覆盖基础词库：基础词库 55,205 词形里**有 9,030 个 rime-wanxiang 没有**。如果大而全只 = 万象词表 ∪ 类别词，这 9,030 个基础词就会在大而全里消失——与「其它词库都是基础词库的扩充」直接矛盾。

所以大而全分两步建：

1. `merge-vocab --base vocab-rime.tsv --add vocab-basic.tsv` → `vocab-comprehensive.tsv`：**base 赢**，base 的行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条（同一 `text` 的多条读音整组追加/整组丢弃）。这一步补进那 9,030 个基础独有词。
2. `import-lexicon --vocab vocab-comprehensive.tsv --words thuocl-words.tsv` → `vocab-base.tsv`：再并入 THUOCL 类别词。

### 类别层的去重基准是基础词库

类别层的去重基准是**基础词库**，不是万象词表：

```
import-lexicon --vocab vocab-basic.tsv --words thuocl-words.tsv \
  --out vocab-category.tsv --out-category vocab-category-only.tsv
```

- `vocab-category.tsv` = 基础词库 + THUOCL 类别词（基础词库已有的词保留基础那一条的读音与权重，不重复添加）。
- `vocab-category-only.tsv` = **只含基础词库没有的类别词**（本次新增的那一批），仅作统计/审计用，**不打包**。
- THUOCL 原始 156,289 个唯一词形中，拼音键空间不可编码的 8,259 条已在 `core/tools/corpus/corpus/lexicon/thuocl.py` 过滤掉（3,146 条含非汉字字符、5,111 条 > 8 音节、2 条含空白），剩 148,032；与基础词库交集 7,131，所以类别层新增 ≈ 140,901。

大而全层的去重基准则是 `vocab-comprehensive.tsv`（rime-wanxiang ∪ 基础词库），THUOCL 里已在那里的词跳过、保留原读音与权重。

## 外部来源（钉死版本）

全部版本以 `core/tools/corpus/sources.toml` 为准；改那里必须同步改本节（本文件开头的硬规则）。

| 来源 | 版本 | 许可 | 用途 |
|---|---|---|---|
| `wikipedia` | `20231101.zh@b04c8d1c` | CC-BY-SA-3.0 AND GFDL-1.3-or-later | 语料 |
| `lccc` | `base@5bd582fa` | MIT | 语料 |
| `rime-wanxiang` | `242d79e8`（tag `v18.1.4`） | CC-BY-4.0 | 大而全词表 `base.lx` 与全宽松变体 `base-wx.lx` 的全量词条（见「万象变体」一节） |
| `pinyin-data` | `923b108d` | MIT | 逐字读音 |
| `phrase-pinyin-data` | `cee0ed6e` | MIT | 整词读音 |
| `thuocl` | `a30ce79d` | MIT | 类别词库与大而全词库的领域类别词（新增） |

英文词表来源（`esdb` / `typos` / `cspell-software-terms`，见 `sources.toml`）只产出数据资产
`english-words.tsv` / `english-typos.tsv`，**不进任何 `.lx`**：`.lx` 的键空间只有 414 个
无声调拼音音节，没有容纳英文词的键空间。

## 前置
- Rust 1.101.0（`rust-toolchain.toml`），`cargo build --release -p lx-build`
- uv ≥ 0.12，Python ≥ 3.12（uv 自动装）
- 网络：huggingface.co 与 github.com；约 2.1GB 下载
- 磁盘约 15GB，内存 16GB 以上（`count` 峰值见 report）

## 步骤
1. `make download` —— 版本全部来自 `tools/corpus/sources.toml`
2. `make corpus` —— 繁转简、切句、去重、留出 1%
3. `make lexicon` —— 聚合目标，等价于依次跑 `make lexicon-thuocl`、`make lexicon-english` 与 `make lexicon-wanxiang`（三个都可单独调用）：
   `lexicon-thuocl` → `thuocl-words.tsv`（两列 `text<TAB>categories`，已去重、已按 text 的 UTF-8 字节排序）；
   `lexicon-english` → `english-words.tsv` + `english-typos.tsv`（只作数据资产，不进 `.lx`）；
   `lexicon-wanxiang` → `wanxiang/{zi,jichu,diming}.dict.yaml`（`rime-wanxiang` 的清洗产物，见「万象变体」一节）。
   两个子命令的 `--raw` 口径一致，**都传 raw 根目录** `data/raw`：THUOCL 的文件实际落在
   `data/raw/thuocl/data/THUOCL_*.txt`，由转换器按 `<raw>/thuocl/data/` 定位；english 要同时读三个来源，同样需要根目录。
4. `make vocab` —— 五步固定顺序（词表中间产物清单见「产物」一节）：
   1. `import-seed --tghz … --primary … --phrases … --out vocab-basic.tsv`（基础词库词表）；
   2. `import-rime --dict … --out vocab-rime.tsv`（`rime-wanxiang` 清洗后的 zi / jichu / diming 三本词表）；
   3. `merge-vocab --base vocab-rime.tsv --add vocab-basic.tsv --out vocab-comprehensive.tsv --report report-merge.md`
      （大而全第 1 步：rime-wanxiang ∪ 基础词库，base 赢，只追加 `add` 里 `text` 不在 `base` 的词）；
   4. `import-lexicon --vocab vocab-comprehensive.tsv --words thuocl-words.tsv --out vocab-base.tsv`
      （大而全第 2 步：+ THUOCL 类别词）；
   5. `import-lexicon --vocab vocab-basic.tsv --words thuocl-words.tsv --out vocab-category.tsv --out-category vocab-category-only.tsv`
      （类别层：基础词库 + THUOCL 类别词；去重基准是**基础词库**）。
   `import-rime` 与 `import-lexicon` 都传 `--primary data/raw/pinyin-data/kMandarin_8105.txt`（份额默认
   0.8）：只对同一文本内并列最高先验的读音生效，按「音节与该位汉字主读音相同的位数」打分，唯一
   最高分者拿总质量的 0.8、其余并列读音均分剩下的 0.2，非并列读音不动，无唯一最高分则保留平局并
   计数（详见 `docs/data/reports/2026-09-20-base-primary.md`；`import-seed` 已带同一参数，不受
   本次改动影响）。
5. `make counts` —— 两遍一元最大概率切词统计，**三层各用各的计数字典**：
   - `counts/seed`：`vocab-basic.tsv` + 仅 LCCC → 供 `seed.lx`（宽松许可产物，不能沾维基）。
   - `counts/category`：`vocab-category.tsv` + 仅 LCCC → 供 `category.lx`。
   - `counts/base`：`vocab-base.tsv` + wiki + LCCC → 供 `base.lx`（CC-BY-SA-3.0 share-alike 层，可以用维基语料）。
   **为什么类别层不共用 `counts/base`**：维基语料的许可是 CC-BY-SA-3.0 AND GFDL-1.3-or-later
   （share-alike），维基派生的语言模型不能藏进标着 `MIT AND Unicode-3.0` 的类别词库里；
   基础层 `seed.lx` 从一开始就是只用 LCCC 的，类别层沿用同一口径。
   `category` **不单独统计**：大而全词表 `vocab-base.tsv` 已包含全部类别词，用它切词得到的
   另外，类别层**不能拿词表范围过窄的表去切词**：
   `segment` 的规则是「单字不在词表里的字是边界、二元不跨越它」，类别词表覆盖不了日常语料的
   大部分汉字，单独切会让整段语料变成 `Break`、计数≈ 0。

### 有界三字词补充实验

`filter-vocab` 可用基础库实际保留词表和同一轮单元计数，为扩展词表增加最多 65,536 个三字词条。它检查基础库无同词形、显式单一读音和最低语料计数。实验使用单独的扩展文件。常规 `make domain` 继续使用原长度筛选。 [复跑命令和验收结果](../eval/2026-12-09-dictionary-coverage-l2.md#复跑构建)

### 冻结成员后重算的实验配方

`make retained-base` 是独立的离线实验目标，不改变 `make base` 的默认语义，也不覆盖
`data/out/base.lx`。它解决一个具体的数据一致性问题：如果先用完整词表切词计数、随后在
`pack` 阶段裁掉词条，已被裁掉的长词会吞掉本应留给短词组合的文本证据。实验配方固定为：

1. 用原 `vocab-base.tsv` 和原 wiki + LCCC 计数，按选择参数运行 `pack --retained-vocab-out`；
2. 从这次选择得到的五列词表导出冻结成员（文本、规范读音、weight、prior、flags 原样保留）；
3. 只用冻结词表重新计数，再以 `--max-entries 0 --ambiguous-min-count 0 --min-category-count 0`
   打包。最终语言模型仍使用原 `kappa=100`、`lambda=0.8`、`min_bigram=3`、
   `max_successors=$(BASE_SUCCESSORS)`，不再进行第二次成员筛选。

所有中间产物放在 `data/generated/retained/base/`，最终实验产物是
`data/out/base-retained.lx` 与 `data/generated/report-base-retained.md`。正式运行时必须显式传入
由 `/tmp/lingxi-cargo-guard.sh` 构建的 `LXB=/absolute/path/to/lx-build`，禁止让 Make 在测试进程
内嵌套未加锁的 `cargo run`。该目标只读已有、已许可的 corpus/vocab；缺少输入、许可证清单、磁盘
或 guard 时必须报告 BLOCKED，不能下载新来源、手改 counts 或覆盖正式产物。

`lx-build pack` 报告的语言模型统计分成 `<s>` 起始文本对与普通文本对两组；文本行数、读音
展开后的 pair 数、未知文本映射、`min_bigram` 过滤和 `max_successors` 裁剪分别记账，不能把
不同单位相加。正式替换 `base.lx` 仍需单独审批，并须同时验证 base + domain 的组合与输入文件哈希。

6. `make seed base category keys` —— 打包与留出集按键
7. `make check` —— 体积门禁与冒烟查询。`check` 的依赖链里已经挂了 `check-policy`（注册表 `core/dictionaries.toml` ↔ `core/Makefile` ↔ `core/tools/corpus/sources.toml` ↔ `core/assets/licenses/` 的 10 项一致性校验，判定口径见 `docs/governance/dictionary-management.md` §6），所以 `make check` 顺带做策略校验；校验不碰语料、不下载数据，也可以单独跑 `make check-policy`。

`make all` 通过依赖图跑通全部步骤（1–7，不止 6 与 7），目标顺序固定为 `seed base category keys check`（先基础，再大而全，最后类别；类别层用自己的 `counts/category`）：`seed`/`category`/`base`/`keys` 都以 `dirs counts` 起，`counts` 又以 `dirs corpus vocab` 起，`vocab`/`corpus`/`lexicon` 又都依赖 `download`——单次 `make all` 调用里 make 只会实际执行每个 `.PHONY` 目标一次，所以下载/清洗/建词表/统计各只跑一遍，后续目标复用同一份结果。`make all LIMIT=3000` 只取前 3000 篇/段做流水线自检（产物不能分发）。
`data/` 下所有目录都由 `dirs` 目标（`download`/`corpus`/`lexicon`/`vocab`/`counts`/`seed`/`category`/`base`/`keys` 的公共前置）保证存在，全新 checkout 上任何单个目标都能独立跑。

`make clean-data` 删除 `data/corpus`、`data/generated`、`data/out`（清洗结果、词表/统计中间产物与打包产物），但**保留 `data/raw`**（已下载的原始语料与词典），重新 `make all` 时不用重新下载。

备忘：`corpus` 阶段的 `corpus.clean()` 在内存里维护一份句子哈希（`hash(sentence)`）集合做全语料去重，覆盖全量 Wikipedia + LCCC 的数千万句，规模随语料线性增长；在 ≥ 16GB 内存的机器上没问题，内存明显更小的机器上可能需要先用 `LIMIT` 分批或改造成分片/磁盘态去重。

### 类别词的去重规则

三层是嵌套的（`basic ⊂ category ⊂ comprehensive`），所以**每一层的去重基准都是它上一层**：

- 类别层的基准是**基础词库**：`import-lexicon --vocab vocab-basic.tsv` 产出 `vocab-category.tsv`（基础词库 + 类别词）。基础词库已有的词保留基础那一条的读音与权重，不重复添加。
- 大而全层的基准是**rime-wanxiang ∪ 基础词库**（`merge-vocab` 的产物 `vocab-comprehensive.tsv`）：THUOCL 词若已在那张表里就只保留那一条，只有它没有的词才新增（`import-lexicon --vocab vocab-comprehensive.tsv` 产出 `vocab-base.tsv`）。
- 同一本词库内部不出现重复词条（导入层合并，不靠运行时去重）；一个词的多个领域标签取并集，不因为多源出现就写多条。
- 去重基准是**词表文本集合**，不是频次：判断“上一层有没有”看那张词表的文本列。

`vocab-category-only.tsv` 是「基础词库没有的那批类别词」的独立副本，只作统计/审计用，**不打包**。`category` 的 `pack` 用自己的 `counts/category` 目录（仅 LCCC 统计），因此 `category.lx` 的语料频次只看 LCCC，与 `base.lx`（wiki + LCCC）的频次口径不同——这正是许可隔离的要求：维基是 share-alike，不能进纯宽松产物。

### `--min-category-count`：语料频次门槛

`pack --min-category-count N` 丢掉在语料里频次低于 `N` 的类别词（默认 `0` = 不设门槛）。
`Makefile` 的 `category` 目标固定用 `2`，语义是：**该词在 LCCC 语料里被切分出来的次数 < 2 就丢弃**
（统计来自 `counts/category`，见步骤 5）。THUOCL 里大量领域词在我们
的语料里根本不会出现，保留它们只会给类别词库塞进一堆零频词条、白白占体积，而且对任何下游
用途（纠错、领域补全）都没有统计支撑。代价是最生僻的领域词会被过滤掉——需要它们时用
`make category CATEGORY_MIN_COUNT=0` 重建。

**门槛的例外（2026-10-21，为保住嵌套而定的）**：门槛只砍“纯类别词”。同时带 `FLAG_BASIC` 的词条
（即基础词库自己的词）免于语料频次门槛；`FLAG_BASIC` / `FLAG_CATEGORY` 词条也免于
`--ambiguous-min-count` 的歧义推断过滤。原因是这两条门槛一旦砍掉保留层的词，“基础 ⊂ 类别 ⊂
大而全”就会在产物上断开（实测会掉 438 个基础词、138 个类别词）。代价是保留层里有一千多条
低频条目得以保留——它们的读音可能推断得不够准，但它们是底座与领域覆盖的一部分。

### 三层各自的语言模型与体积门禁

三层词库各有各的语料语言模型：`counts/seed`（仅 LCCC）供 `seed.lx`、`counts/category`
（仅 LCCC）供 `category.lx`、`counts/base`（Wikipedia + LCCC）供 `base.lx`。语言模型是体积大头，
词条只占其中一部分，所以：

- **体积差异主要来自词条数与后继词数**，而不是层级本身。
- **许可口径优先于体积口径**：基础层与类别层是宽松许可产物，只能用 LCCC（MIT）语料；大而全是
  含维基派生的 share-alike 层（CC-BY-SA-3.0 AND GFDL-1.3-or-later），才引入维基语料。
- **体积门禁是防失控上限，不是层级标识**。`category.lx` 的门禁是 12 MiB（12,582,912 字节，
  `CATEGORY_SIZE_LIMIT`），注册表 `core/dictionaries.toml` 的 `size_limit` 与 `core/Makefile`
  必须一致（`make check-policy` 会校验）。全量实测 `category.lx` = 7,586,616 字节（7.24 MiB），
  门禁留了约 40% 余量。

`make check` 的门禁现状：`seed.lx` > 8,388,608 字节 → FAIL；`category.lx` > 12,582,912 字节 → FAIL；
`base.lx` > 41,943,040 字节 → WARN，> 62,914,560 字节 → FAIL。`check` 另有一条 `category.lx` 的最小冒烟
查询（`lingxi query sanguo --dict data/out/category.lx`，`sanguo` → 「三国」，一个过了语料频次门槛的
THUOCL 领域词），以及 `check-nesting` 里的「类别词库比基础词库至少多 1,000 个词」断言（类别层形同虚设时
直接 FAIL），确认类别词库真的是可查询的容器而不是空壳。

### 裁剪顺序（给基础层与类别层预留名额）

`pack` 的 `--max-entries` 裁剪不是单纯按频次从高到低截断。类别词在语料里频次低（有效计数
`c_eff` 只有伪计数地板），纯按 `c_eff` 裁剪会把它们全挤掉，「大而全词库内含类别词」就落空；
基础层词同理（它们大多来自 rime-wanxiang 行，`flags = 0`，不受任何保护）。`core/tools/lx-build/src/score.rs` 的裁剪顺序是：

1. **≤ 2 字词全留**（不参与争抢名额）。
2. **全部 `FLAG_BASIC` 词条预留名额**（基础层的词）：按 `c_eff` 降序（并列按文本升序，结果确定）占用剩余名额。
3. **全部 `FLAG_CATEGORY` 词条预留名额**（类别层的词）：同上规则占用剩余名额；同一条词同时带基础位与类别位时由基础层先认领，只占一份名额。
4. **其余词条按 `c_eff` 降序**补到 `--max-entries` 上限。

名额连基础层与类别层都装不下时，从**类别层**开始按 `c_eff` 降序截断，再截基础层——基础层是底座，优先级最高。

标记由工具负责，不是手工维护：`merge-vocab --add-flag basic` 给基础层词打 `FLAG_BASIC`（含
"base 里已存在、add 里也有"的那部分行），`import-lexicon --base-flag basic` 给"基准就是基础层"
的整表打标，`import-lexicon` 给类别词打 `FLAG_CATEGORY`（已存在于基准词表的词也打，保留基准的
读音与权重）。打包报告里会打印 `reserved basic slots` / `reserved category slots` / 被截断的数量。

**嵌套关系是可验证的**：三本 `.lx` 的词集合必须满足 `基础 ⊂ 类别 ⊂ 大而全`。用
`cargo run -p dict --example dump_words -- data/out/<tier>.lx` 导出词条后集合比对即可验证。
修复前（基础层与类别层的词没有标记）实测：大而全词库缺 17,495 个基础词、46,501 个类别词，
全是被 `c_eff` 裁掉的 3 字以上低频词。

实现位置：`core/tools/lx-build/src/score.rs` 的 `prune()`（配套统计字段 `reserved_category` /
`pruned_category` / `pruned`）。

## 万象变体：`base-wx.lx`（`comprehensive-wanxiang`）

`base.lx` 的**全宽松许可姊妹产物**：**词表与 `base.lx` 完全相同**（`vocab-base.tsv`：rime-wanxiang
清洗后三本词表 + 基础词库 + THUOCL 类别词），整条许可栈收敛为 `CC-BY-4.0 AND MIT AND Unicode-3.0`。
两者**只差计数语料**——这是 P4（2026-10-22）把万象从旁路改成默认词源之后的形态。

| | `base.lx`（`comprehensive`） | `base-wx.lx`（`comprehensive-wanxiang`） |
|---|---|---|
| 词表 | `vocab-base.tsv` | **同一份** `vocab-base.tsv` |
| 计数语料 | wiki + LCCC（`counts/base`） | **仅 LCCC**（`counts/base-wx`） |
| 许可 | CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0 | CC-BY-4.0 AND MIT AND Unicode-3.0 |

**语言模型只用 LCCC**，与 `base.lx`（wiki + LCCC）不同口径。原因是维基的
许可是 `CC-BY-SA-3.0 AND GFDL-1.3-or-later`（share-alike），它派生的语言模型不能装在一个标称
全宽松的产物里——一旦引入，整层就得跟着 share-alike，与本层「许可收敛、将来可随包分发」的目标
直接矛盾。这与 `counts/seed` / `counts/category` 只用 LCCC 是同一条规则。
代价：本变体失去维基语料的覆盖面，词频分布比 `base.lx` 更依赖 LCCC 的口语/新闻语域。

因此「换词源」与「换语料」的代价是分开量化过的——但这两个数字的性质不同：

- **一次性本地对照实验（未入库，不能由本仓库的 `Makefile` 复现）**：`data/experiments/base-wx-ctl.lx`
  （53,928,528 字节）是手工 pack 的对照件，评测得 wiki-quanpin 85.89% / lccc-quanpin 88.38% /
  hand-200 91.62%。它只回答一个问题：同一份万象词表配 **wiki+LCCC** 语料，准确率会不会掉。
  **它既不是仓库产物，也不是默认 `base.lx` 的验收证据**；其报告在 `data/` 下（gitignore），
  不在 `docs/eval/`。
- **已入库的交付证据**：`docs/eval/2026-10-23-*.md`（新默认 `base.lx` 的六组评测，见§评测批次）。

对照实验的结论是“语料不该跟着换”——这就是语料保持 wiki+LCCC 的依据。默认产物的实际数字一律
以 `docs/eval/2026-10-23-*` 为准，不要把上面的 85.89 / 88.38 当作 `base.lx` 的评测值。
而仅 LCCC 语料的 `base-wx.lx` 在 wiki 两组上掉到 65.21% / 68.75%（`docs/eval/2026-10-22-*.md`），
所以它只能做全宽松变体，不能当默认。

```
make base-wx   # 等价于 dirs → counts（WX_GOALS 守卫触发 counts/base-wx）→ 打包
```

它**不在 `make all` 的依赖图里**：`counts` 配方末尾有一条 `WX_*` 计数步骤，由
`WX_GOALS`（`$(if $(filter base-wx,$(MAKECMDGOALS)),1)`）守卫，只有命令行直接点 `base-wx` 时才执行。
这条计数**必须留在 `counts` 配方里**：`check-policy` 的 check9/check10 只解析 `vocab` / `counts`
两个配方，写到别的目标里检查器就看不见。代价是 `make base-wx` 会把 `counts/{base,seed,category}`
一并重算（幂等，但 `counts/base` 是流水线里最重的一步）；要省这笔只能改 policy 的 check10 解析
范围，不要在 Makefile 里绕。

### 前置清洗：`make lexicon-wanxiang`

上游 `dicts/{zi,jichu,diming}.dict.yaml` **不能直接喂 `import-rime`**：
`core/tools/lx-build/src/rime.rs` 的 `parse_row` 对权重列做 `field.parse()`，失败即整个文件
中止（`bad weight \`6N\``），而 jichu 有 15 行权重带 `N` / `s` 尾缀。异常行详情与实测计数见
`docs/data/reports/2026-10-21-lexicon-wanxiang.md`。

清洗在 Python 侧做（`core/tools/corpus/corpus/lexicon/wanxiang.py`，子命令
`lexicon wanxiang --raw data/raw --out data/generated/wanxiang`），产物保持上游 YAML 头与
Tab 三列，**没有问题的行逐字节复制**，只重写被清洗的行。规则：

| 规则 | 处理 |
|---|---|
| 权重带 `N` / `s` 尾缀（`6N`、`10s`） | 只保留数字部分（保留该行） |
| 缺权重列 | 补 `0`（上游权重在 `count` 阶段都会被自有语料重算，不需要抢救） |
| 文本含非汉字（`·`、`〇`、阿拉伯数字） | 丢弃：`.lx` 的键空间无法编码 |
| 音节数 > 8 | 丢弃，阈值与 `core/crates/dict/src/record.rs` 的 `MAX_SYLLABLES` 一致 |

`zi.dict.yaml` 同时作为 `import-rime --char-table`（它是单字表）；`〇` 不在汉字集合里，靠
`--char-fallback data/raw/pinyin-data/pinyin.txt` 补回读音，所以它被丢弃不影响单字表覆盖。

### 取用范围与排除项

只用 `zi` / `jichu` / `diming` 三本。`en.dict.yaml` 被排除的决定性理由是它派生自 GPL-3.0 的
雾凇/rime-ice 英文词库（CHANGELOG 6647 + commit `dde7bf35`，现存 20,170 条仍逐字节同源）；
`mixed` / `abbrev` / `t9_abbrev` 的键空间不是拼音音节；`cuoyin` 的 code 是**错误读音**
（`饮鸩止渴 yǐn jiù zhǐ kě`，正确为 `zhèn`），进主词库等于教错读音。许可风险与完整排除表见
`core/assets/licenses/rime-wanxiang/SOURCE.md`。

## 产物
- `data/out/seed.lx`（`basic`，基础词库，随 App 打包，MIT AND Unicode-3.0）与 `data/out/NOTICE-seed.txt`
- `data/out/category.lx`（`category`，类别词库，MIT AND Unicode-3.0，**当前引擎不加载，只作数据层**）与 `data/out/NOTICE-category.txt`
- `data/out/base.lx`（`comprehensive`，大而全词库，CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0，**不进 App Store 包**，宿主首启下载）与 `data/out/NOTICE-base.txt`
- `data/out/base-wx.lx`（`comprehensive-wanxiang`，与 `base.lx` 同一份词表的 CC-BY-4.0 全宽松变体，**不进包**，只在 `make base-wx` 时产出）与 `data/out/NOTICE-base-wx.txt`
- `data/generated/report-{seed,category,base}.md`（副本入库到 `docs/data/reports/`）
- `data/generated/vocab-basic.tsv`（基础词库词表）、`vocab-rime.tsv`（rime-wanxiang 清洗后全量词表）、
  `vocab-comprehensive.tsv`（rime-wanxiang ∪ 基础词库，大而全第 1 步）、
  `vocab-base.tsv`（大而全最终词表）、`vocab-category.tsv`（基础词库 + 类别词）、
  `vocab-category-only.tsv`（仅基础词库没有的类别词，统计/审计用，不打包）
- `data/generated/{thuocl-words,english-words,english-typos}.tsv`
- `data/generated/counts/{seed,category,base}/{unigram,bigram}.tsv`（三层各自的语料统计）
- `data/corpus/heldout-{wiki,lccc}.tsv`（评测集，分期 3 用）

三份 NOTICE 都是自包含的合规包：`lx-build pack --notice` 先写来源列表（名称/版本/许可
id），`Makefile` 的 `seed`/`category`/`base` 目标随后各追加一份 `assets/licenses/<来源>/LICENSE*`
的许可全文（seed：pinyin-data、unicode、phrase-pinyin-data、lccc；category：thuocl、
pinyin-data、unicode、phrase-pinyin-data、lccc；base：rime-wanxiang、pinyin-data、unicode、
phrase-pinyin-data、lccc、wikipedia、thuocl）——下载页/分发包附上 NOTICE 即附上了全部
许可原文，不必再单独链接每个上游仓库。

### 报告入库（副本进 `docs/data/reports/`）

`import-rime` 的 dropped-row 样例（`dict.yaml` 的行号与词条原文，来自 rime-wanxiang，
CC-BY-4.0）不会写进 `--report` 生成的 markdown，而是由 `--samples` 单独落盘
（`Makefile` 的 `vocab` 目标传 `--samples $(GEN)/samples-import-rime.md`）；这个样例
文件跟其余生成文件一样在 `data/` 下、被 `.gitignore` 排除，不会被提交。`--report` 产出
的 `data/generated/report-import-rime.md` 本身不含 rime-wanxiang 原文词条/注释/权重，可以原样拷贝：

```bash
mkdir -p docs/data/reports
d=$(date +%Y-%m-%d)
cp data/generated/report-seed.md docs/data/reports/$d-seed.md
cp data/generated/report-category.md docs/data/reports/$d-category.md
cp data/generated/report-base.md docs/data/reports/$d-base.md
cp data/generated/report-import-rime.md docs/data/reports/$d-import-base.md
cp data/generated/report-merge.md docs/data/reports/$d-merge.md
cp data/generated/report-import-lexicon-base.md docs/data/reports/$d-import-lexicon-base.md
cp data/generated/report-import-lexicon-category.md docs/data/reports/$d-import-lexicon-category.md
```

`report-merge.md` 与两份 `report-import-lexicon-*.md` 只含统计数字与新词文本，不含 rime-wanxiang
原文词条/注释/权重，可原样入库。注意两份 `import-lexicon` 报告的 “new words” 段会列出**全部**
新增词（类别层实测 ~138,615 条、大而全层 ~8,703 条，都是 THUOCL 的 MIT 词，文件约 2.1MB / 96KB），
入库前按体积与可读性取舍；被丢弃的词（无读音）走 `--samples`，落在 gitignore 内。

提交前额外用 `git grep` 抽查一遍三份报告与 `README.md`，确认没有其它 rime-wanxiang 原文词条/注释/权重混入（LM 探针的后继词与我们自己语料算出的概率值不受此限制，可以保留）。

## 评测批次与复现凭据（2026-10-23）

`2026-10-23` 是**本次词源迁移的评测批次标签**，不是文件生成时的系统日期（生成机上 `date` 与批次名
无关）；六份报告由 `make eval DATE=2026-10-23` 一次跑出，全部基于同一份 `data/out/base.lx`。
`docs/eval/2026-10-21-*`（旧 `base.lx`）与 `2026-10-22-*`（仅 LCCC 语料的全宽松变体）是历史记录，
**不改名、不重跑、不覆盖**。

复现凭据：本机 `make base` 强制重建后的实测值（`data/` 全部在 gitignore 内，哈希只用于对账）：

| 文件 | 字节 | sha256 |
|---|---:|---|
| `data/generated/vocab-rime.tsv` | 65,690,731 | `184778a5e7e3ac92491d9b348e28b8c925592a1ab534dff5491bfb46c71f55a5` |
| `data/generated/vocab-comprehensive.tsv` | 66,063,511 | `adf537680f064f07defcba6ee623f5e31d43ff4b3a3253b4c7ddb6bc7a649569` |
| `data/generated/vocab-base.tsv` | 70,101,116 | `a7953e91ba9369ee32da88452ddb665ee31ba51e9276c7281946e6dc2c00ff12` |
| `data/generated/counts/base/unigram.tsv` | 16,854,610 | `ca18cfd409f7cab8b207e13ad8ff0b1bd93ef2d70436f913f0037a209a18c8cd` |
| `data/generated/counts/base/bigram.tsv` | 182,522,312 | `b8b9cfa4771442923f1980b0f2e29c5682de596f706009b6bc1433a4fbeb6f55` |
| `data/out/base.lx` | 53,928,832 | `31d530c19534491850ae8ffe4d635bea3a13b57562f2986a8c549d942e51fe7a` |
| `data/out/base-wx.lx` | 29,967,536 | `9940aa81e19f628d5bd78202c15710475754e83f8a7b66986c0aa71bb23af57f` |

重建是确定性的：`make base` 重跑后 `vocab-*.tsv`、`counts/base/*.tsv` 与 `base.lx` 的 sha256 与上一轮
逐字节相同，所以“`base.lx` 是不是由当前 vocab/counts 打出来的”可以只用时间戳+哈希核对：`base.lx`
必须比 `counts/base/{unigram,bigram}.tsv` 新，否则它就不是这轮 pack 的产物。

**跨批次 delta 只作方向性参考**：评测集的编码键（`heldout-*.tsv` 的后两列）由 `make keys` 用
**当前**词表切分并编码，词表换代后同一句话会被切成不同的键。2026-10-23 批次实测：wiki 313 行
（1.6%）、lccc 332 行的编码键与旧批次不同，被评估的分母也随之变（wiki-quanpin 141,870 字 vs
旧批次 141,328 字）。因此跨日期对比是“同文本、近似同键”，不是严格 A/B；严格 A/B 只能靠“同一份
词表、只换一个变量”的一次性控制实验（如上面那个 `base-wx-ctl`，未入库、不可复现）。

## 分发规则
- base.lx 与 NOTICE-base.txt 必须一起分发；因为语言模型含维基派生统计，整个产物按 CC-BY-SA-3.0 传播，
  分发时必须保留署名（NOTICE 里已含 wikipedia / LCCC / rime-wanxiang 的来源与版本）并同样以 CC-BY-SA-3.0
  公开衍生作品；下载页要链接本仓库（含配方与 NOTICE 里内嵌的许可全文）。
- category.lx 是纯数据层（引擎当前不加载），若随其它产物一起分发，也必须带上 NOTICE-category.txt（thuocl / pinyin-data / unicode / phrase-pinyin-data 的许可全文）；它不含任何 rime-wanxiang 词条，因此不受 CC-BY-SA 约束。
- seed.lx 随安装包分发时带上 NOTICE-seed.txt。
- **基础词库允许用户替换**：用户可以用自己的 `seed.lx` 顶替随包分发的那本（词条、读音与语言模型都是用户自己的选择）；基础词库之外的层级不开放替换，只作为官方维护的扩充层。
- 改 `sources.toml` 或 `Makefile` 的打包参数会改变 `build_id`：`build_id` 只对 vocab/counts
  三个输入文件的字节与打包参数（`Options::params()`：λ、κ、min_bigram、max_successors、
  max_entries、ambiguous_min_count、量化范围、拼音表哈希）敏感，不覆盖 `--source`/
  `--attribution`/`--license` 这些只进 META 不进 hash 的字符串，也不覆盖 lx-build 本身
  的算法改动——判断一次构建用的是哪版算法要看 lx-build 的版本/提交号，不能只看
  `build_id`。报告里的 `build_id` 与 `.lx` Header 一致。

## 参数
见 spec 附录 B；Makefile 的 `seed`/`category`/`base` 三个目标都在 lx-build 默认值基础上把 `--max-successors` 硬编码为 256（`category` 另有 `--min-category-count 2`，见上文）（见下方两条例外，原因不同）；其余参数用默认值：λ 0.8、κ 1、二元最小次数 3、词条上限 60 万、多音字最小计数 5、切词 2 遍、留出每集 2 万句。

**例外一（2026-09-20 真实构建记录，`seed`）**：`seed` 目标把 `--max-successors` 从默认 512 降到 256。原因：spec §6.5 估算 `seed.lx` 约 5MB，但该估算未考虑全量 LCCC（不加 `LIMIT`）会让仅 5.5 万词条的小词表二元对数暴涨到近 110 万对，导致 `seed.lx` 落到 8,440,672 字节，超过 8MB 硬门禁约 5 万字节。降到 256 后 `seed.lx` 为 6,814,344 字节，冒烟探针（我/你/好的前若干后继）与降级前一致，未见质量回退。详见 `docs/data/reports/2026-09-20-seed.md` 「验收」一节。

**例外二（2026-09-20 分期 3 任务 18，`base`）**：`base` 目标原先保持默认 512（当时 `base.lx` 用全量 rime-ice 词表，二元对数相对词表规模的比例低得多，`--max-successors` 不是体积瓶颈）。任务 18 在留出集上对比了 `--max-successors 256`（下称 `s256`）与 `--min-bigram 4`（下称 `b4`）两个剪枝变体：`s256` 把 `base.lx` 从 61,017,936 字节降到 54,856,656 字节（二元对数 6,378,402 → 5,351,778），四个留出集字准确率相对默认全部提升 0.74–0.98 个百分点；`b4` 体积更小（50,550,528 字节）但四个字准确率相对默认全部下降超过 0.3 个百分点。按「体积最小且四项下降 ≤ 0.3pp」的决定规则采用 `s256`，`base` 目标随后把 `--max-successors` 改用 `BASE_SUCCESSORS`（默认 256，可覆盖，例如 `make base BASE_NAME=base-s512 BASE_SUCCESSORS=512` 重建剪枝前的默认基线；不再是默认 512）。完整数字与决定过程见 `docs/eval/2026-09-20-pruning.md`；重建后的六份基线报告见 `docs/eval/2026-09-20-baseline.md`（顶部注明了新 build_id）。
