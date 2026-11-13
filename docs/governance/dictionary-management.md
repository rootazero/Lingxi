# 灵犀词库管理标准流程

> **独立分发（2026-11-13）**：本规程继续治理来源、许可与 `core/data/out` 构建；App 不再内置词库或配套词表。基础、扩展、辅助码、英文、Emoji、Emoji 搜索、等级表和许可作为兼容资源集合发布。发布、撤回与回退以 [独立分发设计](../superpowers/specs/2026-11-13-dictionary-distribution-design.md) 为准；工具和独立数据仓库模板见 [distribution](../../distribution/repository/README.md)。发布前运行原生格式及现有许可检查，公开下载复验后才推广渠道。历史 `delivery` 字段描述数据产物策略，不构成 App 嵌入授权。

> 本文是灵犀词库变更的唯一操作规程：任何人新增、删除、替换、重新打包词库，都必须按这里的步骤走完。**唯一事实源是 `core/dictionaries.toml`**（词库注册表），本文只解释怎么用它、怎么改它，不复制它的数据。
>
> 适用范围：`core/Makefile` 的数据流水线、`core/tools/corpus/` 的转换器、`core/tools/lx-build/` 的导入与打包、`core/assets/licenses/` 的许可材料、`core/tools/corpus/sources.toml` 的钉死版本。产品界面文案不在范围内。

---

## 1. 三层词库与数据资产

三层词库是**嵌套**关系，不是并列的三本独立词库：

```
基础词库 basic ⊂ 类别词库 category ⊂ 大而全词库 comprehensive
```

架构口径（用户拍板）：**灵犀维护一个不断优化的基础词库，其它所有词库都是在此基础上的扩充**；
因此**任何一层的词条集合都必须包含基础词库的全部词条**。**基础词库允许用户替换**（用户可以
用自己的词库顶替随包分发的那本）；其它层级是官方维护的扩充层，不开放替换。

### 1.1 定义表

| id（META `name`） | 中文显示名 | 产物文件 | 词条构成 | 许可 | 分发 | 构建目标 | 语料频次门槛 | 体积门禁 |
|---|---|---|---|---|---|---|---|---|
| `basic` | 基础词库 | `seed.lx` | pinyin-data + phrase-pinyin-data（55,205 词形）；**允许用户替换** | `MIT AND Unicode-3.0` | 随安装包分发（`bundled`） | `seed` | 无（`min_count = 0`） | 8 MiB（8,388,608 字节） |
| `category` | 类别词库 | `category.lx` | **基础词库 + THUOCL 领域类别词** | `MIT AND Unicode-3.0` | 构建产物，当前引擎不加载（`artifact`） | `category` | ≥ 2 次（`min_count = 2`） | 12 MiB（12,582,912 字节） |
| `comprehensive` | 大而全词库 | `base.lx` | **rime-wanxiang 全量词 + 基础词库 + 类别词** | `CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0` | 首启从我方服务器下载，不进安装包（`download`） | `base` | 无（`min_count = 0`） | 60 MiB（62,914,560 字节）FAIL；40 MiB（41,943,040 字节）WARN |
| `english-words`（`[[asset]]`） | 英文词表 | 无（只产出 `english-words.tsv` / `english-typos.tsv`） | ESDB + CSpell software-terms + typos | `MIT` | 仅数据资产，不打包（`asset`） | `lexicon-english` | 无 | 不设 |

| `comprehensive-wanxiang` | 大而全词库（万象） | `base-wx.lx` | **与 `comprehensive` 同一份词表**（rime-wanxiang 清洗后全量词 + 基础词库 + 类别词），只差计数语料：仅 LCCC | `CC-BY-4.0 AND MIT AND Unicode-3.0` | 首启下载，不进安装包（`download`） | `base-wx` | 无（`min_count = 0`） | 60 MiB（62,914,560 字节） |

表内数值以 `core/dictionaries.toml` 为准，门禁实现见 `core/Makefile` 的 `check` 目标。注册表 `size_limit` 里只记录**硬失败**阈值，`base.lx` 的 40 MiB 警告线只存在于 `check` 目标里（见 §4.3）。

**为什么类别词库是 12 MiB 而不是跟大而全同上限**：三层词库**各有各的语料语言模型**——
`counts/seed`（仅 LCCC）供 `seed.lx`、`counts/category`（仅 LCCC）供 `category.lx`、
`counts/base`（Wikipedia + LCCC）供 `base.lx`。基础层与类别层是宽松许可产物，语料只能用 MIT 的
LCCC；大而全是含维基派生的 share-alike 层（`CC-BY-SA-3.0 AND GFDL-1.3-or-later`），才引入维基语料。维基是 share-alike，**维基派生的语言模型不能进
标着 `MIT AND Unicode-3.0` 的类别词库**——这条是硬约束，不是体积优化。**体积门禁是防失控上限，
不是层级标识**；真实体积由全量构建实测确定（当前 `category.lx` = 7,586,616 字节 = 7.24 MiB），
届时可再收紧（注册表与 `core/Makefile` 同步改，`make check-policy` 会校验两者一致）。

### 1.2 层级合并与去重规则

**总规则：各层 = 基础词库 ∪ 该层的扩充词。** 每层只在自己的扩充部分做去重，基础词库里的词在其它层里原样保留（读音、权重不变），不重复写入。

- **基础层 `basic`**：`import-seed` 产出 `vocab-basic.tsv`（pinyin-data 的 kTGHZ2013 / kMandarin_8105 + phrase-pinyin-data），实测 55,679 条词条 / 55,205 词形。
- **类别层 `category`** = 基础词库 + THUOCL 类别词。去重基准是**基础词库**：`import-lexicon --vocab vocab-basic.tsv` 产出 `vocab-category.tsv`（基础 + 新增），`--out-category vocab-category-only.tsv` 是**只含基础词库没有的类别词**的副本（仅统计/审计，不打包）。THUOCL 原始 156,289 个唯一词形中 8,259 条拼音键空间不可编码（3,146 条含非汉字字符、5,111 条 > 8 音节、2 条含空白，在 `core/tools/corpus/corpus/lexicon/thuocl.py` 过滤），剩 148,032；与基础词库交集 7,131，类别层新增 ≈ 140,901。
- **大而全层 `comprehensive`** = rime-wanxiang 全量词 + 基础词库 + 类别词，分两步：
  1. `merge-vocab --base vocab-rime.tsv --add vocab-basic.tsv --out vocab-comprehensive.tsv`：**base 赢**，base 的行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条（同一 `text` 的多条读音整组追加/整组丢弃）。这一步必须做——基础词库 55,205 词形里有 **9,030 个 rime-wanxiang 没有**，不补就与「其它词库都是基础词库的扩充」矛盾。
  2. `import-lexicon --vocab vocab-comprehensive.tsv` 产出 `vocab-base.tsv`：再并入 THUOCL 类别词；已在那张表里的词**不重复添加**，保留原读音与权重，并打上 `FLAG_CATEGORY` 标记（这样打包裁剪时它受类别层保护）。
- **同一本词库内部不出现重复词条**（导入层合并，不靠运行时去重）；一个词的多个领域标签取并集，不因为多源出现就写多条。
- 去重基准是词表文本集合，不是频次：判断“上一层有没有”看那张词表的文本列。

### 1.3 为什么类别词库当前只做数据层

引擎的 `Lexicon` 只有 `base` + `user` 两个槽位，FFI 边界只有单个 `dict_path`；要让第三个产物变成运行时词库，必须同时改 `.lx` 加载路径、FFI 签名与宿主（macOS）的加载/回落逻辑。这属于独立里程碑，**本轮明确不做**（§9.2）。

因此 `category` 的 `delivery` 是 `artifact`：产物照常构建、照常带 `NOTICE-category.txt`、照常受体积与频次门禁约束，但引擎不加载它。它的价值在于：类别词在 `base.lx` 里已经有了统计支撑，将来引擎支持多词库时无需重新做数据工作。

### 1.4 中文显示名的边界

中文显示名**只进工程与文档**（注册表、`META`、构建报告、`NOTICE`、本文件），**不进 App 界面**。依据是产品结论：不做词库管理界面，不给用户"基础词库 / 大词库 / 极客词库"的选择（`docs/research/中文输入法-灵犀-Response.md:584`）。

用户侧能看到的只有零配置的默认体验；`display_name` 是给工程师与合规材料读的标签，不是产品档位。

---

## 2. 词库注册表（`core/dictionaries.toml`）

### 2.1 字段逐项解释

| 字段 | 含义 | 谁消费 |
|---|---|---|
| `id` | 稳定标识。写进 `.lx` 的 `META name`、`NOTICE`、构建报告与本仓库文档 | `Makefile` 的 `--name`、`assets/licenses/<id>/` 目录名、文档 |
| `display_name` | 中文显示名，仅工程与文档（§1.4） | `Makefile` 的 `--display-name`、本文、报告 |
| `description` | 一句话说明这个词库里到底是什么（内容与范围） | `Makefile` 的 `--description`、`META` |
| `file` | 构建产物文件名 | `data/out/` 下的产物名；`seed.lx` / `base.lx` / `category.lx` 是宿主与首启下载契约的一部分 |
| `license` | SPDX 许可串，多来源用 `AND` 连接，整体许可按最严格者收敛 | `Makefile` 的 `--license`、`NOTICE`、许可审查 |
| `delivery` | `bundled` / `download` / `artifact` / `asset`，见 §1.1 | 打包与分发决策、CI 检查 |
| `build_target` | `core/Makefile` 里对应的 make 目标名 | 构建与检查（目标必须真实存在） |
| `sources` | 参与本词库构建的来源 id，必须同时存在于 `core/tools/corpus/sources.toml` | `download` 目标、`--source` 参数、版本钉死 |
| `notice` | 许可全文要进 `NOTICE` 的来源 id，必须各自有 `core/assets/licenses/<id>/` 目录 | `Makefile` 的 `NOTICE_SRCS_*`、`append_licenses` 宏 |
| `merged_into` | 同一批词条还并入哪些词库（id 列表） | 去重与合并规则的可读记录 |
| `min_count` | 语料频次门槛：低于该次数的词条在打包时丢弃，`0` = 不设门槛 | `Makefile` 的 `--min-category-count` |
| `size_limit` | 产物体积上限（字节），`0` = 不设 | `check` 目标的门禁 |

### 2.2 `sources` 与 `notice` 的区别

- `sources`：**有独立下载源**的来源，必须有 `core/tools/corpus/sources.toml` 条目（`kind`、`revision`、`license`）。
- `notice`：**许可文本要进 `NOTICE`** 的来源，必须有 `core/assets/licenses/<id>/` 目录（`LICENSE*` 全文 + `SOURCE.md`）。

两者通常是同一批 id 的并集关系，但**不必然相等**：`unicode` 只出现在 `notice` 里——Unicode License 文本必须进三本词库的 `NOTICE`，但 Unihan 读音是经 `pinyin-data` 携带的，没有独立的下载源、也不该在 `sources.toml` 里再钉一个版本。反过来，只出现在 `sources` 而不在 `notice` 里的情况不允许（等于有下载源却不履行许可材料义务）。

### 2.3 变更规则

**改注册表 = 换数据集。** 一次变更必须同时检查这五处：

1. `core/tools/corpus/sources.toml` —— 版本钉死（`revision`）与 `license`
2. `core/assets/licenses/<id>/` —— `LICENSE*` 全文 + `SOURCE.md`
3. `core/Makefile` —— 打包参数（`--license` / `--source` / `--name` / `--min-category-count`）与 `NOTICE_SRCS_*`
4. `docs/data/base-lx-recipe.md` —— 层级表、钉死版本表、产物与分发规则
5. `docs/data/reports/` —— 当次构建报告（`report-{seed,category,base}.md` 的副本）

只改其中一处，等于让注册表与实现脱钩；§6 的机器校验就是为了拦住这种脱钩（当前尚未实现，见 §6.3）。

### 2.4 id 命名规则

- ASCII 小写 slug，`[a-z0-9-]`，不用下划线、不用中文、不用空格。
- 三层固定为 `basic` / `category` / `comprehensive`，**不随文件名变**（文件名是 `seed.lx` / `category.lx` / `base.lx`，见 §5.1）。
- 数据资产用内容命名（`english-words`），不用来源名。
- **新增层级必须先在本文件 §1.1 登记语义**（它解决什么、落在哪个 `delivery`、体积与许可上限），再改注册表；不接受"先加一行跑起来再说"。

---

## 3. 数据源准入流程

任何外部数据进入灵犀的产物，必须按顺序走完八步。每步给出输入、动作、产出、门禁；任一步门禁不过，流程终止，**不得带着未决问题入库**。

### 步骤 1 来源识别与许可取证

- 输入：候选来源的仓库 URL 或发布物。
- 动作：查 `README` / `LICENSE` / `COPYING` / 仓库根与**子目录**各自的 LICENSE / 每个数据文件的头部注释。子目录 LICENSE 只覆盖该子目录，仓库根许可不自动覆盖逐文件声明。
- 产出：一份带证据的清单（文件路径 + 原文引用 + 核验日期）。
- 门禁：**无显式许可声明 = 拒绝**。不得以"看着像公有领域""是官方文件的转录""是某某整理的词表"代替授权文本。

### 步骤 2 许可裁定

- 输入：步骤 1 的证据清单。
- 动作：把来源归入四类之一：

| 裁定 | 含义 | 处置 |
|---|---|---|
| 可用 | 有显式授权，义务可履行（署名 / 保留声明） | 走步骤 3–8 |
| 可用但带义务 | 授权成立，但要求署名、保留声明或整段版权文本随包 | 走步骤 3–8，且 `notice` 必须包含该来源 |
| 仅设计参考 | 法律上未必不可，但项目政策禁止（不封装、不复制第三方引擎/UI） | 只学做法，不搬数据与代码 |
| UNCLEAR | 无声明、声明不足、来源未具名、含无法履行的限制 | **不得进入任何产物**，先向作者确认（§9.1） |

- 产出：裁定结论 + 一句理由，写进 `core/assets/licenses/<id>/SOURCE.md` 的「许可（依据）」段。
- 门禁：UNCLEAR 一律不得入库；裁定为"可用"却写不出证据文件路径的，按 UNCLEAR 处理。

### 步骤 3 版本钉死

- 输入：裁定合格的来源。
- 动作：在 `core/tools/corpus/sources.toml` 加一个块：`kind`（`git` / `hf`）、`url`/`repo`、`revision`（完整 commit hash 或 HF revision）、`files`、`license`。
- 产出：`sources.toml` 的新条目；`core/Makefile` 顶部 `V_*` 变量同步该 hash 的前 8 位。
- 门禁：`sources.toml` 是**唯一版本源**。任何文档（含 `docs/data/base-lx-recipe.md`）写的版本都必须与它一致；不允许在 Makefile 或脚本里另写一套下载地址。

### 步骤 4 许可材料归档

- 动作：建 `core/assets/licenses/<id>/`，放 `LICENSE*`（逐字复制，不改写、不摘要、不合并多个许可）与 `SOURCE.md`。
- `SOURCE.md` 五段式（对齐现有 `core/assets/licenses/rime-wanxiang/SOURCE.md` 与 `core/assets/licenses/pinyin-data/SOURCE.md` 的口径）：

```markdown
# <来源名>

- 上游：<仓库 URL 与分支>
- 钉死版本：commit `<hash>`
- 许可：<SPDX>（依据：<具体文件路径>；<核验日期> 与上游原文逐字比对一致）
- 取用范围：<取了哪些文件、进哪本词库的哪个目标>
- 说明：<署名义务、已知来源风险、为何不取用其余部分>
```

- 门禁：`LICENSE*` 必须能被 `core/Makefile` 的 `append_licenses` 宏用 `$(LIC)/<id>/LICENSE*` 通配读到（文件名以 `LICENSE` 开头）；`SOURCE.md` 五段齐全，缺一段视为未完成。

### 步骤 5 转换器

- 动作：在 `core/tools/corpus/` 加子命令（当前形态为 `lexicon <source> --raw ... --out ... --report ...`，见 `core/Makefile` 的 `lexicon` 目标），把上游原始文件转成统一的中文词表中间格式：两列 TSV `text<TAB>categories`，已去重、已按 `text` 的 UTF-8 字节排序。
- 产出：`data/generated/<source>-words.tsv` 与一份 `--report` markdown。
- 门禁：确定性（同输入同输出）、可离线复跑（只读 `data/raw/`，不联网）、有 pytest 覆盖。报告里不得出现受限来源的原文词条与注释（受限来源的丢弃样例走 `--samples`，落 `data/` 下，不入库）。

### 步骤 6 读音与词频归属

- 读音只来自 `pinyin-data`（`kMandarin_8105.txt` 逐字主读音）与 `phrase-pinyin-data`（整词读音）。**不得**引入任何外部 LLM 标注读音，也不接受外部词库自带的读音列。
- 词频只来自灵犀自有语料（Wikipedia `20231101.zh` + LCCC-base），由 `lx-build count` 重算。**不得**把上游自带的文档频次（如 THUOCL 的 DF）、第三方词频搬进权重。
- 门禁：`core/Makefile` 的 `--source` 参数里若出现只提供"读音/词频"却不属于上述来源的条目，视为违规。

### 步骤 7 入库与去重

- 动作：`lx-build import-lexicon` 并入类别词。**基准层已有的词跳过**（大而全的基准是 `vocab-comprehensive.tsv` = rime-wanxiang ∪ 基础词库；类别层的基准是基础词库 `vocab-basic.tsv`）；读音优先整词命中（`--phrases`），其次逐字主读音（`--primary`），都不可用则丢弃该词并记入 `--samples`。
- 产出：`vocab-base.tsv`（大而全最终词表）、`vocab-category.tsv`（类别层 = 基础词库 + 类别词）、`vocab-category-only.tsv`（仅基础词库没有的类别词，审计用），以及 `report-import-lexicon-base.md` / `report-import-lexicon-category.md`。
- 门禁：`vocab-base.tsv` 内无重复 `text`；被跳过/丢弃的词数与理由必须能在报告里对上（丢弃总数 = 各理由计数之和）。

### 步骤 8 质量门槛与体积门禁

- 动作：给该层设置 `min_count`（位于 `core/dictionaries.toml`，落到 `core/Makefile` 的 `--min-category-count`），并确认 `size_limit`。
- 产出：`make check` 通过。
- 门禁：频次门槛只对类别层设；体积超限直接 FAIL，不允许"先合进去回头再压"。

### 3.1 四类裁定的真实案例

| 案例 | 裁定 | 依据与落点 |
|---|---|---|
| THUOCL（`thunlp/THUOCL`） | **可用**（须署名） | 仓库根 `LICENSE` 为 MIT（`Copyright (c) 2018 THUNLP`），见 `core/assets/licenses/thuocl/SOURCE.md`；11 个领域词文件进 `category` 与 `comprehensive`，词频列丢弃、由灵犀语料重算 |
| ESDB（`en-wl/wordlist`） | **可用但带 notice 义务** | 仓库根没有 `LICENSE`，授权文本在根 `Copyright` 文件（MIT-like，`Copyright 2000-2026 by Kevin Atkinson`），要求所有副本保留声明；见 `core/assets/licenses/esdb/SOURCE.md`。只作 `english-words` 数据资产 |
| rime-ice（`iDvel/rime-ice`） | **已移除，不再使用**（2026-10-22 P4） | 原裁定是「仅 GPL 分发，不得进安装包」，只能经 `import-rime` 进首启下载的 `base.lx`。P4 把大而全词源换成 `rime-wanxiang` 后，本仓不再引用 rime-ice：`sources.toml` 条目、`core/assets/licenses/rime-ice/`、`Makefile` 的 `RIME`/`V_RIME`/`NOTICE_SRCS_BASE` 已全部删除（`make check-policy` 的 check2/check3/check7 会自动拓孤立来源） |
| rime-wanxiang（`amzxyz/rime-wanxiang`） | **有条件可用**（2026-10-21 决策，非 §9.1 默认路径；2026-10-22 升为 `base.lx` 的默认词源） | 仅取 `dicts/{zi,jichu,diming}`，按上游声明的 CC BY 4.0 履行署名义务；产物是首启下载的 `base.lx`（含维基语料 → 整产物 CC-BY-SA-3.0）与全宽松变体 `base-wx.lx`。裁定由 UNCLEAR 改动是**产品决策**而非取得作者确认：仓库仅一份根级 CC BY 4.0、`dicts/` 无逐文件声明、正文无具名上游、git 历史在 `274c2e8d` 被重置、jichu 与 rime-ice `cn_dicts` 纯文本重叠 60.19%（既不能证明派生也不能证明独立）——这些残余不确定性全部记录在 `core/assets/licenses/rime-wanxiang/SOURCE.md`。排除 `en.dict.yaml` 的决定性理由：CHANGELOG `6647` + commit `dde7bf35` 证明它派生自 GPL-3.0 的雾凇/rime-ice 英文词库，现存 20,170 条仍逐字节同源 |

---

## 4. 构建流水线与门禁

### 4.1 目标链条

```
dirs → download → corpus ─┐
                  lexicon ┴→ vocab → counts → seed / base / category → keys → check
```

`core/Makefile` 的 `make all` 固定为 `seed base category keys check`：先基础（装机包内），再大而全（首启下载），最后类别（用自己的 `counts/category`，语料只有 LCCC）。

`vocab` 目标内部的五步链条（详见 `docs/data/base-lx-recipe.md`）：

```
import-seed   --tghz … --primary … --phrases …      --out vocab-basic.tsv
import-rime   --dict wanxiang/{zi,jichu,diming}.dict.yaml  --out vocab-rime.tsv
merge-vocab   --base vocab-rime.tsv --add vocab-basic.tsv
              --out vocab-comprehensive.tsv --report report-merge.md
import-lexicon --vocab vocab-comprehensive.tsv --words thuocl-words.tsv
              --out vocab-base.tsv --report report-import-lexicon-base.md
import-lexicon --vocab vocab-basic.tsv --words thuocl-words.tsv
              --out vocab-category.tsv --out-category vocab-category-only.tsv
              --report report-import-lexicon-category.md
```

其中 `merge-vocab` 是「大而全 = rime-wanxiang ∪ 基础词库」这一步（base 赢，只追加 `add` 里
`text` 不在 `base` 的词条），补上基础词库独有的 9,030 个词形；两次 `import-lexicon` 分别
产出大而全最终词表（基准 = `vocab-comprehensive.tsv`）与类别层词表（基准 = **基础词库**
`vocab-basic.tsv`）。

大而全的**全宽松变体** `base-wx.lx`（`comprehensive-wanxiang`）**与 `base.lx` 共用同一份词表**，
只差计数语料：**语言模型只用 LCCC**——维基是 share-alike，不能进标称全宽松的产物，这与
`counts/seed` / `counts/category` 同一口径。它**不在 `make all` 的依赖图里**：`counts` 配方末尾那条
`counts/base-wx` 步骤由 `WX_GOALS := $(if $(filter base-wx,$(MAKECMDGOALS)),1)` 守卫，只有命令行
直接点 `make base-wx` 时才真跑。这条计数必须留在 `counts` 配方里（`check9`/`check10` 只解析
`vocab` 与 `counts` 两个配方），代价是 `make base-wx` 会把 `counts/{base,seed,category}` 一并重算。
完整口径见 `docs/data/base-lx-recipe.md`「万象变体」一节。

| 目标 | 输入 | 输出 | 典型失败表现 |
|---|---|---|---|
| `dirs` | 无 | `data/{raw,corpus,generated,generated/counts/seed,generated/counts/category,generated/counts/base,out}` | 目录不存在时后续写入直接失败（`Writer::write_to` 不建父目录） |
| `download` | `sources.toml` | `data/raw/<source>/` | 网络失败、revision 不存在、稀疏 `files` 写错路径 |
| `corpus` | `data/raw/wikipedia`、`data/raw/lccc` | `data/corpus/{wiki,lccc}.txt` + `heldout-*.txt` | 繁简转换失败、留出集为空、`LIMIT` 取太小导致留出集不够 2 万句 |
| `lexicon` | `data/raw/thuocl`、`data/raw/rime-wanxiang`、`data/raw/` 根 | `thuocl-words.tsv`、`wanxiang/*.dict.yaml`、`english-words.tsv`、`english-typos.tsv` + 报告 | 子命令参数口径搞混（`thuocl` 的 `--raw` 指来源目录，`wanxiang` / `english` 指 `data/raw` 根） |
| `vocab` | 上一步 + `rime-wanxiang` + `pinyin-data` + `phrase-pinyin-data` | `vocab-basic.tsv`、`vocab-rime.tsv`、`vocab-comprehensive.tsv`、`vocab-base.tsv`、`vocab-category.tsv`、`vocab-category-only.tsv` | 读音取不到导致丢弃过多、`--primary` 路径写错、`merge-vocab` 参数写反（`--base` 必须是万象那张） |
| `counts` | `vocab-base.tsv` / `vocab-category.tsv` / `vocab-basic.tsv` + 语料 | `counts/{base,category,seed}/{unigram,bigram}.tsv` | 内存不足（`count` 峰值区间需 ≥16GB）、语料为空导致全零 |
| `seed` / `category` / `base` | vocab + counts | `data/out/{seed,category,base}.lx` + `NOTICE-*.txt` + `report-*.md` | `--source` 格式错（必须是 `name=version=license`）、体积超限 |
| `keys` | `vocab-base.tsv` + `counts/base/unigram.tsv` + 留出集 | `data/corpus/heldout-*.tsv` 加两列全拼/小鹤 | 读音缺失导致键为空 |
| `lexicon-wanxiang` / `base-wx` | `data/raw/rime-wanxiang/dicts/{zi,jichu,diming}.dict.yaml` + 基础词表 + THUOCL + 语料 | `data/generated/wanxiang/*.dict.yaml`、`counts/base-wx/`、`base-wx.lx` | 上游词表没过 `lexicon wanxiang` 清洗（权重 `6N` / `10s` 会让 `import-rime` 报 `bad weight` 整文件中止）；或 `WX_GOALS` 没生效（没从命令行直接点 `base-wx`）导致 `counts/base-wx` 空跑 |
| `check` | `data/out/*.lx` | 体积门禁 + 4 条冒烟查询 | 见 §4.3 |
| `check-nesting-wx` / `check-wx` | `data/out/{seed,category,base-wx}.lx` | 万象变体的嵌套断言 + 体积门禁 + 3 条冒烟查询 | **不挂进默认 `check`**（变体旁路），见 §4.3 |

### 4.1.1 冻结成员重算实验（`retained-base`）

`retained-base` 是一个独立的离线实验目标，不属于默认 `base` 发布链，也不得覆盖
`data/out/base.lx`。它用于验证“先按完整词表统计、再裁剪词表”是否让组合词的语言模型证据
在成员裁剪时丢失：先从完整 `vocab-base.tsv` 选择成员并导出冻结五列词表，再只用这批成员
重新切词、计数和打包。该实验不能写成已输入、未输入等特例词规则，也不能把实验结果解释为
完整语义语言模型的准确率证明。

实验门禁如下：

- 输入必须是注册表中已通过许可准入的同一词表、语料和来源版本；不下载新来源、不手改
  `counts`，缺少输入或许可证证据时报告 `BLOCKED`。
- 选择阶段的 `--retained-vocab-out` 必须保留原始文本、规范读音、weight、prior、flags，
  并以文本 + 读音的集合核对最终 `.lx` 槽位；不允许用量化后的 `.lx` 反推词表。
- 重算阶段必须使用冻结成员；最终 `pack` 关闭成员筛选（`max_entries=0`、
  `ambiguous_min_count=0`、`min_category_count=0`），但保留原 `kappa`、`lambda`、
  `min_bigram`、`max_successors`，因此不能把“成员改变”和“LM 参数改变”混为一谈。
- 起始文本对（`<s>`）与普通文本对、文本级 pair 与读音展开 pair、未知映射、最小次数
  过滤和后继上限裁剪必须分组报告；它们是不同单位，不能相加伪造单一保留率。
- 产物只写入 `data/generated/retained/base/` 与实验输出路径。正式替换 `base.lx` 需要
  单独评审，并再次核对 base + domain 的输入哈希、嵌套关系、许可和体积门禁。
- 构建必须显式传入受 guard 保护的 `LXB` 二进制；不得在测试进程内嵌套未加锁的默认
  `cargo run`。磁盘空间、内存或 guard 不满足时停止，不绕过门禁。

### 4.2 每一步的输入输出与失败

上表即口径。补充两条：

- **类别层用独立的 `counts/category`**（`--counts data/generated/counts/category`），语料**只有 LCCC**。原因见 §1.1：维基语料是 share-alike，维基派生的语言模型不能进宽松许可的 `category.lx`；基础层 `seed.lx` 同样只用 LCCC。`pack` 的 `build_lm` 会丢弃两端不在本词库里的词对（`unknown_text`），unigram 按本词库文本查找，多出的行不影响结果。
- **统计类别层要用 `vocab-category.tsv`（基础 + 类别），不能只用 `vocab-category-only.tsv`**：`core/tools/lx-build/src/segment.rs` 的规则是"单字不在词表里的字是边界、二元不跨越它"，只含类别词的窄表覆盖不了日常语料的大部分汉字，单独切会让整段语料变成 `Break`、计数≈0。这条错误一旦发生，表现为 `category.lx` 词条数骤降（`--min-category-count 2` 把它们全过滤了），而不是报错。

### 4.3 体积门禁与频次门槛

`core/Makefile` 的 `check` 目标：

- `seed.lx` > 8,388,608 字节 → FAIL
- `category.lx` > `CATEGORY_SIZE_LIMIT`（默认 12,582,912 = 12 MiB，全量实测 7.24 MiB）→ FAIL
- `base.lx` > 41,943,040 字节 → WARN（spec 允许到 60 MiB，待评测结论）
- `base.lx` > 62,914,560 字节 → FAIL

万象变体（`base-wx.lx`）的验收在**独立目标**里，故意不挂进默认 `check`——它是旁路产物，默认流水线不应要求它存在（`make base-wx` 还会连带重算 `counts/base`，十几分钟）：

- `check-wx`：`base-wx.lx` > 41,943,040 字节 → WARN；> 62,914,560 字节 → FAIL（与注册表 `comprehensive-wanxiang` 的 `size_limit` 一致）；外加 `wo` / `zhongguo` / `fufangdanshen` 三条首选词冒烟（`我` / `中国` / `复方丹参`）。
- `check-nesting-wx`：`seed ⊂ category ⊂ base-wx.lx`、`seed ⊂ base-wx.lx`（`dump_words` + `comm -23`，与 `check-nesting` 同构），并要求 `report-base-wx.md` 的 `of which basic tier` / `of which category tier` 名额溢出均为 0。
- 变体验收命令：`make base-wx && make check-nesting-wx && make check-wx`。

三层各有各的语料语言模型（`counts/seed` / `counts/category` 都是仅 LCCC，`counts/base` 是 wiki + LCCC，万象变体的 `counts/base-wx` 仅 LCCC），体积差异主要来自词条数与后继词数；**体积门禁是防失控上限，不是层级标识**。真实体积由全量构建实测确定，届时可再收紧（`core/dictionaries.toml` 与 `core/Makefile` 同步改，`make check-policy` 校验两者一致）。

频次门槛：`category` 目标固定 `CATEGORY_MIN_COUNT ?= 2`，语义是"该词在 LCCC 语料（`counts/category`）里被切分出来的次数 < 2 就丢弃"。理由：THUOCL 里大量领域词在我们的语料里根本不出现，保留它们只会塞进零频词条、白占体积，且对纠错/领域补全没有任何统计支撑。代价是最生僻的领域词会被过滤——需要时用 `make category CATEGORY_MIN_COUNT=0` 重建，并在报告里注明这次放宽了门槛。

**实测代价（2026-10-21 全量构建）**：138,615 个 THUOCL 类别词里有 122,721 个没过门槛（通用语料里太罕见），类别词库最终 71,573 个词条 = 基础词库 55,679 + 通过门槛的 THUOCL 词 15,894（7.24 MiB）。**全量 THUOCL 词不受门槛限制地保留在大而全词库里**（`base.lx` 的 `--min-category-count` 为 0，预留 121,305 个类别词名额）——要"宽松许可 + 语料验证过的常用领域词"用 `category.lx`，要"全量领域词"用 `base.lx`。

**准确率代价（2026-10-21 实测；当时大而全词源是 rime-ice，P4 换源后的数字见 `docs/eval/2026-10-23-*.md`）**：大而全词库的 600,000 个名额里，基础层预留 26,656、类别层预留 121,305，剩下名额给 rime-ice 词；这 147,961 个预留名额把 1,277,271 个低频 rime-ice 3 字以上词挤出词库。实测字准确率相对 2026-09-24 冻结基线：留出维基 85.7848% → 85.68%（−0.10pp）、留出 LCCC 88.9923% → 88.78%（−0.21pp）、hand-200 92.0908% → 91.62% / 91.70%（−0.47 / −0.39pp）；硬门禁（留出维基 ≥85%、hand-200 ≥89.35%）未破。这是"基础 ⊂ 类别 ⊂ 大而全"在产物层成立必须付的代价。候选缓解方案（均未实施）：①抬高 `base` 的 `--max-entries`（体积已 52.21 MiB，逼近 60 MiB 硬门禁）；②把类别层门槛后的词表反向作为大而全层的 `import-lexicon` 词表（需重构流水线）。

**跨批次 delta 怎么读（2026-10-23 起）**：`docs/eval/2026-10-21-*` 与 `docs/eval/2026-10-23-*`
之间的差**不是严格 A/B**。评测集的编码键由 `make keys` 用**当前**词表切分并编码，词表换代后同一句
话会被切成不同的键（2026-10-23 批次实测：wiki 313 行 / 1.6%、lccc 332 行的键与旧批次不同；
wiki-quanpin 的分母 141,870 字 vs 旧批次 141,328 字），因此跨日期只能比方向、不能比小数点。
严格 A/B 证据只能来自「同一份词表、只换语料」的控制产物（`data/experiments/base-wx-ctl.lx`
那类一次性本地实验——**未入库、不可用本仓库的 `Makefile` 复现**，它的报告也不在 `docs/eval/`）。
交付证据以 `docs/eval/2026-10-23-*.md` 为准，批次名 `2026-10-23` 是迁移批次的标签，不是文件生成
时的系统日期。

### 4.3.1 裁剪顺序与分层保护

`pack` 有 `--max-entries` 名额上限。名额不够时，`core/tools/lx-build/src/score.rs` 的 `prune()` 按固定顺序分配：

1. **全部 ≤ 2 字词**（无条件保留，不占后续名额）；
2. **`FLAG_BASIC` 词条**（基础层的词）预留名额；
3. **`FLAG_CATEGORY` 词条**（类别层的词）预留名额；
4. **其余 ≥ 3 字词**按 `c_eff` 降序（并列按文本升序，结果可复现）补到上限。

同一条词同时带基础位与类别位时，由基础层先认领，只占一份名额、只统计一次。

两条预留是**嵌套关系的硬要求**，不是优化：三层是「基础 ⊂ 类别 ⊂ 大而全」，大而全层里基础层的词和类别层的词大多来自 rime-wanxiang 行（`flags = 0`），纯按 `c_eff` 裁剪会把低频的 3+ 字基础词与领域词挤掉，层级就在产物上塌了（实测曾漏 17,495 个基础词、46,501 个类别词）。因此导入与合并工具负责打标记：`merge-vocab --add-flag basic` 给基础层词打 `FLAG_BASIC`，`import-lexicon` 给类别词打 `FLAG_CATEGORY`（已在基准词表里的词也打，保留基准的读音与权重），`import-lexicon --base-flag basic` 给「基准就是基础层」的场景整表打标。

名额连基础层与类别层都装不下时，从类别层开始截断（按 `c_eff` 降序），再截基础层——基础层是底座，优先级最高。

### 4.3.2 频次门槛的例外

`--min-category-count`（语料频次门槛）与 `--ambiguous-min-count`（歧义推断过滤）都**豁免带
`FLAG_BASIC` / `FLAG_CATEGORY` 的词条**。

原因很直接：这两条门槛一旦砍掉保留层的词，“基础 ⊂ 类别 ⊂ 大而全”就会在产物上断开——实测会掉
438 个基础词（基础 ∩ THUOCL 但语料里不足 2 次）与 138 个类别词（当时 rime-ice 词表里的歧义推断条目）。
门槛是为“扩充词”设计的质量过滤器，不该作用在底座上。

代价要说清楚：保留层里因此留着一千多条低频条目（其中一部分的读音是推断的、可能不准）。这是
“底座完整 + 领域覆盖”与“统计严格性”之间的取舍，本项目取前者。改动门槛时必须重跑嵌套验证
（导出三本 `.lx` 的词条做集合差集），确认没有词从上一层消失。

### 4.4 LICENSE / NOTICE 的自包含规则

- `lx-build pack --notice` 只写来源列表（名称 / 版本 / 许可 id），不含许可全文。
- `core/Makefile` 的 `append_licenses` 宏随后把 `core/assets/licenses/<id>/LICENSE*` 的逐字内容追加进 `NOTICE`，`<id>` 的顺序由 `NOTICE_SRCS_SEED` / `NOTICE_SRCS_BASE` / `NOTICE_SRCS_CATEGORY` 决定。
- 结果：每本词库的 `NOTICE` 必须能单独构成合规包——拿到 `base.lx` 与 `NOTICE-base.txt` 的人不必再逐个访问上游仓库。新增来源时必须同步这三个变量与注册表的 `notice` 字段（§6.1）。

---

## 5. 命名规范

### 5.1 id / 中文显示名 / 产物文件名 / META 的关系

- `.lx` 的 `META`（`core/crates/format/src/meta.rs`，TOML 节，引擎不解析）里 `name` = 层级 id（`basic` / `category` / `comprehensive`），另加 `display_name` 与 `description`。
- **产物文件名不改**：`seed.lx` / `base.lx` / `category.lx` 是 macOS 宿主与首启下载契约的一部分。注册表负责"层级 id ↔ 文件名"的映射，不要通过在文件名里挂层级名来表达层级。
- `attribution` 与 `sources` 也写进 `META`，它们的字符串值不参与 `build_id`（§7.2），但必须与实际打包的 vocab 一致。

### 5.2 中文显示名写什么

- 描述**装了什么**（内容与范围）：如"基础词库"= 通用规范汉字 8105 与常用词条（其它词库都在它之上扩充）；"类别词库"= 基础词库 + 领域类别词。
- 不写营销词与档位词：不要"专业版""增强词库""超级词库"，也不要写来源名（如"雾凇词库"）——来源名会把受限许可的名字带进分发物。
- `description` 允许写一长句，通常包含"覆盖什么 + 怎么分发"（例：`万象拼音词库全量词 + 基础词库 + 全部类别词的完整词库；语言模型派生自中文维基（share-alike）与 LCCC，整体按 CC-BY-SA-3.0 传播，首启下载，不进安装包`）。

### 5.3 唯一可写处

中文显示名与 description **只在 `core/dictionaries.toml` 里定义一次**，由 `core/Makefile` 的 `BASIC_DISPLAY` / `CATEGORY_DISPLAY` / `BASE_DISPLAY` 等变量**接收**（接收，不是定义），再传给 `--display-name`。禁止在别的脚本、文档生成器、构建报告里硬编码一份副本；需要引用时写"取自注册表"。

---

## 6. 许可自证与机器校验

### 6.1 `check-policy` 检查项清单

| # | 检查 | 失败含义 |
|---|---|---|
| 1 | 注册表每个 `[[dictionary]]` / `[[asset]]` 的 `build_target` 在 `core/Makefile` 里存在 | 注册表写了一个不存在的目标 |
| 2 | 每个 `sources` 条目在 `core/tools/corpus/sources.toml` 有块、有非空 `license` 声明，且与注册表 `license` **相容**（口径见下） | 版本源与注册表脱钩 |
| 3 | 每个 `notice` 条目在 `core/assets/licenses/<id>/` 有目录，且目录内至少一个以 `LICENSE` 开头的文件 | 许可材料缺失 |
| 4 | `core/Makefile` 的 `NOTICE_SRCS_SEED` / `NOTICE_SRCS_BASE` / `NOTICE_SRCS_CATEGORY` 与对应词库的 `notice` 列表集合相等 | NOTICE 会漏掉许可全文 |
| 5 | 打包参数与注册表字段一致：`--license` 等于 `license`、`--min-category-count` 等于 `min_count`、`--name` 等于 `id`、`--out` 的文件名等于 `file` | 改了注册表却没改 Makefile |
| 6 | 体积门禁存在且数值等于 `size_limit`（`seed` / `category` / `base` 三条 `test`） | 门禁被悄悄删掉或放宽 |
| 7 | 孤立来源检出：`sources.toml` 或 `assets/licenses/` 里存在、但不被任何注册表条目引用的 id | 换源后没清干净，或有未登记的来源在裸奔 |
| 8 | `delivery` 与 `license` 相容：`bundled` 层不得出现 copyleft 许可 | GPL 数据要进安装包 |
| 9 | 分层接线：注册表声明的 `vocab_baseline` / `lexicon_words` / `merged_into` 与 `core/Makefile` 的 `vocab` 目标实际接线一致（基线层词表在本层词表的派生闭包里、类别词表确实并入、`merged_into` 双向一致、无环） | 层级关系只写在文档里、构建实际没并（嵌套断链） |
| 10 | 语料来源声明：产物用的计数字典（`--counts`）对应的语料来源，必须同时出现在注册表 `sources` 与打包目标的 `--source` 里 | 宽松许可产物里混进了 share-alike 语料派生出的语言模型（合规事故） |

**第 2 项的相容口径**（注册表 `license` 是**整包收敛后的最严格许可串**，不是逐来源串）：

- 逐来源许可**宽松**（不含 `GPL` / `AGPL` / `LGPL` / `SSPL` 关键词，如 `MIT`、`Apache-2.0`、`BSD-*`、`Unicode-3.0`、`CC-BY-SA-3.0`）→ 与任何整包许可都相容（宽松来源并入更严格的整包不构成许可冲突）。
- 逐来源许可是 **copyleft** → 整包 `license` 必须是 GPL 系（整包串含 `GPL`）。
- `sources.toml` 里某来源的 `license` 缺失或为空 → 直接判失败（无许可声明即拒绝，见 §8.1）。

**第 3 / 7 项与「只有 SOURCE.md 的目录」**：`core/assets/licenses/shuangpin/` 只有 `SOURCE.md`、没有 `LICENSE*`——那七张双拼键位表是本仓库独立重写的功能事实表，不是外部来源，因此它不在任何词库的 `notice` 里。检查器只对注册表 `notice` 列出的 id 要求 `LICENSE*`（第 3 项），反向的孤立检测（第 7 项）也只对**含 `LICENSE*` 文件**的目录报孤立；只有 `SOURCE.md` 的目录不算孤立。

**第 5 项的取值口径**：`--license` / `--name` / `--out` / `--min-category-count` 比对取值；`--display-name` / `--description` **只查参数在不在**，不比对取值——注册表的 `description` 是更长的散文口径（写明覆盖范围与分发方式），Makefile 侧的 `*_DESC` 是打包用简写，两者不必逐字相同。注册表有值而 Makefile 缺参数，照样报问题。

### 6.2 CI

在数据流水线跑完后执行：`make check-policy`（实现见 §6.3）。失败时的修法一律是**改实现去对齐注册表**，不是反过来改注册表去对齐实现——除非这次变更本身就是“换数据集”，那就要按 §2.3 把五处一起改并留下评审记录。

### 6.3 当前实现状态

**已实现（可在本仓库直接跑）**：

| 能力 | 实现位置 | 说明 |
|---|---|---|
| 词库注册表 | `core/dictionaries.toml` | 三层词库 + 一个 `[[asset]]`；`size_limit` / `min_count` / `display_name` / `description` / `merged_into` 字段齐全 |
| 策略检查器 | `core/tools/corpus/corpus/policy.py` | 10 项检查，只用标准库（`tomllib` + `re` + `pathlib`），不联网、不读 `data/` 下的构建产物；`core_dir` 默认按模块位置推导（`Path(__file__).resolve().parents[3]` = `core/`），可用 `--core-dir` 覆盖 |
| 检查器 CLI 入口 | `core/tools/corpus/corpus/cli.py`（`check-policy` 子命令） | `uv run --directory core/tools/corpus python -m corpus.cli check-policy`（可选 `--core-dir`） |
| `make check-policy` | `core/Makefile` | `$(PY) check-policy`；已挂进 `check` 目标的依赖链，`make check` 顺带做策略校验 |
| CI 接线 | `.github/workflows/ci.yml` | 在 `pytest -q` 之后跑同一条 CLI 命令 |
| 检查器单测 | `core/tools/corpus/tests/test_policy.py` | 迷你仓库逐项验证 10 项检查的通过/失败，外加“真实仓库全绿”用例 |
| 来源块扩展 | `core/tools/corpus/sources.toml` | 新增四个块：`thuocl`（MIT）、`esdb`（MIT-like，许可在根 `Copyright`）、`typos`（MIT）、`cspell-software-terms`（子目录 MIT；仅 software-terms 子目录） |
| 词表转换子命令 | `core/tools/corpus/corpus/cli.py` 的 `lexicon thuocl` / `lexicon english` | 转换器在 `core/tools/corpus/corpus/lexicon/{thuocl,english}.py`；`thuocl` 负责拼音键空间可编码过滤（156,289 → 148,032） |
| `import-lexicon` | `core/tools/lx-build/src/commands/import_lexicon.rs` | `--vocab --words --primary --phrases --out --out-category --report --samples`；`--out` = 基准词表 + 新词，`--out-category` = 只含新词 |
| `merge-vocab` | `core/tools/lx-build/src/commands/merge_vocab.rs` | `--base --add --out --report`；base 赢、base 行逐字节不动，只追加 `add` 里 `text` 不在 `base` 的词条（同一 `text` 的多读音整组追加/整组丢弃） |
| `pack` 新参数 | `core/tools/lx-build/src/commands/pack.rs` | `--display-name`、`--description`、`--min-category-count`；类别词预留名额的裁剪逻辑在 `core/tools/lx-build/src/score.rs` 的 `prune()` |
| META 新字段 | `core/crates/format/src/meta.rs` | `Meta` 新增 `display_name: Option<String>` 与 `description: Option<String>`（可选字段，旧文件没有也照样解析） |

问题逐行打到 stderr，全绿时 stdout 打一行 `check-policy: OK (10 checks, 3 dictionaries + 1 asset)`；退出码 0 = 绿，1 = 红。问题字符串统一带 `checkN:` 前缀与 id / 文件位置，便于定位。

**10 项的判定口径**：

1. `build_target` 必须是 `core/Makefile` 里的真实目标名（行首无空白的 `<name>:` / `<name> ::`）。解析前先做变量替换：解析 `NAME := value` / `NAME ?= value` / `NAME = value`，把 `$(VAR)` / `${VAR}` 递归展开（深度 ≤ 5，未知变量原样保留）。
2. 每个 `sources` id 必须在 `core/tools/corpus/sources.toml` 有同名块；块的 `license` 不得缺失；宽松来源与任何整包许可相容，copyleft 来源要求整包 `license` 含 `GPL`（口径详见 §6.1）。
3. 每个 `notice` id 必须有 `core/assets/licenses/<id>/` 目录，且目录里至少一个文件名以 `LICENSE` 开头的文件。
4. `NOTICE_SRCS_SEED` / `NOTICE_SRCS_BASE` / `NOTICE_SRCS_CATEGORY` 展开后按空白切分，与 `basic` / `comprehensive` / `category` 的 `notice` 集合**相等**（`[[asset]]` 不参与：英文词表不打包，没有 NOTICE 汇总）。
5. 打包目标（`build_target` 所指目标的配方）的 `--license` == 注册表 `license`（剥引号）、`--name` == `id`、`--out` 的文件名 == `file`、`--min-category-count` == `min_count`（该参数不出现等价于 0）；注册表有 `display_name` / `description` 时，目标里必须有 `--display-name` / `--description`（取值不比对，见 §6.1）。
6. 每个 `size_limit > 0` 的词库，其数值必须出现在 `check` 目标的配方里（`8388608` / `62914560`）；`[[asset]]` 的 `size_limit = 0` 不查。
7. 孤立来源双向检出：`sources.toml` 里有、但不被任何条目的 `sources` / `notice` 引用的 id；以及 `assets/licenses/` 下**含 `LICENSE*` 文件**、但不被任何 `notice` 引用的目录。只有 `SOURCE.md` 的目录（如 `shuangpin`）不算孤立。
8. `delivery = "bundled"` 的词库：整包 `license` 不得含 copyleft 关键词，且它的每个 `sources` 在 `sources.toml` 里的许可也不得是 copyleft。**GPL 数据禁止进 `seed.lx` / 装机包**是红线，这条的问题字符串里会写明。
9. 分层接线：解析 `core/Makefile` 的 `vocab` 目标（合并续行）得到「产物词表 → 输入词表 / 类别词表」的派生图，对每个注册表条目校验：①`vocab_baseline` 声明的基线层词表在本层词表的**传递输入闭包**里（否则本层不是基线层的扩充）；②`lexicon_words` 声明的类别词表确实出现在本层词表的生成命令里；③`merged_into` 与「本层词表是否被别的层当基线」双向一致；④基线关系无环。
10. 语料来源声明：解析 `counts` 目标得到「计数字典目录 → 语料文件」映射（语料文件 → 来源 id 的对应表写死在检查器里，不做猜测），再对每个词库的打包目标读 `--counts` 与 `--source`：该计数字典用到的每个语料来源，都必须出现在注册表 `sources` 与目标的 `--source` 里。**这条是合规检查**：宽松许可产物（如 `seed.lx` / `category.lx`）一旦用了维基语料派生的语言模型，share-alike 义务就落到了纯宽松产物上。历史命名别名（如 `wikipedia-zh` ↔ `wikipedia`）走显式别名表，不做字符串猜测。

**尚未覆盖（仍靠人工核对）**：

- `sources.toml` 的 `revision` 与 `core/Makefile` 的 `V_*` 前 8 位没有自动比对（§3 步骤 3 的规定），需要人工核对。
- copyleft 判定是关键词匹配（`GPL` / `AGPL` / `LGPL` / `SSPL`），不做 SPDX 表达式求值；“整包必须是 GPL 系”只看整包串是否含 `GPL`。
- `--display-name` / `--description` 只查参数存在性，不比对取值。
- `check` 目标里的 40 MiB 警告线（`41943040`）不在注册表里，属于有意保留的软门禁，不查。

**未实现（后续）**：

- **引擎侧多词库支持**：引擎目前只有 `base` + `user` 两个词库槽位，`category.lx` 只作数据层，不进运行时加载（见 §1.3、§9.2）。
- **英文词表不进 `.lx`**：ESDB / CSpell software-terms / typos 只作数据资产，产出的 `english-words.tsv` / `english-typos.tsv` 不参与打包，也不进词库（见 §9.3）。

### 6.4 人工复核清单（对外分发前）

- [ ] 每本产物都有对应 `NOTICE`，且 `NOTICE` 里能读到全部 `notice` 来源的许可全文
- [ ] `seed.lx` 不含任何 GPL 来源（含测试固定件、样例、注释、`--report` 输出）
- [ ] `base.lx` 的下载页链接到本仓库（配方 + GPL 全文）
- [ ] `docs/data/reports/` 里当次报告已入库，且不含受限来源的原文词条/注释/权重
- [ ] 注册表、`sources.toml`、`assets/licenses/`、`Makefile` 四处版本号一致
- [ ] 体积门禁全绿，`make check` 的 4 条冒烟查询有输出
- [ ] 宽松许可产物（`seed.lx` / `category.lx`）的语言模型只来自 MIT 语料（LCCC），不含维基派生成分

---

## 7. 变更评审与发布

### 7.1 一次词库变更要动的文件

| 变更类型 | 必改 |
|---|---|
| 新增/替换数据源 | 注册表（`sources` / `notice` / `license`）、`sources.toml`、`assets/licenses/<id>/{LICENSE*,SOURCE.md}`、`core/tools/corpus/` 转换器 + pytest、`core/Makefile`（`V_*`、`NOTICE_SRCS_*`、对应目标）、`docs/data/base-lx-recipe.md`、`docs/data/reports/` |
| 只调门槛/门禁 | 注册表（`min_count` / `size_limit`）、`core/Makefile`（`CATEGORY_MIN_COUNT` / `CATEGORY_SIZE_LIMIT` / `check`）、`docs/data/base-lx-recipe.md` |
| 只调打包参数 | `core/Makefile`、`docs/data/base-lx-recipe.md` 的参数节，并在报告里记录新旧 `build_id` |
| 只改文档/显示名 | 注册表、引用该名字的文档（不改 `file`，产物名不动） |

### 7.2 版本与 `build_id`

- `pack --build-id` 是 FNV-1a over `vocab‖unigram‖bigram‖params`：`params` 由 `core/tools/lx-build/src/commands/pack.rs` 的 `Options::params()` 生成（λ、κ、`min_bigram`、`max_successors`、`max_entries`、`ambiguous_min_count`、量化范围、拼音表哈希）。
- 同输入、同参数 → 同 `build_id`。改 `sources.toml` 的 `revision`、改哪些词表文件参与、改打包参数，都会换 `build_id`。
- `--source` / `--attribution` / `--license` 这些只进 `META`、不进 hash，**改它们不会换 `build_id`**；`lx-build` 自身的算法改动也不进 hash。判断"这次构建用的是哪版算法"要看 `lx-build` 的版本/提交号，不能只看 `build_id`。
- 报告里的 `build_id` 必须与 `.lx` Header 一致（`lx-build report` 可读回）。

### 7.3 回退

- 回退 = 把 `core/tools/corpus/sources.toml` 的 `revision` 与 `core/Makefile` 的 `V_*` 换回旧值，然后 `make clean-data && make all` 重建（`clean-data` 保留 `data/raw`，但换源后对应来源目录需要重新 `make download`）。
- 已分发的产物不能靠改注册表"追认"：注册表变更必须与重建的产物同批发布，报告里记录新旧 `build_id`。

---

## 8. 禁止事项

1. **禁止无许可声明的数据入库。** 来源说明、数据集名字、上游作者自述都不是授权（§3 步骤 1）。
2. **禁止 GPL 数据进 `seed.lx` / 装机包 / 测试固定件 / 样例 / 注释 / `--report` 输出。** 受限来源的丢弃样例只能走 `--samples`，落 `data/`（gitignore）。
3. **禁止把外部词频、LLM 标注读音搬进权重或读音列。** 词频只由 `lx-build count` 在灵犀自有语料上重算；读音只来自 `pinyin-data` / `phrase-pinyin-data`。
4. **禁止手改生成物。** `data/` 下全部产物（含 `vocab-*.tsv`、`counts/`、`.lx`、报告）都不入库、不手改，`.gitignore` 已覆盖；要改就改输入或参数再重建。
5. **禁止绕过 `min_count` / `size_limit` 门禁。** 超限就压参数或换策略，不许删 `check` 里的 `test`，也不许把阈值写大来"先过一版"。
6. **禁止把中文显示名硬编码在注册表与 `core/Makefile` 之外。**（§5.3）
7. **禁止用 `UNCLEAR` 来源做"先合进去再补许可"。** 未确认的授权到期也补不回来。

---

## 9. 例外与升级路径

### 9.1 UNCLEAR 数据

1. 先向作者/维护者书面确认，索取：语料来源清单、再分发授权声明、派生数据的权重生成方法。保留往来记录（链接或截图路径写进 `SOURCE.md` 的「说明」段）。
2. 拿到明确授权后，按 §3 的八步从头走一遍；裁定结论从 UNCLEAR 改成"可用"必须附证据。
3. 未确认前，该来源**不进任何产物**：不进 `.lx`，不进 `data/generated/` 之外的中间件，也不进评测集。允许进 `docs/research/` 作为调研材料，并显式标注 UNCLEAR。
4. 现有案例：`rime-wanxiang` 的中文词库（`docs/data/reports/2026-10-21-data-licensing-survey.md` §8.1）曾是 UNCLEAR 的典型；2026-10-21 经产品决策改为「有条件可用 + 署名义务 + 残余风险记录」（裁定与理由见 §3.1），**没有走本节的作者书面确认路径**——这是有意为之的例外，不是流程失效，复核时必须知道这一点。

### 9.2 引擎要支持多词库时要动的位置（本轮不做）

下列改动属于独立里程碑，先登记在此，避免被"顺手"混进数据层变更：

- `Lexicon` 槽位：从 `base` + `user` 扩到可挂载第三本（`category`），需要明确的加载顺序与冲突优先级。
- FFI `dict_path`：单路径参数要扩成多路径或目录 + 清单，且保持 ABI 兼容策略。
- 宿主（`apple/macos/`）加载与回落：`category.lx` 缺失/损坏时必须回落到"只有 `base.lx`"且不影响输入。
- `build_id` 校验：每本词库各自的 id 与"这套构建一起发布"的组合标识要分开，否则单独更新 `category.lx` 会让 `base.lx` 的校验失效。

### 9.3 英文词表进产品的前置条件

`english-words` 目前只是数据资产。`.lx` 的键空间是 414 个无声调拼音音节（`core/crates/pinyin/src/syllable.rs`，`ü` 一律写 `v`），没有容纳拉丁字母词的键空间。要进产品必须先给引擎加拉丁字母键通路（键空间、编码、FFI、宿主加载），然后才能讨论它落在哪一层、用哪个 `delivery`。在那之前，任何"把英文词塞进 `.lx`"的做法都是数据污染。

---

## 附：相关文档

- `core/dictionaries.toml` —— 词库注册表（唯一事实源）
- `core/Makefile` —— 构建流水线与门禁
- `core/tools/corpus/sources.toml` —— 钉死版本（唯一版本源）
- `core/assets/licenses/<id>/SOURCE.md` —— 逐来源许可材料
- `docs/data/base-lx-recipe.md` —— 可复现 `build_id` 的构建配方
- `docs/data/reports/2026-10-21-data-licensing-survey.md` —— 本轮许可调查与迁移决策
- `docs/governance/licensing-redlines.md` —— 许可红线
- `docs/research/中文输入法-灵犀-Response.md:584` —— "不给用户词库选择"的产品结论
