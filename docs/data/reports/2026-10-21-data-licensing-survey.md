# 词库数据许可调查报告（四上游：qingjian / librime / rime-ice / rime-wanxiang）

> 本文保存 2026-10-21 的调查结论及当时的分发决策。现行配方自 2026-10-22 起使用万象作为大而全词源，雾凇用于研究对照。本文表格里的雾凇下载分发条款仅适用于当时的方案。 [Rust 数据约束](../../../core/CLAUDE.md) · [现行固定词源](../../../core/tools/corpus/sources.toml) · [2026-12-09 覆盖核对](../../eval/2026-12-09-dictionary-coverage-l2.md)

- 日期：2026-10-21
- 范围：许可取证 **+ 迁移落地**。本文记录四上游的逐源裁决与落库决策；迁移本身已按这些决策执行完毕，实际落地的文件、命令与产物见 §5.5。
- 事实源：词库注册表 `core/dictionaries.toml`（三层词库与数据资产的唯一事实源）与 `docs/governance/dictionary-management.md`（词库管理标准流程 SOP）。注册表文首注释提到的 `make check-policy` / `core/tools/corpus/corpus/policy.py` **已实现**（10 项机器校验，见 SOP §6.1 / §6.3），另有 `make check-nesting` 校验产物层的嵌套关系。本文的任何表述与这两处冲突时，以它们为准。
- 判定基准：`docs/governance/licensing-redlines.md`（许可红线，当前"暂不生效"但工程基本约束保留）、`docs/data/base-lx-recipe.md`（`seed.lx` / `base.lx` 的构建配方）
- 性质：工程合规取证记录，**不构成法律意见**。所有许可主张均附「文件路径 + 原文引用」；未核验者显式标注 **未验证**

> 相对 `docs/research/2026-10-21-dictionary-sources-survey.md`（同日调研，侧重"哪个源值得引入"），本报告只回答一个问题：**哪些数据在许可上可以进灵犀的产物，落在哪一层，不可以的要什么理由。**

---

## 1. 结论摘要

### 1.1 分层定义

三层是**嵌套**关系，不是并列的三本独立词库：**基础词库 ⊂ 类别词库 ⊂ 大而全词库**。架构口径是「灵犀维护一个不断优化的基础词库，其它所有词库都是在此基础上的扩充」；**基础词库允许用户替换**。

| 层（内部 id） | 含义 | 词条构成 | 产物 | 分发方式 | 许可要求 | 语料频次门槛 |
|---|---|---|---|---|---|---|
| **基础词库**（`basic`） | 最小可用中文词条 + 读音 + 语言模型；**允许用户替换** | pinyin-data（kTGHZ2013 / kMandarin_8105）+ phrase-pinyin-data，实测 55,679 条词条 / 55,205 词形 | `seed.lx` | 随 App 打包（`bundled`） | 必须宽松（`MIT AND Unicode-3.0`），体积 ≤ 8 MiB | 无（`min_count = 0`） |
| **类别词库**（`category`） | **基础词库 + THUOCL 的 11 类行业/领域词** | 基础词库全量 + THUOCL 可编码词形 148,032 中基础词库没有的 ≈ 140,901 | `category.lx`（**独立产物**，与本报告同批新建） | **构建即产出、当前引擎不加载**（`artifact`）；带自己的 `NOTICE-category.txt` 与体积门禁，不进安装包也不进 `seed.lx` | 必须宽松：`MIT AND Unicode-3.0`，体积 ≤ 60 MiB（与大而全同上限） | **≥ 2 次**（`min_count = 2`），按灵犀自有语料的原始计数 |
| **大而全词库**（`comprehensive`） | 百万级全量词条（通用词 + 全部类别词） | rime-ice 全量词（1,878,138 条 / 1,863,402 词形）+ 基础词库独有的 2,586 词形 + THUOCL 类别词 | `base.lx` | **首启从我方服务器下载，永不进安装包**（`download`） | 允许 GPL-3.0-only，但必须与 `NOTICE` 同发；体积 ≤ 60 MiB（40 MiB 警告线） | 无（`min_count = 0`），覆盖优先 |
| **英文词表**（`english-words`，数据资产） | ESDB + CSpell software-terms + typos 三份英文词表 | 无 `.lx` 产物（只产出 `english-words.tsv` / `english-typos.tsv`） | 仅数据资产（`asset`），**不进任何 `.lx`** | `MIT`（随包保留各来源 Copyright） | 不设 |

层与资产的上述字段（`id` / `display_name` / `file` / `license` / `delivery` / `min_count` / `size_limit`）全部登记在 `core/dictionaries.toml`，改词库 = 改注册表并同步 `core/Makefile`、`core/assets/licenses/`、`core/tools/corpus/sources.toml` 三处，操作规程见 `docs/governance/dictionary-management.md`（`make check-policy` 机器校验已实现，见该文 §6.3）。

**类别词库不是 `seed.lx` 的一部分**：它是独立产物 `category.lx`，与基础词库共用 `MIT AND Unicode-3.0` 表达式，**但它的词条集合包含基础词库的全量**（嵌套，不是互斥的两堆词）；它不共享 `seed.lx` 的 8 MiB 体积门禁，也不叠加到 `seed.lx` 的分发契约上。体积门禁与大而全同上限（60 MiB）是因为三层共享同一份语料语言模型，体积差异主要来自词条数——**门禁是防失控上限，不是层级标识**。

### 1.2 逐源裁决

| 来源 | 许可 | 可否迁移 | 落在哪一层 | 去留理由 |
|---|---|---|---|---|
| `pinyin-data`（Unihan `kMandarin_8105` / `kTGHZ2013`） | MIT + Unicode-3.0 | ✅ 可 | 基础词库 | 已在 `seed.lx`；读音唯一事实源之一 |
| `phrase-pinyin-data`（`pinyin.txt`） | MIT | ✅ 可 | 基础词库 | 已在 `seed.lx`；词组读音 |
| `thunlp/THUOCL` 11 类领域词 156,289 词形（可编码 148,032，见 §5.1） | MIT | ✅ 可 | **类别词库**（并入大而全） | 唯一"已具名 + 宽松 + 领域词"三条件同时成立的来源 |
| Unihan `kMandarin` 读音 | Unicode License v3 | ✅ 可 | 基础词库（读音） | 已有间接依赖，随 `pinyin-data` |
| `iDvel/The-Table-of-General-Standard-Chinese-Characters`（通用规范汉字表 8105 转录） | **无许可声明** | ❌ 不可 | — | 上游仓库无 LICENSE（GitHub API `license` 字段为空）；官方文件的转录≠获得再分发权 |
| `liuxilu/Proofread-Modern-Chinese-Common-Lexicon`（《现代汉语常用词表（草案）》56k 词） | **无许可声明** | ❌ 不可 | — | 同上；且发布物通常带"仅供学习参考、不得商用"限制 |
| qingjian LLM 标注多音字读音（5.6 万 + 1.2 万） | 模型产出 / 仓库 GPL-3.0-or-later | ❌ 不迁移 | — | 灵犀有自有读音机制（`kMandarin_8105` 优先 + 逐字回退），不引入第二套读音事实源 |
| qingjian 词频（Wikipedia + LCCC 统计） | CC BY-SA 4.0 / MIT | ❌ 不作为词频迁移 | — | 权重一律由灵犀自有语料重算（见 §6 规则 d） |
| `en-wl/wordlist` v2（ESDB/SCOWL） | MIT-like，授权在根 `Copyright` 文件 | ⚠️ 仅数据 | 英文词表（**不进 .lx**） | 宽松但**键空间放不下**（见 §1.3）；且含 COCA/NDA 相关措辞（§8） |
| `streetsidesoftware/cspell-dicts` `dictionaries/software-terms` | MIT（**词典级** LICENSE） | ⚠️ 仅数据 | 英文词表（**不进 .lx**） | 根仓库 LICENSE 是 GPL-3.0，词典目录另有 MIT，二者必须分开取 |
| `crate-ci/typos` 误拼对照 | MIT / Apache-2.0 双许可 | ⚠️ 仅数据 | 英文词表（**不进 .lx**） | 取 MIT 支；仅作误拼对照表，不做候选源 |
| Unicode CLDR `annotations/{zh,en}` | Unicode License v3 | ✅ 许可可迁 | **本轮未纳入**，待后续按同一流程准入 | 需保留版权声明；落库位置（类别词库还是独立数据）尚未决策 |
| `rime/librime` 代码 | **BSD-3-Clause**（非 GPL） | ❌ 不封装不复制 | — | 法律上可 vendored，但红线写"封装、复制"是项目政策；Rust 侧用不上 |
| `librime` `data/minimal/cangjie5.dict.yaml` | 文件自述 **GPL** | ❌ 不可 | — | 仓库级 BSD 不覆盖该文件 |
| `librime` `data/minimal/luna_pinyin.dict.yaml` | 无声明；致谢含 CC-CEDICT（share-alike）+ Chewing（GPL） | ❌ 不可 | — | 出处混合且含 copyleft |
| `librime` `data/minimal/essay.txt` | **无任何声明** | ❌ 不可 | — | 无头部、无来源声明 |
| `librime` `data/minimal/symbols.yaml`（233 行） | BSD-3 | ⚠️ 可但无价值 | — | 灵犀 `crates/format/src/symbols.rs` 已有等价能力 |
| `rime/squirrel` | GPL-3.0 | ❌ 不可 | — | 红线明列；其 `librime` 子模块目录为空，取不到代码 |
| `iDvel/rime-ice` 全仓（代码 + 数据） | **GPL-3.0-only**（无 code/data 切分） | ⚠️ 仅下载分发 | 大而全词库 | `base.lx` 现有来源，保持现状：**只下载，永不打包** |
| `rime-ice` `en_dicts/en.dict.yaml` | GPL + **LDC 商业限制** | ❌ 不进 `seed.lx` | 最多大而全 | 18,103/21,292 条源自 LDC 语料，上游明确"不建议商业使用" |
| `amzxyz/rime-wanxiang` 仓库 | **CC BY 4.0** | ⚠️ 条件性 | — | 不是 MIT/GPL，放不进 `seed.lx` 的 `MIT AND Unicode-3.0` 表达式 |
| `rime-wanxiang` `dicts/` 中文词库 | CC BY 4.0（许可面）+ 语料面**未验证** | ❌ 暂不迁移 | — | 底层 48G 语料未具名，再分发权不可核验（§8.1） |
| `rime-wanxiang` `custom/jm_flypy.txt` | 搜狗/百度导出件 | ❌ 不可 | — | 文件头自认来自商业输入法导出文件 |
| `rime-wanxiang` `opencc/wanxiang/ST*.txt` | Apache-2.0（`BYVoid/OpenCC` 子集） | ✅ 许可可迁 | **本轮未纳入**，待后续按同一流程准入 | 需附 Apache-2.0 全文 + NOTICE；落库位置尚未决策 |
| `rime-wanxiang` `wanxiang_symbols.yaml` | BSD-3（Squirrel 复制件） | ✅ 许可可迁 | **本轮未纳入**，待后续按同一流程准入 | 需附 NOTICE；落库位置尚未决策 |
| `rime-wanxiang` `lua/wanxiang/librime.lua` | BSD-3-Clause | ⚠️ 可但需另议 | — | 引入它等于引入 librime-lua 运行时，与"不引第三方 UI 依赖"红线冲突 |
| `rime-wanxiang` `dicts/en.dict.yaml` | GPL 血统 + LDC + 50,608 词未署名 | ❌ 不进 `seed.lx` | 最多大而全 | 见 §4.3 |

### 1.3 引擎限制：英文词表只能作为"数据"，不能进 `.lx`

`.lx` 的键空间是**无调拼音音节**：

```
core/crates/pinyin/src/syllable.rs:3   //! 含口语音节 biang、cei、den、fiao、kei、lo、nou、rua、tei、yo、zhei；ü 一律写 v（lv、nve）。
core/crates/pinyin/src/syllable.rs:5   pub const SYLLABLE_COUNT: usize = 414;
```

414 个音节、`ü → v`（`lv` / `nv` / `nve`），**没有拉丁字母单词的键空间**。因此 ESDB / CSpell / typos 三份英文词表在当前引擎下**无法打包进任何 `.lx`**。处置：作为**独立数据文件**迁移（供未来英文输入通道使用），在 `SOURCE.md` 中显式注明"当前不参与打包，原因：`.lx` 键空间仅覆盖拼音音节（`crates/pinyin/src/syllable.rs`）"。

---

## 2. 调查方法与证据标准

### 2.1 方法

1. **仓库级取证**：读根 `LICENSE` / `README` / `docs/` 中的许可声明原文，记录路径 + 行号 + 原文。
2. **文件级取证**：对每个数据文件读文件头注释（数据源声明常写在头部）与所在目录的许可文件；仓库级许可**不自动覆盖**逐文件声明。
3. **上游回溯**：文件头指向的上游仓库逐个再取证（拉上游 LICENSE 原文），直到拿到一个显式授权或确认拿不到。
4. **量化比对**（用于判断"是不是复制品"）：集合比对 / 逐行 exact 重叠计数，而不是靠读样例下结论。
5. **元数据交叉验证**：用 GitHub API 的 `license` 字段做独立佐证（该字段缺失 = 仓库没有 GitHub 可识别的许可文件，与 raw 404 结论一致）。

### 2.2 证据标准（判定规则）

| 级别 | 判定 | 需要的证据 |
|---|---|---|
| **可用** | MAY MIGRATE | 存在**显式授权授予**（LICENSE 全文或等价授权声明），且义务可履行（署名/保留声明） |
| **条件可用** | BASE.LX-ONLY | 许可本身不阻碍分发，但产物必须落在"永不打包"的层 |
| **不可用** | UNCLEAR / REFUSED | ①无显式授权声明；或②授权含无法履行的限制（如 LDC 商用限制）；或③来源为商业产品导出件 |
| **仅参考** | DESIGN-STUDY ONLY | 只学设计做法，不搬数据/代码（通常因为项目红线，而非法律障碍） |

**核心规则（贯穿全文）：没有显式授权声明 = 不可用。** "是官方文件的转录""是维基百科的词表""是某输入法导出的短语"这类**来源说明不构成授权**。

### 2.3 本次核验的仓库状态

| 仓库 | 本地路径 | 版本 | 许可一手证据 |
|---|---|---|---|
| qingjian | `/Volumes/TBU/Github/qingjian` | `30bf66c` | `LICENSE:1-2` "GNU GENERAL PUBLIC LICENSE / Version 3, 29 June 2007" |
| librime | `/Volumes/TBU/Github/librime` | `ef1a16aa`（tag `latest-1-gef1a16aa`） | `LICENSE:1` "Copyright (c) 2014, RIME Developers" |
| rime-ice | `/Volumes/TBU4/Github/rime-ice` | `da1fbe6`（钉死版 `158d8a21`） | `README.md:463` "GPL-3.0 (only) License." |
| rime-wanxiang | `/Volumes/TBU4/Github/rime-wanxiang` | `ed55bd5c` | `LICENSE:1` "Attribution 4.0 International" |

> 说明：`/Volumes/TBU4/Github/squirrel/librime` 是**空目录**（submodule 未初始化），`/Volumes/TBU4/Github/librime` 不存在；librime 的独立 checkout 在 `/Volumes/TBU/Github/librime`。

---

## 3. qingjian 词库逐源清单

qingjian 的关键结构特征：**代码许可与数据许可分离**。代码是 GPL-3.0-or-later，但每个数据源在 `assets/` 下带自己的 LICENSE/署名文件。因此"GPL 代码"这个事实**既不覆盖数据文件，也不使数据文件自动变成宽松许可**。

```
/Volumes/TBU/Github/qingjian/README.md:139   代码以 **GPL-3.0-or-later** 发布（见 [LICENSE](LICENSE）：可以自由使用、修改与再分发，修改后分发须同样开源。
/Volumes/TBU/Github/qingjian/README.md:142   随包数据（词库、语言模型、释义表、emoji、英文词表、词汇等级）各自遵循来源的许可证，清单见 [docs/design/landscape.md]
/Volumes/TBU/Github/qingjian/docs/design/landscape.md:52   - 数据文件不并入代码许可：每个数据源在 `assets/` 下带自己的 LICENSE 和署名文件，README 里列出。
```

### 3.1 逐源清单

| # | 数据源 | qingjian 侧位置 | 上游许可 | 可否迁移 | 证据 | 结论理由 |
|---|---|---|---|---|---|---|
| Q1 | 通用规范汉字表 8105 字（iDvel 转录，与 shengdoushi 分级表交叉核对） | `assets/lexicon/01_characters/standard_8105.tsv` | **无许可声明** | ❌ | `assets/lexicon/README.md:49` "**[iDvel 文字转录](https://github.com/iDvel/The-Table-of-General-Standard-Chinese-Characters)**"；该仓库 `LICENSE`/`LICENSE.md` raw 404，GitHub API `license` 字段为空 | 转录官方文件 ≠ 获得再分发权；灵犀的 8105 字表需求由 `pinyin-data` 的 `kMandarin_8105.txt`（Unicode-3.0）满足，无需该源 |
| Q2 | 《现代汉语常用词表（草案）》56k 词（liuxilu 校对版，自带拼音） | `assets/lexicon/02_common/modern_chinese_common_words.tsv` | **无许可声明** | ❌ | `assets/lexicon/README.md:50` "**[liuxilu 校对词表](https://github.com/liuxilu/Proofread-Modern-Chinese-Common-Lexicon)**"；上游 LICENSE raw 404，API `license` 字段为空 | 同 Q1；且教育部草案发布物通常带"仅供学习参考、不得商用"限制 |
| Q3 | `shengdoushi` 分级字表（Q1 的交叉核对源） | — | **无许可声明** | ❌ | 上游仓库 `LICENSE` raw 404，API `license` 字段为空 | 仅作核对参考，不作数据源 |
| Q4 | THUOCL 11 类领域词 156,289 词形 | `assets/lexicon/00_meta/THUOCL_LICENSE.txt`、`assets/lexicon/03_domains/*.tsv` | **MIT** | ✅ **可** | qingjian 随包 `assets/lexicon/00_meta/THUOCL_LICENSE.txt:1-3` "MIT License / Copyright (c) 2018 THUNLP / Permission is hereby granted, free of charge…"；上游 `thunlp/THUOCL` GitHub API `license` = MIT | 唯一"具名 + 宽松 + 领域词"三条件同时成立的来源 → **类别词库** |
| Q5 | Unihan 读音 | `data/unihan/Unihan_Readings.txt`（构建期） | **Unicode License v3** | ✅ 可 | `assets/lexicon/QINGJIAN.md:54` "读音来自 Unihan（`data/unihan/Unihan_Readings.txt`… Unicode License v3）" | 灵犀已通过 `pinyin-data` 间接使用；不新增来源 |
| Q6 | qingjian LLM 标注多音字读音（5.6 万领域词 + 1.2 万常用词） | `assets/lexicon/dict.tsv` 的读音列 | 模型产出 / 仓库 GPL | ❌ **不迁移** | `docs/design/landscape.md:33` "5.6 万含多音字的领域词和 1.2 万含多音字的常用词由 LLM 标注再逐字对照 Unihan 校验（常用词表自带拼音对多音字错了 288 处：部长 chang、西藏 cang、成都 dou……）" | 灵犀用自有读音机制（`kMandarin_8105` 优先 + 逐字回退 + `prior` 先验），引入第二套读音事实源会与 `import-rime` 的 primary 逻辑打架 |
| Q7 | qingjian 词频（Wikipedia CC BY-SA 4.0 + LCCC 统计，两遍） | `assets/lexicon/dict.tsv` 的权重列 | CC BY-SA 4.0 / MIT | ❌ **不作为词频迁移** | `docs/design/landscape.md:33` "词频来自下面两份语料的统计（两遍：先按底值分词统计，再用真实词频重统计）" | 权重一律由灵犀自有语料重算（§6 规则 d）；混用两套权重刻度会让伪计数不可解释 |
| Q8 | ESDB / en-wl wordlist v2 | `assets/lexicon/05_english/sources/ESDB_Copyright.txt` | **MIT-like，授权在根 `Copyright` 文件** | ⚠️ **仅数据** | 随包 `ESDB_Copyright.txt:1` "Copyright 2000-2026 by Kevin Atkinson"；`:3-6` "Permission to use, copy, modify, distribute, and sell any part of the English Speller Database (ESDB, previously known as SCOWLv2)… is hereby granted without fee, provided that the above copyright notice appears in all copies and that both the above copyright notice and this notice appear in supporting documentation."；上游 `en-wl/wordlist`（默认分支 `v2`）根目录只有 `Copyright`、无 `LICENSE`，GitHub API `license` = `NOASSERTION` | 可用但需随包保留 Copyright 全文；因 `.lx` 键空间限制只能作数据（§1.3）；COCA/NDA 措辞见 §8.2 |
| Q9 | CSpell software-terms | `assets/lexicon/05_english/sources/CSpell_LICENSE-MIT.txt` | **MIT（词典级）** | ⚠️ **仅数据** | 上游 `dictionaries/software-terms/LICENSE:1-3` "The MIT License (MIT) / Copyright (c) 2017-2025 Street Side Software…"；**但** `streetsidesoftware/cspell-dicts` 仓库根 `LICENSE` 是 **GPL-3.0**（GitHub API `license` = GPL-3.0） | 只取 `dictionaries/software-terms/` 这一目录的词典数据 + 其目录内 MIT LICENSE，**不得**取仓库根 GPL 文本作为该数据源的许可 |
| Q10 | crate-ci/typos 误拼对照 | `assets/lexicon/05_english/sources/typos_LICENSE-MIT.txt` | **MIT / Apache-2.0 双许可** | ⚠️ **仅数据** | 上游根目录同时存在 `LICENSE-MIT` 与 `LICENSE-APACHE`；随包 `typos_LICENSE-MIT.txt:1-2` "Copyright (c) Individual contributors / Permission is hereby granted, free of charge…" | 取 MIT 支（qingjian 同选择）；仅误拼对照，不做候选词源 |
| Q11 | emoji（Unicode CLDR annotations） | `assets/emoji/emoji-{zh,en}.tsv`、`assets/emoji/LICENSE-unicode.txt` | **Unicode License v3** | ✅ 可 | `docs/design/landscape.md:42` "Unicode CLDR 中文与英文 annotations… Unicode License v3（宽松，需保留版权声明）" | 需随包保留版权声明；**本轮未纳入**（许可可迁，落库位置待定，见 §1.2 / §5.2） |
| Q12 | 词汇等级（CEFR-J / Octanove / JLPT） | `assets/levels/` | CEFR-J 免费须署名 / CC BY-SA 4.0 / CC BY | ⏸️ 本次不评估 | `docs/design/landscape.md:41` | 属"统计/展示"层，不进候选窗口；本次不纳入迁移范围 |
| Q13 | 雾凇拼音（rime-ice，GPL-3.0-only） | **已彻底移除** | GPL-3.0-only | ❌ 不可 | `docs/design/landscape.md:33` "2026-09-05 起取代雾凇拼音（GPL-3.0 only，与本项目不兼容，已从数据目录与工具里移除）"；`:51` "许可与本项目不兼容的数据（雾凇拼音）已不再使用，连开发测试也不用，免得产品数据被它污染"；`:71` "雾凇拼音（GPL）已彻底移除，不要再引入" | **先例**：qingjian 已因 GPL 兼容性把雾凇整体移出。灵犀保持同样判断：GPL 数据留在 `base.lx`（下载分发），不进 `seed.lx`（安装包） |
| Q14 | qingjian 名称与 logo | — | **未授权** | ❌ 不可 | `docs/design/landscape.md:47` "代码：GPL-3.0-or-later… 名字与 logo 不授权。" | 不使用其品牌标识 |

### 3.2 qingjian 结论

- **代码不可用**：GPL-3.0-or-later，红线明列"依赖、复制代码"为禁止项。qingjian 本身是参考项目，只学设计。
- **数据按源逐个判**：qingjian 自己的"许可策略"就是逐源判定（`landscape.md:52`），灵犀沿用同一方法。
- **最有用的一份是 THUOCL**：MIT + 领域词，正好落在"类别词库"这一层。
- **英文三件套可用但用不上**：键空间限制（§1.3）使其当前只能作为数据资产躺着。

---

## 4. librime / rime-ice / rime-wanxiang 三库清单

### 4.1 librime

**代码 = BSD-3-Clause，不是 GPL。** 红线表 `| squirrel / librime | GPL-3.0 / BSD-3 |` 是两个项目一行，读作 squirrel=GPL-3.0、librime=BSD-3。

| 项 | 结论 | 证据（路径 + 原文） |
|---|---|---|
| 根 LICENSE | BSD-3-Clause | `LICENSE:1` "Copyright (c) 2014, RIME Developers"；`:8-18` 三条 bullet（保留声明 / 二进制复现 / 不许用作者名背书） |
| README 自述 | 3-Clause BSD | `README.md:7` "License-BSD%203--Clause-blue.svg"；`README.md:17` "The 3-Clause BSD License" |
| 改许可历史 | 2014-12-29 起为 BSD | `git log --follow -- LICENSE` → `918b67d1 2014-12-29 switch to the (3-Clause) BSD License.`（diffstat `LICENSE | 704 ++------------------------`，从 GPL 全文缩为 30 行 BSD） |
| 源码文件头 | BSD | `src/rime/candidate.cc:3` "// Distributed under the BSD License" |
| GPL 载体 | 仅一个**数据文件** | `data/minimal/cangjie5.dict.yaml:10` "# License: GPL"（79,339 条码表） |
| 仓库内 GPL 标记 | 其余均为**外部仓库**说明 | `README.md:108` "GPL-licensed code"（指 `librime-legacy`）；`src/rime/` 下无 `legacy/` 目录 |
| 第三方依赖 | 全部宽松，无 GPL | `README.md:126-132` Boost(BSL)、glog(BSD-3)、googletest(BSD-3)、leveldb(BSD-3)、marisa-trie(BSD-2/LGPL-2.1)、opencc(Apache-2.0)、yaml-cpp(MIT)；`deps/*` 为空 submodule，**许可全文不在本仓库** |
| squirrel | GPL-3.0 | `squirrel/LICENSE.txt:1-2` "GNU GENERAL PUBLIC LICENSE / Version 3, 29 June 2007"；其 `librime` 子模块目录为空 |

**数据判定**

| 资产 | 判定 | 证据 |
|---|---|---|
| `data/minimal/cangjie5.dict.yaml`（79,339 条） | ❌ DESIGN-STUDY ONLY (GPL) | `cangjie5.dict.yaml:10` "# License: GPL"（仓库级 BSD 不覆盖此文件） |
| `data/minimal/luna_pinyin.dict.yaml`（29,231 条） | ❌ UNCLEAR | `:11` "# * CC-CEDICT"、`:17` "# * Chewing - 新酷音"（GPL-3.0）、`:14` Android PinyinIME、`:20` 三拼簡繁詞庫 0.9；文件本身无许可声明、无逐条归属 |
| `data/minimal/essay.txt`（297,731 行） | ❌ UNCLEAR | 文件**无头部**（首行即数据 `〇\t981`）；唯一提交 `8d7aa5a4 2014-02-23 preset_vocabulary: load essay.txt` 未说明来源 |
| `data/minimal/symbols.yaml`（233 行） | ⚠️ 可但无价值 | `:1-3` "# Rime's punctuation and symbols / # encoding: utf-8 / config_version: \"0.8.1\""，无第三方致谢；灵犀 `crates/format/src/symbols.rs` 已有等价能力 |
| `data/minimal/default.yaml` / `*.schema.yaml` | ⚠️ 可（BSD-3）但无实益 | `default.yaml:7-8` 把 `luna_pinyin` 与 **GPL 的 cangjie5** 列为默认方案；迁 schema 不得连带这两个词表 |
| `data/test/dictionary_test.dict.yaml`（4,664 条） | ⚠️ 可（Apache-2.0）但无实益 | `:4-5` "The original data is imported from android open source project. / http://android.git.kernel.org/?p=platform/packages/inputmethods/PinyinIME.git"（原文 `exerpt` 为上游拼写错误） |
| `test/generate_pinyin_syllables.js`（421 条音节频次） | ❌ UNCLEAR | 表内无出处；提交 `d3b8ca19 2019-02-13 test: generate random pinyin syllables for testing [ci skip]` 未说明频次来源 |

**librime 结论**：**不提供任何"既合法又有用"的迁移资产。** 代码 BSD-3 合法但红线禁止封装/复制且 Rust 侧用不上；数据里一份 GPL、两份出处不明，唯一干净的 `symbols.yaml` 只有 233 行。继续只做设计参考。

### 4.2 rime-ice

**仓库许可 = GPL-3.0-only，且没有 code/data 切分**，因此 GPL 覆盖词典数据。

| 项 | 结论 | 证据 |
|---|---|---|
| 仓库许可 | GPL-3.0-**only** | `README.md:461-463` "## 许可证 / GPL-3.0 (only) License."；`LICENSE:1-2` "GNU GENERAL PUBLIC LICENSE / Version 3, 29 June 2007" |
| 为什么是 -only 而不是 -or-later | 授权授予在 README | `LICENSE:639-640` 的 "either version 3 … or any later version" 位于 GPLv3 原文附录模板，不是本项目授权语句 |
| 覆盖范围 | 代码 + 全部数据 | README 许可段落只有一行，无"仅代码/数据另有授权"例外条款；`AGENTS.md` 全文无许可指引 |
| 唯一来源台账 | `others/docs/Credits.md` | 全仓库唯一 |

**中文词库（`cn_dicts/`）**

| 文件 | 条目 | 判定 | 证据 |
|---|---:|---|---|
| `base.dict.yaml` | 543,118 | ⚠️ DESIGN-STUDY ONLY (GPL) | `:9-13` "词库组成：- 华宇野风系统词库 - 清华大学开源词库 THUOCL - 现代汉语常用词表 - 腾讯词向量" |
| `ext.dict.yaml` | 339,186 | ⚠️ GPL + LGPL-3.0 | `:16` "- 简化字八股文 https://github.com/rime/rime-essay-simp" |
| `tencent.dict.yaml` | 981,544 | ⚠️ GPL + CC BY 3.0 | `:9` "腾讯词向量 … 感谢 @Huandeep 整理" |
| `8105.dict.yaml` | 8,757 | ❌ UNCLEAR | `:9` "使用的数据：https://zh.wiktionary.org/wiki/Appendix:汉语拼音索引/通用规范汉字表"（底层可宽松，但权重层是 rime-ice 自有 GPL 加工） |
| `41448.dict.yaml` | 46,019 | ❌ UNCLEAR | `:10-11` "字来自 Unihan … kMandarin / 音来自汉典 https://github.com/mozillazg/pinyin-data/ > zdic.txt"（同上，权重层自有 GPL） |
| `others.dict.yaml` | 905 | ⚠️ GPL 自有 | 无外部来源标注 |

**英文词库（`en_dicts/`）—— 本次调查最关键的问题**

```
en_dicts/en.dict.yaml:12   # 来源：
en_dicts/en.dict.yaml:13   # 常见两万词 [20k.txt](https://github.com/first20hours/google-10000-english/)
en_dicts/en.dict.yaml:14   # 合并不重复的 1000 多左右 [融合拼音方案](https://github.com/tumuyan/rime-melt) 的英文词库
```

| 子集 | 条目 | 上游许可 | 判定 |
|---|---:|---|---|
| `first20hours/google-10000-english` `20k.txt` | 18,103（85.0%） | **LDC 授权，商业受限** | ❌ 不可再分发 |
| `tumuyan/rime-melt` `melt_eng.dict.yaml` | 949（4.5%） | **UNCLEAR** | ❌ 不可 |
| rime-ice 社区自有 | ~2,240 + en_ext 2,606 | GPL-3.0-only | ⚠️ 仅大而全 |

上游 `first20hours/google-10000-english` `LICENSE.md` 原文：

> "Data files are derived from the *Google Web Trillion Word Corpus* … and distributed by the [Linguistic Data Consortium] … Educational and personal/research use of this data is permitted under the LDC license, Norvig's MIT license for his contributions, and US fair use doctrine. **I do not recommend using this data for commercial purposes without licensing it from the Linguistic Data Consortium.**"

`rime-melt` 侧：仓库 `LICENSE` 是 Apache-2.0，但其 README 明确 "授权仅限于已明确标注由作者 tumuyan 制作的文件，其他文件遵循相应项目的授权"，而 `melt_eng.dict.yaml` 头写 "原作version 2017.03.31 by tanzi 修订version by tumuyan" → **不适用 Apache-2.0**，原始词表无任何许可声明 → UNCLEAR。

**版本差异（灵犀 pin → 上游 HEAD）**：`158d8a21` → `da1fbe6` 只动 `cn_dicts/`（base +274 / ext +7 / tencent +511，净 +792），`LICENSE`、`README.md`、`others/docs/Credits.md` **逐字节相同**（`git diff` 对这三个文件输出 0 行）→ **许可无变化**。

**rime-ice 结论**：保持现状——它是 GPL "大而全" `base.lx` 的来源，**只下载分发，永不打包**。其英文词库**不是**干净的可商用列表，不得进入 `seed.lx`。

### 4.3 rime-wanxiang

**仓库许可 = CC BY 4.0**（既非 MIT 也非 GPL）。

| 项 | 结论 | 证据 |
|---|---|---|
| 许可类型 | CC BY 4.0 | `LICENSE:1` "Attribution 4.0 International"；`LICENSE:57` "Creative Commons Attribution 4.0 International Public License" |
| README 徽章 | CC BY 4.0 | `README.md:10` "License-CC%20BY%204.0-lightgrey.svg" |
| 覆盖范围 | 仓库级单一许可，无逐文件例外 | 全仓库只有 `LICENSE` 一个许可文件（无 `NOTICE`/`COPYING`/`LICENSE-SCOPE.md`）；`dicts/*.dict.yaml` 头部只有 "# Rime dictionary / # encoding: utf-8"，**无许可行** |
| 署名义务 | 分享/修改时须保留署名 | `LICENSE:215-232` "If You Share the Licensed Material (including in modified form), You must: … retain … identification of the creator(s) … a copyright notice; a notice that refers to this Public License" |
| 数据库权利 | 明确授予 | `LICENSE:262` "Section 4 -- Sui Generis Database Rights" |
| 与 `seed.lx` 表达式 | **不匹配** | `core/Makefile:102` `--license "MIT AND Unicode-3.0"`；CC BY 4.0 放不进去 |
| 与 GPL 的兼容性 | **未验证**（需法律判断） | CC 官方 FAQ 只正面声明 BY-SA 4.0 → GPLv3 单向兼容；BY 4.0 → GPLv3 无正面结论 |

**上游数据仓库 `amzxyz/rime-wanxiang-data` 的许可边界**（关键）：

```
LICENSE-SCOPE.md:8   在没有单独声明的前提下，本项目自行维护的词库、拼音数据、文档和数据说明按根目录 `LICENSE` 执行。   → 词库数据 = CC BY 4.0
LICENSE-SCOPE.md:12  除另有说明外，本仓库中的 Python、Kotlin、Shell、PowerShell 及其他原创程序代码，当前未授予独立的复制、修改、再分发或商业使用许可。   → 上游脚本代码 = 保留所有权利
LICENSE-SCOPE.md:20  由 CI 从第三方源码复制、编译或生成的文件仍保留其来源组件的许可证，不因为生成位置发生变化而改变授权边界。
```

**中文词库（`dicts/`，12 个文件，≈55.2 MiB）—— 全部 UNCLEAR**

| 词库 | 条目 | 判定 | 证据 |
|---|---:|---|---|
| `jichu.dict.yaml` | 1,493,569 | ❌ UNCLEAR | 头部无来源 URL（`:1-3` "# Rime dictionary / # encoding: utf-8 / # ------基础词库-------"）；上游语料未具名 |
| `zi.dict.yaml` | 51,050 | ❌ UNCLEAR | `:3` "#https://github.com/amzxyz/RIME-LMDG"；上游 `README.md:6` "**基于汉典基础上手动维护更多读音**"（商业站来源未授权） |
| `cuoyin`/`duoyin`/`diming`/`mingren`/`renming`/`yiren` | 196 / 4,730 / 89,419 / 21,793 / 19,208 / 14,257 | ❌ UNCLEAR | 同源链路（`.github/workflows/sync_dicts.yml:39-40` 每晚同步 8 个中文词库） |
| `abbrev`/`t9_abbrev`/`mixed` | 34,124 / 31,532 / 1,808 | ❌ UNCLEAR | `:3-4` 同一来源注释，无独立来源/许可声明 |
| `dicts/en.dict.yaml` | 73,162 词 | ❌ 不进 `seed.lx`；最多大而全，且商业受限 | 见下 |

**中文词库的关键量化结论**：**不是 rime-ice 的复制品**。与 `iDvel/rime-ice` `cn_dicts/` 逐行 exact 比对（词\t音\t权重三列），重叠仅 **1 行**（表头）；仅**词形集合**重叠较高（jichu ∩ ice base = 340,385 = 22.8%，∩ tencent = 412,632 = 27.6%）。即共用汉语词表，但**权重与读音为自建**。→ 不需要按 GPL 处理，但**也不等于已证实的宽松许可**。

**底层语料未具名**（决定性问题）：

```
上游 README.md:5   在庞大且多样的中文语料库基础上，我们构建了一个性能优异、覆盖面广的中文语法模型和高效的词库。此次发布的语法模型和词库构建，融合了来自社区问答、博文互动、公众号、百科词条、新闻报道、歌词、诗词文学、歇后语、绕口令、酒店外卖评论、法律文献、地区描述、文学作品以及诗词等多领域的内容，总体语料~~32G~~48G规模
```

只列"领域"不列"文件/来源"。因此：许可面是 CC BY 4.0，**语料面未验证**。另有 `custom/jm_flypy.txt` 明确来自商业输入法导出件：

```
custom/jm_flypy.txt:6   ## 自定义短语-小鹤（提取自小鹤音形 搜狗、百度.txt 文件，包含完整的8105字。…）
```

**英文词库 `dicts/en.dict.yaml` 的血统**：

| 证据 | 内容 |
|---|---|
| `CHANGELOG.md:6647` | "**en:** 同步雾凇英文词库并去重"（2025-07-22，提交 `dde7bf3`） |
| 该版本实测 | 21,794 词中 **21,598 词（99.1%）**出现在 rime-ice `en_dicts/` 词集 |
| HEAD 实测 | 与 rime-ice 重合 21,638 词（29.6%）；**仅 wanxiang 独有 50,608 词**，来源未在任何文件中说明；全部权重来源未具名 |
| 文件头 | `dicts/en.dict.yaml:1-6` 无任何来源注释 |

→ 英文词库 = **GPL-3.0-only 血统 + LDC 商业限制 + 50,608 词未署名来源**。**不得进入 `seed.lx`**。

**宽松许可的可取部分**

| 资产 | 许可 | 判定 | 证据 |
|---|---|---|---|
| `opencc/wanxiang/STCharacters.txt`、`STPhrases.txt`、`TWVariants.txt`、`HKVariants.txt` | Apache-2.0（`BYVoid/OpenCC`） | ✅ 可 | 本地键集是上游 master 的严格子集（STCharacters 3,979 ⊂ 4,028；STPhrases 49,107 vs 49,261），上游 LICENSE 首行 "Apache License / Version 2.0, January 2004" |
| `wanxiang_symbols.yaml` | BSD-3（Squirrel 复制件） | ✅ 可 | `wanxiang_symbols.yaml:4` "# copy from /Library/Input Methods/Squirrel.app/Contents/SharedSupport/symbols.yaml" |
| `lua/wanxiang/librime.lua` | BSD-3-Clause | ⚠️ 可但需另议 | `lua/wanxiang/librime.lua:3-5` "-- from https://github.com/hchunhui/librime-lua/… / -- Copyright (c) 2021, librime-lua Developers / -- This software is licensed under the BSD-3-Clause license."；引入它等于引入 librime-lua 运行时 |
| `opencc/wanxiang/emoji.txt` | 未验证 | ❌ UNCLEAR | 136 KB 表情映射，无来源头，未与上游 OpenCC 对齐验证 |

---

## 5. 迁移决策与落库位置

### 5.1 三层落库

以下是**已经落地**的三层 + 一份数据资产。三层是**嵌套**关系（基础 ⊂ 类别 ⊂ 大而全）：每层的词条集合都包含基础词库的全量。层与词的归属以 `core/dictionaries.toml` 为准：

```
      ┌───────────────────────────────────────────────────────────────────────────┐
      │ 类别词库 category.lx     │ 基础词库全量 + THUOCL 11 类领域词 (MIT)          │
      │ MIT AND Unicode-3.0      │ 去重基准 = 基础词库（不是 rime-ice）             │
      │ 构建即产出，引擎当前     │ 读音：phrase-pinyin-data 命中 / pinyin-data 逐字 │
      │ 不加载（artifact）       │ 权重：灵犀自有语料重算（LCCC，许可隔离）         │
      │ ≤ 12 MiB（实测 7.24 MiB） │ 门槛：LCCC 计数 ≥ 2；同一批词并入 base.lx       │
      │                          │ NOTICE-category.txt 同发                        │
      └───────────────────────────────────────────────────────────────────────────┘
      ┌───────────────────────────────────────────────────────────────────────────┐
      │ 基础词库 seed.lx         │ pinyin-data + phrase-pinyin-data (MIT)           │
      │ MIT AND Unicode-3.0      │ Unihan kMandarin_8105 (Unicode-3.0)              │
      │ 随 App 打包，≤ 8 MiB     │ LCCC (MIT) 作语言模型语料                        │
      │ （bundled）              │ 55,679 条词条 / 55,205 词形                     │
      │ 允许用户替换             │ 不含类别词：类别词只在 category.lx / base.lx     │
      └───────────────────────────────────────────────────────────────────────────┘
      ┌───────────────────────────────────────────────────────────────────────────┐
      │ 大而全词库 base.lx       │ rime-ice cn_dicts (GPL-3.0-only)                 │
      │ GPL-3.0-only             │ + 基础词库独有的 2,586 词形（merge-vocab 补入）  │
      │ 首启下载，永不打包       │ + THUOCL 类别词 (MIT)                            │
      │ ≤ 60 MiB（40 WARN）      │ + Wikipedia / LCCC 语言模型统计                  │
      │                          │ 与 NOTICE-base.txt 一起分发                      │
      └───────────────────────────────────────────────────────────────────────────┘
      ┌───────────────────────────────────────────────────────────────────────────┐
      │ 英文词表 english-words   │ ESDB (MIT-like) + CSpell software-terms (MIT)    │
      │ （数据资产，不打包）     │ + typos (MIT)                                    │
      │ 只产出 TSV               │ 未来英文输入通道的候选源                         │
      │ 不进任何 .lx             │                                                  │
      │ 原因：键空间只有         │                                                  │
      │ 414 个拼音音节           │                                                  │
      └───────────────────────────────────────────────────────────────────────────┘
```

**THUOCL 的可编码过滤事实**：上游原始 156,289 个唯一词形中，有 8,259 条的拼音键空间不可编码，已在 `core/tools/corpus/corpus/lexicon/thuocl.py` 过滤掉——3,146 条含非汉字字符、5,111 条超过 8 个音节、2 条含空白——剩 **148,032** 个可编码词形。THUOCL 与基础词库的交集为 7,131（含不可编码项），因此**类别层新增 ≈ 140,901** 个词形。

**嵌套关系带来的构建事实**：基础词库 55,205 词形里有 **2,586 个 rime-ice 没有**。既然「其它词库都是基础词库的扩充」，大而全必须补进这 2,586 个词——这一步由 `merge-vocab --base vocab-rime.tsv --add vocab-basic.tsv` 完成（base 赢，base 的行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条），产出的 `vocab-comprehensive.tsv` 才是大而全的并入基准。

**嵌套关系在产物层的验证**：仅靠词表层（约 140,901 个类别词正确并入）不够——打包时 `pack` 会按 `--max-entries` 裁剪，而大而全词库里基础层与类别层的词大多来自 rime-ice 行（`flags = 0`），不标记就会被 `c_eff` 裁掉。首次全量构建实测：大而全词库**缺 17,495 个基础词、46,501 个类别词**（全是 3 字以上的低频词，如"阿巴拉契亚山""阿尔法射线"）。因此导入链现在给两层打标（`FLAG_BASIC` / `FLAG_CATEGORY`），裁剪时按「≤ 2 字 → 基础层 → 类别层 → 其余按 `c_eff`」预留名额。修复后重新导出三本 `.lx` 的全部词条做集合比对：

| 关系 | 修复前缺失 | 修复后缺失 |
|---|---:|---:|
| 基础 ⊂ 类别 | 0 | **0** |
| 类别 ⊂ 大而全 | 46,501 | **0** |
| 基础 ⊂ 大而全 | 17,495 | **0** |

验证方法：`cargo run -p dict --example dump_words -- data/out/<tier>.lx` 导出词条后做集合差集；这个检查应当成为每次改词库后的必做项。

### 5.2 取什么

| 迁入物 | 落到哪 | 许可表达式怎么写 | 前置动作 |
|---|---|---|---|
| THUOCL 11 类领域词 | **类别词库 `category.lx`**（独立产物，同一批词也并入 `base.lx`） | 类别层：`MIT AND Unicode-3.0`；大而全层：并入后仍为 `GPL-3.0-only` | `core/assets/licenses/thuocl/` 的 `LICENSE` + `SOURCE.md`；`sources.toml` 增加 `[thuocl]`（钉 commit）；`import-lexicon` 读入（均已完成，见 §5.5） |
| CLDR emoji（zh/en） | **本轮未纳入**（许可可迁，落库位置待定） | 将来入层时追加 `AND Unicode-3.0` | 待后续按同一流程准入 |
| OpenCC `STCharacters`/`STPhrases` | **本轮未纳入**（许可可迁，落库位置待定） | 将来入层时追加 `AND Apache-2.0` | 待后续按同一流程准入 |
| Squirrel `symbols.yaml` | **本轮未纳入**（许可可迁，落库位置待定） | 将来入层时追加 `AND BSD-3-Clause` | 待后续按同一流程准入 |
| ESDB / CSpell software-terms / typos | **英文词表（数据文件）** `english-words` | 不进 `.lx` 许可表达式（资产自身 `MIT`） | `core/assets/licenses/{esdb,cspell-software-terms,typos}/`；`SOURCE.md` 注明"当前不参与打包，原因：`.lx` 键空间仅覆盖拼音音节（`crates/pinyin/src/syllable.rs`）" |

本轮实际落地的迁移只有 **THUOCL 一项**（上表其余四项：英文三件套作为数据资产落地，CLDR / OpenCC / symbols 未纳入）。

### 5.3 拒什么

| 拒的东西 | 拒的理由（一句） |
|---|---|
| 通用规范汉字表 8105 转录（iDvel）、常用词表（liuxilu）、shengdoushi 分级表 | 上游仓库无任何许可声明 —— "官方文件的转录"不是授权 |
| librime `cangjie5.dict.yaml` | 文件头自述 `# License: GPL` |
| librime `luna_pinyin.dict.yaml`、`essay.txt` | 无声明 / 混合 copyleft（CC-CEDICT share-alike + Chewing GPL） |
| rime-ice `en_dicts/en.dict.yaml` | 85% 条目源自 LDC 语料，上游明确不建议商业使用 |
| rime-wanxiang `dicts/` 中文词库 | 底层 48G 语料未具名，语料级再分发权未验证 |
| rime-wanxiang `custom/jm_flypy.txt` | 搜狗/百度导出件 |
| qingjian LLM 标注读音、词频 | 与灵犀自有读音机制、语料重算冲突 |
| librime 代码、squirrel、rime-wanxiang 的 lua 运行时 | 红线禁止封装/复制；或引入第三方 UI/引擎依赖 |

### 5.4 与既有约定的一致性

- `base.lx` 保持 `GPL-3.0-only`，来源仍是 rime-ice，**规则不变**（`docs/governance/licensing-redlines.md:14`、`:19`）；并入 THUOCL 类别词后仍是 `GPL-3.0-only`（GPL 3.0-only 与 MIT 数据相容，且整体许可按最严格者收敛）。
- `seed.lx` 保持 `MIT AND Unicode-3.0`，**不新增任何依赖、不新增任何词条来源**；类别词不进 `seed.lx`，而是走独立产物 `category.lx`，它的许可表达式、体积门禁（12 MiB，全量实测 7.24 MiB）与 `NOTICE-category.txt` 都独立于 `seed.lx` 的 8 MiB 门禁。类别层的体积门禁比大而全小，是因为类别层词条少（71,573 vs 600,000）——**门禁是防失控上限，不是层级标识**，实测后已从 60 MiB 收紧到 20 MiB 再到 12 MiB。类别层的语料语言模型是**自己的** `counts/category`（仅 LCCC），不与 `counts/base` 共用：维基是 share-alike，维基派生的 LM 不能藏在标着 `MIT AND Unicode-3.0` 的产物里。

类别层的词频门槛（`--min-category-count 2`，判据是 LCCC 里的切分计数）实测会滤掉大部分领域词：138,615 个 THUOCL 类别词里 122,721 个没过门槛（它们在通用语料里太罕见），类别词库最终 71,573 个词条 = 基础词库 55,679 + 通过门槛的 THUOCL 词 15,894。**全量 THUOCL 类别词不受门槛限制地保留在大而全词库里**（`base.lx` 的 `--min-category-count` 为 0，预留 121,305 个类别词名额），所以「宽松许可 + 语料验证过的常用领域词」用 `category.lx`，「全量领域词」用 `base.lx`。
- `docs/data/base-lx-recipe.md` 的构建步骤与 `core/Makefile` 的 `NOTICE_SRCS_SEED` / `NOTICE_SRCS_BASE` / `NOTICE_SRCS_CATEGORY` 需与本报告 §7 的规则同步。

### 5.5 本轮实际落地清单

本轮调查与迁移同批完成。落地的文件与命令如下（一切数值结果以构建报告 `data/generated/report-*.md` 为准）：

| 类别 | 落地内容 |
|---|---|
| 注册表 | `core/dictionaries.toml` —— 三层词库（`basic` / `category` / `comprehensive`）与数据资产（`english-words`）的全部字段：`id` / `display_name` / `file` / `license` / `delivery` / `sources` / `notice` / `merged_into` / `min_count` / `size_limit` / `vocab_file` / `vocab_baseline` / `lexicon_words`。机器校验**已实现**：`core/tools/corpus/corpus/policy.py` 的 10 项检查（第 9 项"分层接线"：基线层词表在本层派生闭包里、`lexicon_words` 确实并入、`merged_into` 双向一致、基线关系无环；第 10 项"语料来源声明"：计数字典用到的语料来源必须同时登记在注册表与 `--source` 里，维基这类 share-alike 语料不得进入宽松产物）+ `core/Makefile` 的 `check-policy` 目标（检查项清单见 SOP §6.1，已实现状态见 SOP §6.3） |
| 许可材料 | `core/assets/licenses/{thuocl,esdb,cspell-software-terms,typos}/`，每个目录两个文件：`LICENSE`（上游原文逐字）+ `SOURCE.md`（上游 / 钉死版本 / 许可（依据）/ 取用范围 / 说明） |
| 迁移工具 | `core/tools/corpus/corpus/lexicon/`；`uv run --directory tools/corpus python -m corpus.cli lexicon thuocl\|english`（即 `core/Makefile` 的 `$(PY)`，由 `lexicon` 目标调用），产出 `thuocl-words.tsv` / `english-words.tsv` / `english-typos.tsv` 与逐源报告 |
| 导入 | `core/tools/lx-build` 的 `import-lexicon` 子命令（`core/Makefile` 的 `vocab` 目标）：**类别层**以基础词库 `vocab-basic.tsv` 为去重基准（产出 `vocab-category.tsv` = 基础 + 类别词，`vocab-category-only.tsv` = 仅基础没有的类别词）；**大而全**以 `vocab-comprehensive.tsv`（= rime-ice ∪ 基础词库）为去重基准（产出 `vocab-base.tsv`） |
| 合并 | `core/tools/lx-build` 的 `merge-vocab` 子命令（`core/Makefile` 的 `vocab` 目标）：`--base vocab-rime.tsv --add vocab-basic.tsv --out vocab-comprehensive.tsv --report report-merge.md`；base 赢，base 行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条，补进基础词库独有的 2,586 个词形 |
| 分层标记 | `merge-vocab --add-flag basic` 与 `import-lexicon --base-flag basic` / 类别词打标：给基础层词打 `FLAG_BASIC`（`core/crates/dict/src/record.rs`），给类别词打 `FLAG_CATEGORY`。标记是嵌套关系在产物层成立的**唯一手段**——大而全词库里基础层与类别层的词大多来自 rime-ice 行（`flags = 0`），不标记就会被 `c_eff` 裁掉 |
| 打包 | `pack` 的 `--display-name` / `--description` / `--min-category-count`；`core/Makefile` 的 `seed` / `category` / `base` 目标，以及 `lexicon` / `vocab` / `category` 三个新目标 |
| 产物 | `data/out/{seed,base,category}.lx` 与 `NOTICE-{seed,category,base}.txt`，**均在 gitignore 内，不入库** |
| 规程 | `docs/governance/dictionary-management.md` —— 词库管理标准流程 SOP（本轮新建），词库变更的唯一操作规程 |

---

## 6. 去重与分级规则

以下七条为**迁移任何新词表时必须遵守**的规则，缺一不可。

| # | 规则 | 具体做法 | 落地位置 |
|---|---|---|---|
| **a** | **同词多源 → 只留一条，领域标签合并** | 多个来源出现同一词条时只保留一条记录；该词的"领域标签"取各来源类别的**并集**（THUOCL 的 11 类 + 其它来源的领域标注），不因为多源出现就多写几条 | 导入层（`lx-build import-lexicon`，不是运行时） |
| **b** | **每层 = 基础词库 ∪ 该层扩充；基准层已有的词 → 基准层赢，新表不重复添加** | 三层是嵌套的，**去重基准逐层不同**：<br>· 类别层的基准是**基础词库**（`vocab-basic.tsv`）——THUOCL 里已在基础词库中的词直接跳过，保留基础那一条的原有读音与权重；`import-lexicon --vocab vocab-basic.tsv` 产出 `vocab-category.tsv`（基础 + 类别词，即 `category.lx` 的词表）与 `vocab-category-only.tsv`（仅基础词库没有的类别词，审计用）。<br>· 大而全的基准是**rime-ice ∪ 基础词库**（`vocab-comprehensive.tsv`）——由 `merge-vocab --base vocab-rime.tsv --add vocab-basic.tsv` 产生（base 赢，base 行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条）。这一步不是可选的：基础词库 55,205 词形里有 **2,586 个 rime-ice 没有**，不补就与「其它词库都是基础词库的扩充」矛盾（补词后大而全约 1,889,493 条）。<br>· 再由 `import-lexicon --vocab vocab-comprehensive.tsv` 产出 `vocab-base.tsv`（大而全 + THUOCL 类别词，即 `base.lx` 的词表）。<br>· 去重基准是**词表文本集合**，不是频次 | 导入层；基准文件分别是 `vocab-basic.tsv`（类别层）与 `vocab-comprehensive.tsv`（大而全层），均在 `core/Makefile` 的 `vocab` 目标产出 |
| **c** | **读音只来自两个受控来源，逐字回退必须标记为推断** | 读音依次取：`phrase-pinyin-data`（`pinyin.txt`）**整词命中** → 否则用 `pinyin-data`（`kMandarin_8105.txt`）的**逐字主读音**拼接，且该条必须标记为 **inferred**（现有 `inferred` 统计列见 `docs/data/reports/2026-09-20-import-base.md`）。**不接受**任何第三方给的读音（包括 THUOCL 的 DF、UTF-8 权重表的读音列） | `import-rime` / `import-lexicon` 的 `--primary` / `--char-fallback` / `--phrases` 参数链 |
| **d** | **权重只来自灵犀自有语料，上游 DF 一律丢弃** | THUOCL 的 DF、jieba 的词频、任何上游的权重列**全部丢弃**；权重由 `lx-build count` 在 Wikipedia（20231101.zh）+ LCCC-base 上重算。混源时必须**分源归一**（现有 `score.rs` 的伪计数 `kappa * weight.max(1) / mean` 用的是全体均值，混源必须先各自归一再合并）。**语料频次门槛只用于 `category.lx`**：`min_count = 2` 表示打包时丢掉在灵犀自有语料里出现 < 2 次的类别词；判据是**语料原始计数**，不是打分用的伪计数 `c_eff`——`core/tools/lx-build/src/score.rs:69-77` 对类别词按 `count` 卡门槛，而 `c_eff = count as f64 * f64::from(entry.prior) + pseudo`（`score.rs:81`）带伪计数地板，计数 0 的词也能拿到正值，用它当门槛就失去了"语料里真的见过"的含义。`base.lx` 里的同一批类别词**不设门槛**（`min_count = 0`），因为大而全词库的定义就是覆盖优先。门槛实现为 `pack --min-category-count`（`core/Makefile:54` `CATEGORY_MIN_COUNT ?= 2`） | `lx-build count`（`core/Makefile` 的 `counts` 目标）+ `pack` 的 `--min-category-count` |
| **e** | **上游数据无显式授权声明 = 拒绝** | 判定以"上游文件/仓库有可引用的授权文本"为准；来源说明、数据集名称、上游作者自述**都不构成授权**。"MIT-like""NOASSERTION""GPL 仓库里的 MIT 文件头"这些标签都不能替代原文核对 | 人工尽调 + `core/assets/licenses/<id>/SOURCE.md` 记录 |
| **f** | **裁剪必须给基础层与类别层预留名额** | 类别词在语料里频次低（伪计数 `c_eff` 只有地板值），基础层的词在 rime-ice 行里同样不受保护（`flags = 0`），`pack` 的 `--max-entries` 裁剪若单纯按 `c_eff` 降序，会把两者都挤掉，「大而全词库内含基础与类别词」就落空。裁剪顺序固定为：**≤ 2 字词全留** → **全部 `FLAG_BASIC` 词条按 `c_eff` 降序预留名额** → **全部 `FLAG_CATEGORY` 词条同样预留名额**（同一条词同时带两位时由基础层先认领，只占一份）→ **其余词条按 `c_eff` 降序**补到上限；名额连两层都装不下时从类别层开始截断，再截基础层 | `core/tools/lx-build/src/score.rs` 的 `prune()`（配套统计字段 `reserved_basic` / `reserved_category` / `pruned_basic` / `pruned_category` / `pruned`）；标记由 `merge-vocab --add-flag` / `import-lexicon --base-flag` 写入 |
| **g** | **门槛只砍“纯扩充词”，保留层不参与门槛** | 语料频次门槛（`--min-category-count`）与歧义过滤（`--ambiguous-min-count`）都**豁免带 `FLAG_BASIC` / `FLAG_CATEGORY` 的词条**：门槛一旦砍掉保留层的词，嵌套关系就会在产物上断开（实测会掉 438 个基础词、138 个类别词）。代价是保留层里留下一千多条低频条目（读音推断可能不够准），这是"底座完整 + 领域覆盖"与"严格频次过滤"之间的取舍，取前者 | `core/tools/lx-build/src/score.rs` 的 `min_category_count` / `ambiguous_min_count` 判定；例外规则已写进 `docs/data/base-lx-recipe.md` 与 `docs/governance/dictionary-management.md` |

---

## 7. 命名与许可标注规范

### 7.1 命名规则

每个词库产物必须同时有**内部 id**（ASCII，写进 META `name`、NOTICE、构建报告与文档）与**中文显示名**（仅用于工程与文档；App 界面不暴露层级选择），两者都必须**描述内容本身**，不得用营销词：

| 层 | 内部 id（META `name`） | 中文显示名 | 产物文件名 | 说明 |
|---|---|---|---|---|
| 基础词库 | `basic` | 基础词库 | `seed.lx` | 文件名不变（宿主按 `seed.lx` 定位词库） |
| 类别词库 | `category` | 类别词库 | `category.lx` | 新增独立产物；具体子表用 `类别词库 · <领域>` 形式（如"类别词库 · 财经"） |
| 大而全词库 | `comprehensive` | 大而全词库 | `base.lx` | 文件名不变（首启下载契约按 `base.lx`）；**不叫"增强版/专业版/超级词库"** |
| 英文词表 | `english-words` | 英文词表 | 无（只产出 TSV） | 数据资产，不是 `.lx` |

**id 与文件名解耦**：`name` 回答"这个词库是什么"（`basic` / `category` / `comprehensive` 描述内容层次），文件名回答"宿主与下载契约怎么找到它"（`seed.lx` / `category.lx` / `base.lx`）。两者不强求一致：改文件名是破坏性变更（要同时改 macOS 宿主与首启下载清单），改 id 只影响 META / NOTICE / 构建报告，所以 `basic` 对 `seed.lx`、`comprehensive` 对 `base.lx` 这种"对不上"的搭配是有意的。事实源仍是 `core/dictionaries.toml`。

**id 顺序与嵌套顺序一致**：`basic` → `category` → `comprehensive` 对应「基础词库 ⊂ 类别词库 ⊂ 大而全词库」的包含关系，不是并列三档。**产物文件名不改**（`seed.lx` / `category.lx` / `base.lx`）：宿主按 `seed.lx` 定位基础词库、首启下载按 `base.lx` 拉取大而全，这两条契约不随分层语义变动。

拒绝的命名："雾凇词库""专业版""增强词库""XX 增强"——它们描述来源或档位，不描述内容，且容易把 GPL/受限来源的名字写进分发物。

### 7.2 NOTICE 规则

**每个来源一个目录，两个文件：**

```
core/assets/licenses/<内部 id>/
├── LICENSE      ← 许可全文，逐字复制，不改写、不摘要
└── SOURCE.md    ← 上游 / 钉死版本 / 许可 / 取用范围 / 已知风险
```

`SOURCE.md` 至少四段（对齐现有 `core/assets/licenses/rime-ice/SOURCE.md` 的字段）：

```markdown
# <内部 id>

- 上游：<仓库 URL>
- 钉死版本：<commit / tag / 版本号>
- 许可：<SPDX id>（依据：<具体文件路径:行号> "<原文引用>"）
- 取用范围：<取了哪些文件、用于哪个产物、什么分发方式>
- 说明：<署名义务、已知来源风险、为何不取用其余部分>
```

**打包产物的 NOTICE 必须内嵌许可全文**（`core/Makefile` 的 `append_licenses` 宏已实现）：`NOTICE-seed.txt` / `NOTICE-base.txt` 逐字追加 `assets/licenses/<x>/LICENSE*`。新增来源时同步更新：

- `core/Makefile` 的 `NOTICE_SRCS_SEED` / `NOTICE_SRCS_BASE` / `NOTICE_SRCS_CATEGORY` 列表；
- `core/tools/corpus/sources.toml` 的 `license` 字段与 `revision`；
- `docs/data/base-lx-recipe.md` 的"产物"与"分发规则"两节；
- `docs/data/reports/` 的当次构建报告。

**同源多许可目录**（如 CSpell）：一个来源可能需要两个目录（`cspell-dicts` 根 GPL-3.0 **不取**，只取 `dictionaries/software-terms/` 的 MIT），`SOURCE.md` 必须写明"只取用 `<path>`，仓库根 `<path>` 不在取用范围内"。

---

## 8. 风险与待确认

| # | 风险 / 待确认 | 影响 | 处置 | 状态 |
|---|---|---|---|---|
| 8.1 | **rime-wanxiang 语料再分发权**：上游 48G 原始语料只列领域不列文件；`zi` 读音"基于汉典基础上手动维护" | 决定万象中文词库能否进入任何产物 | 向 `amzxyz` 书面索取：(a) 语料来源清单 + 再分发声明；(b) `dicts/en.dict.yaml` 完整来源与权重生成方法；(c) `zi` 读音对汉典的授权说明 | **未解决**，需上游回复 |
| 8.2 | **ESDB 的 COCA/NDA 措辞**：`ESDB_Copyright.txt` 内 "Data from the Corpus of Contemporary American English (COCA) was also used… the usage is within the rights given by the NDA that was signed when purchasing the data" | ESDB 的 MIT-like 授权是否覆盖 COCA 派生子集 | 迁入时按"整份 Copyright 原文随包"处理，并在 `SOURCE.md` 记录 COCA 段落原文；英文词表当前不进 `.lx`，风险敞口为零 | 待确认（不阻塞） |
| 8.3 | **librime 的 BSD-3 代码 vs 红线措辞**：红线表写 "squirrel / librime \| GPL-3.0 / BSD-3 … 禁止：封装、复制"，把 librime 的禁止项与 squirrel 并列，但 librime 其实是 BSD-3，**禁止的是项目政策不是法律障碍** | 若将来要改政策，需要重走一遍许可审查 | 本报告按红线执行（不封装、不复制）；同时把"librime 实为 BSD-3"这一事实记录在案，供决策层知悉 | 已记录，待决策 |
| 8.4 | **CSpell 双许可陷阱**：`streetsidesoftware/cspell-dicts` 仓库根 `LICENSE` 是 GPL-3.0，而 `dictionaries/software-terms/LICENSE` 是 MIT | 只取词典不取根 LICENSE；取错会把 GPL 引进宽松包 | 迁入时按 §7.2 建 `cspell-software-terms/` 目录，只放词典目录的 MIT 原文；`SOURCE.md` 显式声明根 GPL 文件不在取用范围 | 已有处置方案 |
| 8.5 | **第三份运行时词库的引擎/FFI/宿主改动**：若要 `category.lx` 或英文词表作为**运行时真正加载**的产物，需要 `.lx` 格式扩展（键空间）、`crates/ffi` 边界与宿主下载/加载逻辑 | 工作量远超"加一份数据" | **已登记为独立里程碑，本轮明确不做**：`category.lx` 只作数据层（`delivery = "artifact"`），本轮不改引擎 `Lexicon` 槽位、不改 `crates/ffi`、不改宿主加载逻辑 | 已登记里程碑，本轮不做 |
| 8.6 | rime-wanxiang `opencc/wanxiang/emoji.txt`、`lua/data/*`、`custom/aux_code.csv` 等来源不明文件 | 无法进任何产物 | 一律 UNCLEAR 拒绝 | 已定 |
| 8.7 | CC BY 4.0 数据并入 GPL-3.0-only 的 `base.lx` 的兼容性 | 若将来引入万象 | CC 官方仅正面声明 BY-SA 4.0 → GPLv3 单向兼容，BY 4.0 → GPLv3 未验证 | 未验证 |
| 8.8 | 类别词库的体积：`category.lx` 是独立产物，硬上限 12 MiB（`core/dictionaries.toml` 的 `size_limit`；三层各有各的语料语言模型——基础层与类别层仅 LCCC、大而全为维基 + LCCC，门禁是防失控上限而非层级标识；全量实测 7,586,616 字节 = 7.24 MiB） | 超限则要裁词或抬高 `min_count` | 按 `make category` 的构建报告实测，体积以构建报告为准；收紧门禁时注册表与 `core/Makefile` 同步改（`make check-policy` 校验两者一致） | 已定（不再影响 `seed.lx` 的 8 MiB 门禁） |
| 8.10 | **保留层豁免频次门槛带来的低频条目**：为保住嵌套，语料频次门槛与歧义过滤都豁免 `FLAG_BASIC` / `FLAG_CATEGORY` 词条，全量构建后保留层里有约 1,576 条低频条目（其中 138 条是 rime-ice 的歧义推断读音） | 这些词的读音可能不准，语料统计支撑薄弱 | 属于“为底座与领域覆盖完整性让渡统计严格性”的显式取舍，已写进 §6 规则 g、SOP §4.3 与构建配方；若将来语料规模变化，`make category` 与 `make base` 重建时会自动重算 | 已定 |
| 8.9 | qingjian 名称与 logo 未授权 | 不得出现在灵犀任何界面/文档 | 引用 qingjian 时只写仓库名与链接 | 已定 |
| 8.11 | **分层预留名额带来的准确率回退**：大而全词库 600,000 个名额里，基础层预留 26,656、类别层预留 121,305，剩下名额给 rime-ice 词；这 147,961 个预留名额把 1,277,271 个低频 rime-ice 3 字以上词挤出词库。实测（2026-10-21 全量构建 + `make eval`）字准确率：留出维基 85.7848% → 85.68%（−0.10pp）、留出 LCCC 88.9923% → 88.78%（−0.21pp）、hand-200 92.0908% → 91.62% / 91.70%（−0.47 / −0.39pp）；硬门禁（留出维基 ≥85%、hand-200 ≥89.35%）未破 | 「基础 ⊂ 类别 ⊂ 大而全」要在产物上成立，低频的基础词与类别词就必须占名额；要同时保住两者，就得让低频 rime 词让位 | 两个候选缓解方案（**均未实施**）：①抬高 `base` 的 `--max-entries`（体积已 52.21 MiB，逼近 60 MiB 硬门禁，收益有限）；②把类别层门槛后的词表反向作为大而全层的 `import-lexicon` 词表（需重构流水线，彻底消掉嵌套风险但工作量大）。本轮选择接受并如实记录，不擅自重构流水线；详见 `docs/eval/2026-10-21-*.md` 与 SOP §4.3 | 已接受（待用户决定是否上缓解方案） |

---

## 9. 附录：证据表

### 9.1 qingjian（`/Volumes/TBU/Github/qingjian`，`30bf66c`）

| 主张 | 路径 + 原文 |
|---|---|
| 代码 GPL-3.0-or-later | `README.md:139` "代码以 **GPL-3.0-or-later** 发布（见 [LICENSE](LICENSE)）"；`LICENSE:1-2` "GNU GENERAL PUBLIC LICENSE / Version 3, 29 June 2007" |
| 数据许可与代码许可分离 | `docs/design/landscape.md:52` "数据文件不并入代码许可：每个数据源在 `assets/` 下带自己的 LICENSE 和署名文件，README 里列出。" |
| 名字/logo 不授权 | `docs/design/landscape.md:47` "选强 copyleft 是为了堵闭源抄走… 名字与 logo 不授权。" |
| 8105 转录无许可 | `assets/lexicon/README.md:49` "[iDvel 文字转录](https://github.com/iDvel/The-Table-of-General-Standard-Chinese-Characters)"；该仓库 `LICENSE` raw 404，API `license` 字段为空 |
| 常用词表无许可 | `assets/lexicon/README.md:50` "[liuxilu 校对词表](https://github.com/liuxilu/Proofread-Modern-Chinese-Common-Lexicon)"；上游 `LICENSE` raw 404，API `license` 字段为空 |
| THUOCL = MIT | `assets/lexicon/00_meta/THUOCL_LICENSE.txt:1-3` "MIT License / Copyright (c) 2018 THUNLP / Permission is hereby granted, free of charge…"；上游 `thunlp/THUOCL` API `license` = MIT |
| Unihan = Unicode-3.0 | `assets/lexicon/QINGJIAN.md:54` "读音来自 Unihan（`data/unihan/Unihan_Readings.txt`… Unicode License v3）" |
| LLM 标注读音 288 处错误 | `docs/design/landscape.md:33` "5.6 万…1.2 万…由 LLM 标注再逐字对照 Unihan 校验（常用词表自带拼音对多音字错了 288 处：部长 chang、西藏 cang、成都 dou……）" |
| 雾凇被移除的理由 | `docs/design/landscape.md:51` "许可与本项目不兼容的数据（雾凇拼音）已不再使用，连开发测试也不用，免得产品数据被它污染。"；`:71` "雾凇拼音（GPL）已彻底移除，不要再引入。" |
| ESDB 授权在 Copyright | `assets/lexicon/05_english/sources/ESDB_Copyright.txt:1` "Copyright 2000-2026 by Kevin Atkinson"；`:3-6` "Permission to use, copy, modify, distribute, and sell any part of the English Speller Database (ESDB, previously known as SCOWLv2)… provided that the above copyright notice appears in all copies and that both the above copyright notice and this notice appear in supporting documentation."；`:11-14` COCA/NDA 段落 |
| CSpell 词典 MIT vs 仓库根 GPL | `assets/lexicon/05_english/sources/CSpell_LICENSE-MIT.txt:1-3` "The MIT License (MIT) / Copyright (c) 2017-2025 Street Side Software…"；上游 `streetsidesoftware/cspell-dicts` API `license` = GPL-3.0，`dictionaries/software-terms/LICENSE:1-3` = MIT |
| typos 双许可取 MIT | `assets/lexicon/05_english/sources/typos_LICENSE-MIT.txt:1-2` "Copyright (c) Individual contributors / Permission is hereby granted, free of charge…"；上游根目录 `LICENSE-MIT` + `LICENSE-APACHE` |
| emoji = Unicode-3.0 | `docs/design/landscape.md:42` "Unicode CLDR 中文与英文 annotations… Unicode License v3（宽松，需保留版权声明）" |
| 英文词表整体宽松 | `assets/lexicon/05_english/README.md` "ESDB… MIT-like宽松授权，原始Copyright全文随包保留" / "CSpell software-terms；MIT" / "typos… 上游MIT或Apache-2.0双许可，本包采用MIT" |

### 9.2 librime（`/Volumes/TBU/Github/librime`，`ef1a16aa`）

| 主张 | 路径 + 原文 |
|---|---|
| BSD-3-Clause | `LICENSE:1` "Copyright (c) 2014, RIME Developers"；`:8-18` 三条 bullet |
| README 自述 | `README.md:7` 徽章 `License-BSD%203--Clause`；`README.md:17` "The 3-Clause BSD License" |
| 改许可提交 | `918b67d1 2014-12-29 switch to the (3-Clause) BSD License.`（diffstat `LICENSE | 704 ++------------------------`） |
| GPL 数据文件 | `data/minimal/cangjie5.dict.yaml:10` "# License: GPL" |
| luna_pinyin 混合来源 | `data/minimal/luna_pinyin.dict.yaml:11` "# * CC-CEDICT"；`:14` "# * Android open source project"；`:17` "# * Chewing - 新酷音"；`:20` "# * 三拼簡繁詞庫 0.9" |
| essay 无出处 | `data/minimal/essay.txt` 首行即数据 `〇\t981`；唯一提交 `8d7aa5a4 2014-02-23 preset_vocabulary: load essay.txt` |
| symbols 干净但小 | `data/minimal/symbols.yaml:1-3` "# Rime's punctuation and symbols / # encoding: utf-8 / config_version: \"0.8.1\""（233 行） |
| default 引入 GPL 方案 | `data/minimal/default.yaml:7-8` "schema_list: - schema: luna_pinyin / - schema: cangjie5" |
| 测试词典源自 AOSP | `data/test/dictionary_test.dict.yaml:4-5` "The original data is imported from android open source project. / http://android.git.kernel.org/?p=platform/packages/inputmethods/PinyinIME.git" |
| 第三方依赖宽松 | `README.md:126-132` "Boost… glog (BSD 3-Clause)… googletest… leveldb… marisa-trie (BSD 2-Clause License, LGPL 2.1)… opencc (Apache 2.0)… yaml-cpp (MIT)" |
| squirrel = GPL | `squirrel/LICENSE.txt:1-2` "GNU GENERAL PUBLIC LICENSE / Version 3, 29 June 2007" |
| 无 emoji / Lua / preset | 全仓库 `find` 无 `*emoji*`、无 `.lua`、无 `data/preset/`（`CMakeLists.txt:247-250` glob 该目录但不命中） |

### 9.3 rime-ice（`/Volumes/TBU4/Github/rime-ice`，HEAD `da1fbe6`，灵犀 pin `158d8a21`）

| 主张 | 路径 + 原文 |
|---|---|
| GPL-3.0-only | `README.md:461-463` "## 许可证 / GPL-3.0 (only) License." |
| 无 code/data 切分 | README 许可段落仅此一行，无例外条款；`AGENTS.md` 无许可章节 |
| base 组成 | `cn_dicts/base.dict.yaml:9-13` "- [华宇野风系统词库] - [清华大学开源词库](https://github.com/thunlp/THUOCL) - [现代汉语常用词表] - [腾讯词向量]" |
| ext 含 LGPL | `cn_dicts/ext.dict.yaml:16` "- 简化字八股文 https://github.com/rime/rime-essay-simp" |
| tencent 含 CC BY 3.0 | `cn_dicts/tencent.dict.yaml:9` "[腾讯词向量]… 感谢 @Huandeep 整理" |
| 8105 字表来源 | `cn_dicts/8105.dict.yaml:9` "# 使用的数据：https://zh.wiktionary.org/wiki/Appendix:汉语拼音索引/通用规范汉字表" |
| 41448 来源 | `cn_dicts/41448.dict.yaml:10-11` "字来自 Unihan… > kMandarin / 音来自汉典 https://github.com/mozillazg/pinyin-data/ > zdic.txt" |
| 英文词库来源 | `en_dicts/en.dict.yaml:12-14` "# 来源： / # 常见两万词 [20k.txt](https://github.com/first20hours/google-10000-english/) / # 合并不重复的 1000 多左右 [融合拼音方案](https://github.com/tumuyan/rime-melt) 的英文词库" |
| LDC 限制原文 | 上游 `first20hours/google-10000-english` `LICENSE.md`："…**I do not recommend using this data for commercial purposes without licensing it from the Linguistic Data Consortium.**" |
| melt 词表 UNCLEAR | 上游 `tumuyan/rime-melt` `melt_eng.dict.yaml` 头 "原作version 2017.03.31 by tanzi 修订version by tumuyan"；仓库 README："授权仅限于已明确标注由作者tumuyan制作的文件，其他文件遵循相应项目的授权" |
| 量化拆解 | `en.dict.yaml` 21,292 条：20k.txt 命中 18,103（85.0%）、rime-melt 命中 949（4.5%）、社区自有 ~2,240 |
| pin 差异不涉许可 | `git diff 158d8a21 da1fbe6 -- cn_dicts` = 3 files changed, 1898 insertions(+), 1106 deletions(-)；`git diff 158d8a21 da1fbe6 -- LICENSE README.md others/docs/Credits.md` = 0 行 |
| 唯一来源台账 | `others/docs/Credits.md`（21 行） |

### 9.4 rime-wanxiang（`/Volumes/TBU4/Github/rime-wanxiang`，`ed55bd5c`）

| 主张 | 路径 + 原文 |
|---|---|
| CC BY 4.0 | `LICENSE:1` "Attribution 4.0 International"；`:57` "Creative Commons Attribution 4.0 International Public License"；`README.md:10` 徽章 |
| 署名义务 | `LICENSE:215-232` "If You Share the Licensed Material (including in modified form), You must: … retain … identification of the creator(s) … a copyright notice; a notice that refers to this Public License" |
| 数据库权利 | `LICENSE:262` "Section 4 -- Sui Generis Database Rights." |
| 上游数据 = CC BY 4.0 | `amzxyz/rime-wanxiang-data` `LICENSE-SCOPE.md:8` "本项目自行维护的词库、拼音数据、文档和数据说明按根目录 `LICENSE` 执行。" |
| 上游代码保留所有权利 | `LICENSE-SCOPE.md:12` "其他原创程序代码，当前未授予独立的复制、修改、再分发或商业使用许可。" |
| 语料未具名 | 上游 `README.md:5` "融合了来自社区问答、博文互动、公众号、百科词条、新闻报道、歌词、诗词文学、歇后语、绕口令、酒店外卖评论、法律文献、地区描述、文学作品以及诗词等多领域的内容，总体语料~~32G~~48G规模" |
| `zi` 读音来自汉典 | 上游 `README.md:6` "**基于汉典基础上手动维护更多读音**" |
| 夜间同步链路 | `.github/workflows/sync_dicts.yml:1` "name: Sync Dicts from rime-wanxiang-data"；`:19-20` "repository: amzxyz/rime-wanxiang-data" / "ref: wanxiang"；`:39-40` "for f in cuoyin diming duoyin jichu mingren renming yiren zi; do" |
| jichu 头部无来源 | `dicts/jichu.dict.yaml:1-3` "# Rime dictionary / # encoding: utf-8 / # ------基础词库-------" |
| 不是 rime-ice 复制品 | 与 `iDvel/rime-ice` `cn_dicts/` 逐行 exact 重叠 = 1 行（表头）；词形重叠 jichu ∩ ice base = 340,385（22.8%）、∩ tencent = 412,632（27.6%） |
| 搜狗/百度导出件 | `custom/jm_flypy.txt:6` "## 自定义短语-小鹤（提取自小鹤音形 搜狗、百度.txt 文件，包含完整的8105字。…）" |
| 英文同步雾凇 | `CHANGELOG.md:6647` "**en:** 同步雾凇英文词库并去重"（2025-07-22，提交 `dde7bf3`）；实测 HEAD 与 rime-ice 重合 21,638（29.6%），仅 wanxiang 独有 50,608 词 |
| OpenCC 派生 | `opencc/wanxiang/STCharacters.txt` 3,979 键 ⊂ 上游 `BYVoid/OpenCC` master 4,028 键（本地独有 0）；上游 LICENSE 首行 "Apache License / Version 2.0, January 2004" |
| Squirrel 符号表 | `wanxiang_symbols.yaml:4` "# copy from /Library/Input Methods/Squirrel.app/Contents/SharedSupport/symbols.yaml" |
| librime-lua BSD-3 | `lua/wanxiang/librime.lua:3-5` "-- from https://github.com/hchunhui/librime-lua/blob/master/contrib/librime.lua / -- Copyright (c) 2021, librime-lua Developers / -- This software is licensed under the BSD-3-Clause license." |

### 9.5 灵犀侧事实

| 主张 | 路径 + 原文 |
|---|---|
| `.lx` 键空间 = 414 个拼音音节，ü→v | `core/crates/pinyin/src/syllable.rs:3` "ü 一律写 v（lv、nve）"；`:5` "pub const SYLLABLE_COUNT: usize = 414;" |
| `seed.lx` 许可表达式 | `core/Makefile:143` `--name basic --display-name $(BASIC_DISPLAY) --description "$(BASIC_DESC)"` + 下一行 `--license "MIT AND Unicode-3.0"` |
| `category.lx` 许可表达式与门槛 | `core/Makefile:158` `--name $(CATEGORY_NAME) …` + `--min-category-count $(CATEGORY_MIN_COUNT)`（`core/Makefile:54` `CATEGORY_MIN_COUNT ?= 2`） |
| `base.lx` 许可表达式 | `core/Makefile:168` `--name comprehensive --display-name $(BASE_DISPLAY) --description "$(BASE_DESC)"` + `--license GPL-3.0-only` |
| 体积硬门禁 | `core/Makefile:208-213` `test $$seed -le 8388608 \|\| { echo "FAIL: seed.lx over 8MB"; exit 1; }`；同目标内 `test $$category -le $(CATEGORY_SIZE_LIMIT)`（60 MiB，与大而全同上限）与 `base` 的 40 MiB WARN / 60 MiB FAIL |
| NOTICE 全文内嵌 | `core/Makefile:62-66` `LIC := assets/licenses` / `NOTICE_SRCS_SEED := pinyin-data unicode phrase-pinyin-data lccc` / `NOTICE_SRCS_BASE := rime-ice pinyin-data unicode phrase-pinyin-data lccc wikipedia thuocl` / `NOTICE_SRCS_CATEGORY := thuocl pinyin-data unicode phrase-pinyin-data` + `append_licenses` 宏 |
| rime-ice 钉死版本与取用范围 | `core/tools/corpus/sources.toml` `[rime-ice] revision = "158d8a218b974383336d4e2e7c919affc570d410"` / `license = "GPL-3.0-only"`；`core/assets/licenses/rime-ice/SOURCE.md` |
| 红线 | `docs/governance/licensing-redlines.md:14` rime-ice 行；`:19` "安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。"；`:20` "`assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`" |
| 现有构建配方 | `docs/data/base-lx-recipe.md`（构建步骤、产物、分发规则三节）；三层注册表 `core/dictionaries.toml`；操作规程 `docs/governance/dictionary-management.md` |

### 9.6 本报告未验证的事项

- `rime-wanxiang` 48G 原始语料的具体文件与来源；`dicts/zi.dict.yaml` 读音对汉典的授权；`dicts/en.dict.yaml` 中 50,608 个非 rime-ice 词的来源与其权重语料。
- `rime-wanxiang` `lua/data/english_chinese.txt`、`codex_*.txt`、`en_abbrev.txt`、`others.txt`、`sentence.txt`、`tips_show.txt`、`charset.reverse.bin` 的来源与许可。
- `rime-wanxiang` `opencc/wanxiang/emoji.txt` 的来源。
- `rime-wanxiang` `wanxiang_reverse.dict.yaml` 的 "ids" 部件拆解数据来源。
- CC BY 4.0 数据并入 GPL-3.0-only `base.lx` 的兼容性（CC 官方仅正面声明 BY-SA 4.0 → GPLv3 单向兼容）。
- `rime-ice` `en_dicts` 中 rime-melt `melt_eng` 的原始词表（by tanzi）的授权。
- `librime` `data/minimal/essay.txt` 的出处、`test/generate_pinyin_syllables.js` 频次数据的出处。
- `librime` 各 submodule pinned commit 的 LICENSE 全文（`deps/*` 为空 submodule）。
- `librime` `data/minimal/luna_pinyin.dict.yaml` 是否含 Chewing 原文条目（未做词条级 diff）。
- ESDB 的 MIT-like 授权是否覆盖其 COCA 派生子集。

---

*本报告为工程合规取证记录，不构成法律意见。所有许可主张均附路径与原文引用；未能核验者已显式标注"未验证"。*
