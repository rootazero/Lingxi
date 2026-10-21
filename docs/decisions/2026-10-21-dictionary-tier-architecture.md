# 2026-10-21 词库分层与数据准入决定

配套文档：流程与规范见 `../governance/dictionary-management.md`（SOP）；构建配方见 `../data/base-lx-recipe.md`；许可取证见 `../data/reports/2026-10-21-data-licensing-survey.md`；机器校验的实现见 `../../core/tools/corpus/corpus/policy.py`。

| # | 分岔 | 决定 | 一句话理由 |
|---|---|---|---|
| D1 | 三本词库之间是什么关系 | **基础 ⊂ 类别 ⊂ 大而全**，三层是嵌套而不是并列；「基础词库允许用户替换，官方维护的词库 = 基础 + 扩充」 | 只有嵌套才能保证任何一层的词都在更大的一层里，扩充层才能被信任为「基础 + 增量」而不是另一份互不相干的词表 |
| D2 | 嵌套靠什么保证 | 打包裁剪时给基础层、类别层**预留名额**（`FLAG_BASIC` / `FLAG_CATEGORY`），顺序：全部 ≤2 字词 → 基础层 → 类别层 → 其余按 `c_eff` | 纯按词频裁剪会把低频的 3+ 字基础词和领域词挤掉，层级就在产物上塌了（实测曾漏 17,495 个基础词、46,501 个类别词） |
| D3 | 类别词库要不要进运行时 | **只做数据层**：产出独立的 `category.lx`，不改引擎 / FFI / 宿主 | 引擎目前只有 `base` + `user` 两个词库槽位；加第三个槽位是独立议题，不应阻塞词库建设 |
| D4 | 层级的中文名给谁看 | 只用于**工程与文档**（注册表 / META / NOTICE / 构建报告），App 界面不暴露层级选择 | 界面里出现「基础词库 / 大而全词库」会让用户以为要自己选词库，实际上官方词库已经是基础 + 扩充的合成物 |
| D5 | 类别词库收什么 | 只收**宽松许可 + 具名 + 领域**的数据：THUOCL（MIT，11 类 156,289 词形，可编码后 148,032） | 同一批词里同时满足「有明确授权」「有出处」「是领域词」的只有 THUOCL |
| D6 | 词频从哪来 | **全部用灵犀自有语料重算**（维基 + LCCC），上游 DF 一律丢弃；类别层再加语料频次门槛（默认 ≥ 2 次） | 上游 DF 的语料不可知、口径不可比；零频领域词只占体积不产生任何统计支撑 |
| D7 | 读音从哪来 | 复用灵犀既有机制：整词命中 `phrase-pinyin-data`，否则逐字取 `kMandarin_8105` 主读音并标 `FLAG_INFERRED` | 不引入 qingjian 那套 LLM 标注读音（来源不可追、错误率未量化），也不新造第三套读音体系 |
| D8 | 英文词表进不进 `.lx` | **不进**：ESDB / CSpell software-terms / typos 只作数据资产 | `.lx` 键空间只有 414 个无声调音节，英文词没有键；要做英文输入是独立特性 |
| D9 | 没有许可声明的数据 | **一律拒绝**（iDvel / shengdoushi / liuxilu 三个词表仓库均无许可声明） | 无声明 ≠ 默认可用；把「查不到」当「可以」是数据合规里最常见的翻车点 |
| D10 | 词库管理怎么保证不腐化 | **注册表 + 策略检查器 + CI 门禁**：`core/dictionaries.toml` 是唯一事实源，`make check-policy`（10 项检查）在 CI 里跑 | 靠人记着改五处（注册表 / sources.toml / 许可目录 / Makefile / 文档）必然漏，漏一次就是合规事故 |
| D11 | 每层用什么语料算语言模型 | **按许可口径分家**：基础层 `counts/seed`（仅 LCCC）、类别层 `counts/category`（仅 LCCC）、大而全 `counts/base`（维基 + LCCC） | 维基是 CC-BY-SA-3.0 AND GFDL-1.3-or-later（share-alike），维基派生的语言模型不能藏在标着 `MIT AND Unicode-3.0` 的产物里；这不是体积优化，是合规隔离 |
| D12 | 频次门槛能不能砍保留层 | **不能**：门槛只砍“纯扩充词”，`FLAG_BASIC` / `FLAG_CATEGORY` 词条豁免频次门槛与歧义过滤 | 门槛一旦砍掉保留层的词，“基础 ⊂ 类别 ⊂ 大而全”就在产物上断开（实测会掉 438 个基础词、138 个类别词）；代价是保留层留约一千多条低频条目 |

## 影响面

- 构建：`core/Makefile` 的 `vocab` 目标是一条五步链（`import-seed` → `import-rime` → `merge-vocab --add-flag basic` → `import-lexicon` 两次），产物 `seed.lx` / `category.lx` / `base.lx`。
- 许可：新增 `core/assets/licenses/{thuocl,esdb,cspell-software-terms,typos}/`；`base.lx` 的 NOTICE 增加 THUOCL。
- 治理红线：`docs/governance/licensing-redlines.md` 增补 THUOCL / ESDB / CSpell / typos / rime-wanxiang 条目，并订正 librime 实为 BSD-3-Clause（项目政策仍禁止封装，措辞按事实修正）。
- 产物层级的可验证性：`core/crates/dict/examples/dump_words.rs` 导出任一 `.lx` 的全部词条，三层词集合必须满足嵌套关系；`check-policy` 第 9 项从注册表与 Makefile 两侧校验接线，第 10 项校验语料来源声明（宽松产物不得混入 share-alike 语料）。
