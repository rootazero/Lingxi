# 中文输入法词库来源调研与扩充方案（GitHub 探索报告）

- 日期：2026-10-21
- 范围：**只做调研与方案**，不执行任何词库转换、迁移、打包动作
- 调研方式：GitHub 仓库元数据 / LICENSE 原文 / 词库文件原文抽样，经 `gh-proxy.com` 代理访问（本机直连 `github.com:443` 被 RST，见附录 A）
- 结论可信度：仓库许可与文件规模为**实测**；词表质量结论来自**抽样 + 上游自述**，未做全量评测

> ## ⚠️ 订正提示（2026-10-21 补记，优先于下文）
>
> 本文件是**调研历史留档**，其正文未作删改，但 **TL;DR 第 2 条与 §3.2 / §4 的方案建议已被推翻**：
>
> 原文推荐引入 `amzxyz/rime-wanxiang-data`（万象拼音数据，CC-BY-4.0）作为"最值得引入"的词源。后续深入调查发现，该仓库只有一个仓库级 CC BY 4.0 `LICENSE`，而词表内容由**未具名的 48G 语料**生成（README 只列领域、不列文件/授权），语料级再分发权**不可核验**；其 `custom/jm_flypy.txt` 还是搜狗/百度导出件。因此其结论为 **UNCLEAR：未拿到作者书面确认前不得进入任何产物**（含 `.lx`、中间词表、评测集）。
>
> 同文提到的"换掉 GPL 词源后 `base.lx` 可变成全宽松许可包"也随之搁置。
>
> 当天订正取证见 [2026-10-21 许可调查](../data/reports/2026-10-21-data-licensing-survey.md)。现行配方采用固定版本的 `amzxyz/rime-wanxiang` 词典。版本、文件级来源与许可见 [词源注册表](../../core/tools/corpus/sources.toml) 和 [万象文件核验](../../core/assets/licenses/rime-wanxiang/SOURCE.md)。实际覆盖对照见 [2026-12-09 回放](../eval/2026-12-09-dictionary-coverage-l2.md#缺口与词源)。

---

## 0. TL;DR

1. **Lingxi 不缺词条数量，缺的是词频可信度与多音字先验。** 现有 `rime-ice` 链路已经能产出约 150 万条（base 543,118 + tencent 981,543 + 8105 字表 8,757），单看数量已超过任何"扩充"目标。
2. **最值得引入的是 `amzxyz/rime-wanxiang-data`（万象拼音数据，CC-BY-4.0）。** 它是目前唯一同时具备「大规模语料重算词频 + 逐读音词频（多音字先验）+ 现代专名/领域词表 + 非 copyleft 许可」的中文拼音词库，且其数据格式与 `lx-build import-rime` 天然兼容。
3. **技术上有三个已核实的关键点，决定了迁移成本远比预期低**：`reading.rs` 已经去声调并把 `ü→v`（万象的带调编码可直接吃）；`score.rs` 只用权重相对均值（刻度可重标定）；`VocabEntry.prior`（同一文本各读音先验之和为 1）与万象的逐读音词频语义天然对齐。
4. **战略上的最大 upside：换掉 GPL 词源后，`base.lx` 可以变成全宽松许可包**，从而不必再依赖"首启从我方服务器下载"那条路。这需要许可链尽调，不是纯技术决策。
5. **明确不可用**：搜狗/QQ 细胞词库（scel，用户协议禁止再分发）、深蓝词库转换器（GPL-3.0，且其产出继承源词库许可）、`lewangdev/scel2txt`（NOASSERTION，无许可声明）。

---

## 1. 现状基线（实测，非文档抄录）

### 1.1 现有数据链路

| 产物 | 进包 | 词源 | 许可 |
| --- | --- | --- | --- |
| `seed.lx` | 是（安装包） | `pinyin-data` 的 `kTGHZ2013.txt` / `kMandarin_8105.txt`（Unihan）+ `phrase-pinyin-data` 的 `pinyin.txt` | `MIT AND Unicode-3.0` |
| `base.lx` | 否（首启下载） | `rime-ice` 的 `cn_dicts/{8105,base,ext,tencent}.dict.yaml` + `others.dict.yaml` 的「叠字」段 | `GPL-3.0-only`（因 rime-ice 传染） |
| LM 统计 | 进 `base.lx` | Chinese Wikipedia（20231101.zh，CC-BY-SA-3.0+GFDL）+ LCCC-base（MIT） | 同上 |

构建入口固定在 `core/tools/corpus/sources.toml`（版本钉死）+ `core/Makefile`：

```
core/Makefile:35   RIME    := $(RAW)/rime-ice
core/Makefile:82-90  $(LXB) import-rime --dict .../8105.dict.yaml \
                       --dict .../base.dict.yaml --dict .../ext.dict.yaml \
                       --dict .../tencent.dict.yaml \
                       --dict ".../others.dict.yaml:叠字" \
                       --char-table .../8105.dict.yaml \
                       --char-fallback $(PYD)/pinyin.txt --phrases $(PHR)/pinyin.txt
core/Makefile:113-114 --attribution ... --source "rime-ice=$(V_RIME)=GPL-3.0-only"
```

### 1.2 各源实测条目数（2026-10-21 拉取当前分支）

| 仓库/文件 | 条目数 | 文件大小 | 备注 |
| --- | --- | --- | --- |
| `iDvel/rime-ice` `cn_dicts/base.dict.yaml` | 543,118 | 16.60 MB | 当前主力 |
| `iDvel/rime-ice` `cn_dicts/tencent.dict.yaml` | 981,543 | 17.34 MB | 腾讯词表兜底 |
| `iDvel/rime-ice` `cn_dicts/8105.dict.yaml` | 8,757 | 0.12 MB | 字表；`main` 上的 `ext.dict.yaml` 已不存在（Makefile 钉的 `158d8a2` 上还在） |
| `gaboolic/rime-frost` `cn_dicts/{base,ext,tencent}` | 365,756 / 235,580 / 342,563 | 9.94 / 7.71 / 11.18 MB | 白霜拼音，GPL-3.0 |
| `amzxyz/rime-wanxiang-data` `dicts/jichu.dict.yaml` | **1,493,788** | 49.49 MB | 万象基础词库，CC-BY-4.0 |
| 同上 `dicts/zi.dict.yaml` | 51,050 行 / 43,329 字 / 6,365 字有多读音 | 0.62 MB | 字表（含逐读音词频） |
| 同上 `dicts/diming.dict.yaml` | 89,427 | 3.31 MB | 行政区划专名 |
| `rime/rime-pinyin-simp` `pinyin_simp.dict.yaml` | 65,140 | 1.27 MB | Rime 官方简体拼音词库，源自 AOSP PinyinIME |
| `fxsjy/jieba` `jieba/dict.txt` | 349,046 | 5.07 MB | `词 频次 词性`，无拼音 |

### 1.3 代码层实测事实（决定迁移成本的部分）

- `core/tools/lx-build/src/reading.rs:1-35`：`normalize_syllable` 已经把 `āáǎà→a`、`ü/ǖǘǚǜ→v`、`ńňǹ→n`、`ḿ→m`，然后查音节表。**带声调编码不是障碍**，万象那 100% 带调的 code 可以直接解析。
- `core/crates/dict/src/record.rs:7-8`：`MAX_SYLLABLES = 8`、`MAX_TEXT_BYTES = 255`。万象 `jichu` 里音节数分布 `{2:163021, 3:590098, 4:584951, 5:89366, 6:50325, 7:15090, 8:711, 9:167, 10:46, 11:12, 12:1}`，**超过 8 音节的仅 226 条**（长行政区划名），损耗可忽略。
- `core/tools/lx-build/src/score.rs:59-65`：伪计数 = `kappa * weight.max(1) / mean`，`mean` 是**同一份 vocab 全体权重的均值**。含义：权重的绝对刻度无所谓，但**混源时必须分源归一**，否则 `rime-ice`（权重 0~200 量级）与万象（p50=279，max=2,081,314）混在一起会把前者的伪计数压到几乎为零。
- `core/tools/lx-build/src/vocab.rs:22-24`：`prior` = 「同一文本各读音的先验，之和为 1」。
- 万象 `zi.dict.yaml` 的多读音数据样例（实测）：`长 → cháng 36122 / zhǎng 49072`、`行 → xíng 92900 / háng 16297 / hàng 122 / héng 101`、`了 → le 5521194 / liǎo 26264`。**这就是 Lingxi `prior` 需要的东西，且是十亿级语料统计出来的**。`jichu` 中同一文本多读音行数为 0（每个词只给主导读音），所以 多音字先验 只能从 `zi.dict.yaml` 拿。
- `rime-ice` 与万象的权重语义不同：前者是人工整理+调整的相对权重（`啊 a 241987` 在 frost、`170` 在 rime-pinyin-simp、`4`/`0` 在 rime-ice 8105），后者是"对数归一化后的语料词频"。**不能直接拼接**。

---

## 2. 候选源清单

### A. 可直接进 `base.lx`（拼音词库，格式与 `import-rime` 兼容）

| 源 | 许可（核验方式） | 规模 | 价值 | 风险/成本 |
| --- | --- | --- | --- | --- |
| **`amzxyz/rime-wanxiang-data`**（万象拼音数据） | **CC-BY-4.0**（raw 拉 `LICENSE` 18652B 全文判定） | 1,063 MB 仓库；`jichu` 149 万条；`zi` 4.3 万字/6,365 多读音；`diming` 8.9 万；另有 化学/药品/医学/物种/艺人/名人 分类词库 | ① 词频来自 48GB 语料重算并做对数归一；② 逐读音词频（多音字先验）；③ 专名与领域覆盖是 rime-ice 的短板；④ 非 copyleft | **许可链无法自证**：仓库仅一个 CC-BY-4.0 LICENSE，未逐条声明词表上游；README 自述语料来自"社区问答/博文/公众号/百科/新闻/歌词/法律…"，是否含 rime-ice 派生词表未说明。属**尽调项**，不是代码项 |
| `gaboolic/rime-frost`（白霜拼音） | GPL-3.0（raw LICENSE 35149B） | base 365,756 / ext 235,580 / tencent 342,563 | 同样做过语料重算（745,396,750 字），上游明确说明"在雾凇基础上删废词、改字频词频"；目录结构与 rime-ice 完全一致 | GPL；**与现有 base 是替代关系而非叠加**，两者同源，合并意义不大 |
| `gaboolic/rime-shuangpin-fuzhuma` | MIT（`LICENSE` 1086B） | 1,090 MB | 双拼辅助码（对 L1 无用） | **MIT 声明覆盖不了它的词库**——README 自述"基于雾凇-白霜词库"，词库部分实为 GPL 派生。不要被 MIT 标签误导 |
| `amorphobia/openfly` | MIT（1067B） | 2.1 MB | 小鹤音形词库，词条开源 | 主 dict 只有 23 行 `import_tables`，实际数据在子文件；形码词库与灵犀（纯拼音）价值有限 |
| `rime/rime-pinyin-simp` | **Apache-2.0**（11358B） | 65,140 条 / 1.27 MB | 唯一的**官方 Rime + 宽松许可**简体拼音词库，源自 AOSP PinyinIME；可作 `seed.lx` 的候选（现在 seed 只有字级读音，没有词） | 65k 词条、权重粗（`sort: by_weight`，值域到 ~170），质量低于 rime-ice；做主力不够，做 seed 里"带词的最小可用集"合适 |

### B. 词表 + 词频，但**没有拼音**（需 `--phrases`/字音回退补齐）

| 源 | 许可（核验） | 规模 | 价值 | 成本 |
| --- | --- | --- | --- | --- |
| `thunlp/THUOCL` | **MIT**（1063B，`Copyright (c) 2018 THUNLP`） | 15+ 领域词表，抽样清单：IT 16,000、成语 8,519、地名 44,805、财经 3,830… | 领域词+DF（文档频率），与万象的领域词库功能重叠 | 无拼音，需要 `--phrases` 命中率支撑；DF 不是词频，需转成相对权重 |
| `fxsjy/jieba` `dict.txt` | **MIT**（1075B） | 349,046 条，`词 频次 词性` | 覆盖面广、频次来自真实语料；词性可做后续 L2 特征 | 无拼音；频次是对数前的量级（`AT&T 3`、`龢 732`），需归一 |
| `hankcs/HanLP` | **Apache-2.0**（11357B） | 71 MB 仓库，`CoreNatureDictionary` | 词+词性+频次，工程质量高 | 仓库布局与文档路径不一致（我探测的 `data/dictionary/pinyin/pinyin.txt` 已 404），实际文件位置需重新定位；许可要求保留 NOTICE |
| `pwxcoo/chinese-xinhua` | **MIT**（1063B） | 35 MB：`word.json` / `idiom.json` / `xiehouyu.json` / `ci.json` | 成语、词语、歇后语的释义与拼音 | 面向词典检索而非输入法排序；字段与是否含标准读音未核验（GetRange 被拒，未取到样本），**标记为未验证** |

### C. 语料 / LM 侧（走 `lx-build count`，不是词表）

- 现有：`wikimedia/wikipedia` + `silver/lccc`。
- 值得评估：`CLUEbenchmark/CLUECorpus2020`、`esbatmop/MNBVC`、`shjwudp/chinese-corpora`、`brightmart/nlp_chinese_corpus`（**本次未逐个核验许可，未验证**）。
- 注意：万象的语法模型是 librime `octagram` 的 `.gram` 二进制，**不能**喂给 `lx-build count`。要用它的统计只能重跑语料，或纯用它的词频。

### D. 明确不可用（红线）

| 源 | 原因 |
| --- | --- |
| 搜狗 / QQ 细胞词库（`.scel`） | 用户协议禁止再分发与二次商用；许可状态根本无法核实 |
| `studyzy/imewlconverter`（深蓝词库转换，10,463★，GPL-3.0） | 本身 GPL，且**其产出继承源词库的许可**——用它转 scel 不能把不可用变成可用 |
| `lewangdev/scel2txt` | `NOASSERTION`，无许可声明 |
| `Lofanmi/pinyin-golang`（MIT 标签） | 数据实际来自 CC-CEDICT（CC-BY-SA-4.0），MIT 覆盖不了。与现有 `phrase-pinyin-data` 的 `large_pinyin.txt` 是同类问题（我方已明确只用 `pinyin.txt`，是对的） |
| `CC-CEDICT` 本体 | CC-BY-SA-4.0：给 `base.lx` 加 share-alike 约束，且对拼音输入法排序价值低（它是释义词典）。只在"补专名"场景下考虑，且必须先算清 share-alike 边界 |

---

## 3. 关键判断与权衡

### 3.1 为什么"扩充词库"这件事本身不是目标

`rime-ice` 链路已产出约 150 万条。真正的短板在两处，都能从本次候选里直接命中：

1. **词频刻度不可信**：rime-ice 的词频是人工整理的历史包袱（白霜作者的原话是"字频和词频不太对，废词有点多"，并为此重做了词库）；现有评测里"历史字符不降和"仍未达标，与此相关。
2. **多音字先验缺失**：现有 `prior` 在 rime 词库里只能从同一文本的多行权重估出来，量级和可信度都远不如语料重算值。万象 `zi.dict.yaml` 直接给出 `长 cháng 36122 / zhǎng 49072` 这种数据。

所以**方案的核心不是"加更多词"，而是"换一个词频可信的来源"**。这一点如果搞反，会做出一堆测量不到收益的迁移。

### 3.2 三个方案的取舍

| 方案 | 做法 | 得到 | 失去 / 代价 |
| --- | --- | --- | --- |
| **A. 替换**（推荐先验证） | `base.lx` 词表改由万象 `jichu+zi+分类词库` 生成，丢掉 rime-ice | 词频可信度提升；许可从 GPL-3.0 变 CC-BY-4.0；可重新考虑"进安装包" | 万象对**口语/网络新词**的覆盖是否强于 rime-ice 的 tencent 表，未知，必须先测；许可链需尽调 |
| **B. 叠加** | 保留 rime-ice，万象做增量，只补缺词 | 风险最小，回退容易 | **权重刻度必须分源归一**（`score.rs` 的 `mean` 是全局的），实现上要么两段 `import` 各自归一后合并，要么按源做缩放；且两源重复词的去重策略要定，否则同一词拿到双份伪计数 |
| **C. 双轨产物** | `base.lx` 保持 GPL 现状不动，新增 `base-clean.lx`（宽松许可）走灰度 | 不破坏现有链路；许可路线可以先并行验证 | 两套产物 + 两套 NOTICE + 两套评测基线，维护成本翻倍。除非"进安装包"是确定目标，否则不值得 |

倾向：**先做 A 的离线验证**（不改产品、不动 Makefile 默认路径，只造一个 `base-wanxiang.lx` 跑 `hand-200` 对比），用数据决定 A 还是 B。C 只在"必须摆脱首启下载"成为明确产品目标时再启动。

### 3.3 说清楚这些方案各自会变难的地方

- 选 A（替换）：**词感会整体漂移**。rime-ice 是社区十年打磨的"打字手感"，万象是语料统计的"高频优先"。语料统计天然偏向书面语与新闻体，口语串（"多加冰""练完腿"这类万象作者自己举的例子）在语料里没有，靠的是人工补词库。替换后用户的首选词体验是**不可用现有 eval 完全预测**的，需要真实打字回归。
- 选 B（叠加）：**排序可解释性下降**。两套词频体系混在一个 `base.lx` 里，一旦出现"某个词莫名其妙排到前面"，很难归因到哪个源。这会让后续调参变成猜。
- 选 C（双轨）：**NOTICE 与版本钉死成本翻倍**，`sources.toml`、`Makefile`、`assets/licenses/`、`docs/data/` 四处都要分叉。

---

## 4. 建议的分阶段执行计划（本次不执行）

> 每阶段都有独立验收点；任一步不达标就停，不进入下一步。

**P0 尽调（半天，纯人工 + 只读）**
- 核对万象 `LICENSE`（CC-BY-4.0）是否覆盖 `dicts/` 全部文件；在仓库 issue/wiki 中确认词表上游来源。
- 判定：若无法排除"派生自 GPL 词表"，则 A 方案降级为 B（仅增量），许可收益作废。
- 验收：写进 `core/assets/licenses/rime-wanxiang/SOURCE.md`（`上游 / 钉死 commit 或 tag / 许可 / 取用范围` 四段，格式对齐现有 `rime-ice/SOURCE.md`）。

**P1 离线对比（1~2 天，不改默认产物）**
- 在 `sources.toml` 加 `[rime-wanxiang]`（`kind = "git"`，钉 `LTS` tag 对应 commit，`license = "CC-BY-4.0"`）。
- 手工跑一次 `lx-build import-rime`（不接进 `make base`）生成 `data/out/vocab-wanxiang.tsv`，记录 `--report` 的丢弃原因分布（预期只有 `TooLong`≈226 与重复文本）。
- 用同一份 wikipedia/LCCC 统计跑 `count → pack`，产出 `base-wanxiang.lx`。
- 验收（三条同时满足才算通过）：
  1. `cargo run --release -p cli -- eval --set assets/eval/hand-200.tsv --dict data/out/base-wanxiang.lx --report /tmp/wanxiang.md` 的整句/首候选指标**不低于**现有 `docs/eval/` 基线；
  2. `make hand-keys` 的严格读音复编码不降；
  3. `--report` 里 `zero_count` 占比不比现有 base 高（否则等于靠伪计数撑排名）。

**P2 决策与落地（视 P1 结果）**
- A 路线：改 `Makefile` 的 `RIME` 与 `--dict` 列表、`--attribution`/`--source`、`NOTICE_SRCS_BASE`、`docs/data/base-lx-recipe.md`；`base.lx` 许可改 `CC-BY-4.0 AND MIT AND Unicode-3.0`。
- B 路线：在 `import-rime` 之后插入一次"按源缩放 + 去重"的合并步骤（这是唯一需要新代码的地方，落点应该在 `lx-build` 而非引擎）。
- 验收：`make all` 干净重跑；`Noto` 之外的六份 eval 报告全绿；`docs/data/reports/` 留档。

**P3 可选：`seed.lx` 加词**
- 引入 `rime/rime-pinyin-simp`（Apache-2.0，65,140 条）让 `seed.lx` 从"只有字音"变成"字音 + 高频词"，改善首启（未下载 base 前）的输入体验。
- 风险：`seed.lx` 保持 `MIT AND Unicode-3.0 AND Apache-2.0` 组合许可，NOTICE 要加 Anthropic… 更正：加 AOSP/PinyinIME 与 Rime 的署名。**须先确认 AOSP PinyinIME 的 Apache-2.0 覆盖其词表数据**（`pinyin_simp.dict.yaml` 头部注释声明 Derived from AOSP，但 AOSP 仓库里是否存在对应的原始词表文件需核实）。
- 验收：`seed.lx` 体积增量与首启 L1 冷启动时间（P95）都在预算内。

---

## 5. 风险清单

| 风险 | 影响 | 处置 |
| --- | --- | --- |
| 万象词表许可链不可自证 | 若未来商业化/开源发布，CC-BY-4.0 标签可能站不住 | P0 尽调；无法排除则只做增量、不做替换 |
| 混源权重刻度不一致 | 伪计数扭曲，排名不可解释 | 分源归一（见 §1.3 `score.rs:59-65`） |
| 换源导致词感漂移 | 用户主观体验下降，eval 覆盖不到 | P1 必须加真实打字回归，不只看 hand-200 |
| `base.lx` 换源后 build_id 变化 | 学习数据用文本做键，安全；但历史 n-gram 上下文链会重置语义 | 明确告知这是一次性代价，别试图迁移 id 空间 |
| 上游仓库体积（1 GB / `rime-wanxiang-data`） | 构建机磁盘与拉取时间 | 只拉 `dicts/` 需要的几个文件（`sources.toml` 的 `files` 字段支持稀疏取用），或走 release 附件 |
| AOSP 词表许可边界未核实 | `seed.lx` 进包有法务风险 | P3 之前先核 |

---

## 6. 本次没有做的事（明确边界）

- **没有做任何转换/迁移**：没有生成 `vocab-*.tsv`、没有产出任何 `.lx`、没有改 `Makefile` / `sources.toml` / `assets/licenses/`、没有向仓库添加任何上游数据或词条。
- **没有跑评测**：本报告里没有任何 Lingxi 侧的性能或准确率数字，只有上游自述的第三方 benchmark（万象 README：`rime_frost` 句子正确率 61.71% → 加 gram 75.42%；`wanxiang` 62.34% → 76.86%，语料 223,535 句），**未经我方复现，不可作为决策依据**。
- **没有全量核验词表质量**：只抽样了 `jichu`/`zi`/`diming` 的首尾行与统计分布，未做与 rime-ice 的逐词覆盖差集。
- **未核验**：`pwxcoo/chinese-xinhua` 的字段与读音质量；`hankcs/HanLP` 的实际词表路径；C 类语料（CLUECorpus2020 / MNBVC / chinese-corpora）的许可；AOSP PinyinIME 词表的原始许可文件。
- 没有触碰 `qingjian` 参考项目（GPL-3.0-or-later），本报告未复制其任何代码或数据。

---

## 附录 A：本次的网络通路（复现须知）

本机直连 `github.com:443` / `api.github.com` / `raw.githubusercontent.com` / `codeload` / jsDelivr CDN 全部 `SSL_ERROR_SYSCALL`，仅国内站点可达；`gh auth` 的 keyring token 也已失效。因此本次调研统一走：

```
# 仓库元数据（search / repos / tree，受 GitHub 60~5000/h 配额约束）
https://gh-proxy.com/api.github.com/<同原生路径>
# 文件原文（不限流）
https://gh-proxy.com/raw.githubusercontent.com/<owner>/<repo>/<branch>/<path>
```

代理侧的未认证配额会被打光（实测 `core: 5000/5000 used`），所以本次以 **raw 拉 LICENSE 与词库抽样**为主、API 只用于搜索与少量元数据。

## 附录 B：复现用的观测命令（只读）

```bash
# 许可判定：拉 LICENSE 原文，按特征串判定 SPDX
# 规模判定：按行计数并要求 header 以 "..." 结束，避免把 YAML 头算成词条
# 先验判定：统计同一 text 的行数与 code 的音节长度分布
# 以上脚本均为一次性临时脚本，未落库
```
