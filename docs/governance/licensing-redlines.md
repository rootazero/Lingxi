# 许可红线（暂不生效）

> **本文件已从 `CLAUDE.md` 迁出**（2026-10-20 修订）。当前灵犀项目不做商业化与开源发布决策，本文件内容仅作历史与设计意图保留参考；CLAUDE.md 不引用、不链接。

> **工程基本约束保留**：`apple/macos/Sources/` 与 `core/` 仍按"不引入任何 GPL 代码，不引入任何第三方 UI 依赖"原则工作；迁出本文件的目的不是放开这条约束，而是把它从宪法移到设计意图层，等到商业化与开源设计决定时再行回引。

---

## 许可红线（迁自 `CLAUDE.md` §4，铁律）

| 来源 | 许可 | 允许 | 禁止 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | 学设计：crate 分层、词图、个人 n-gram、评测方法；**AI 引擎设计**（字级 LM 重打分、云联想序号与防抖、`Predictor` 接缝）（2026-09-23 修订） | 依赖、复制代码 |
| rime-ice（雾凇拼音） | GPL-3.0-only | **已移除，不再使用**（2026-10-22 P4 把大而全词源换成 rime-wanxiang）：`sources.toml` 条目、`assets/licenses/rime-ice/`、`Makefile` 的 `RIME`/`V_RIME`/`NOTICE_SRCS_BASE` 均已删除 | 重新引入（历史约束仍适用：只能进首启下载的 `base.lx`，不得进安装包、测试固定件、样例、注释、`--report` 输出） |
| squirrel / librime | squirrel **GPL-3.0**；librime 代码 **BSD-3-Clause**（2014-12-29 起由 GPL 改为 BSD） | 学 schema 与 translator 设计；librime 另学拼写可信度、纠错、补全、n-best、用户词排序（2026-09-23 修订；2026-10-21 订正 librime 许可） | 封装、复制（**项目政策，非法律障碍**：librime 的 BSD-3 允许 vendored，但本红线不放开） |
| KeyboardKit | tag ≤ 8.9.0 为 MIT | 提取布局参数与色值 | 引入依赖（v11 二进制闭源） |
| THUOCL（`thunlp/THUOCL`） | MIT | 11 类领域词进 `category.lx` 与 `base.lx`；须署名「使用了清华大学开放中文词库」；词频列丢弃、由灵犀自有语料重算 | 搬用上游 DF 词频；进 `seed.lx` 前不重新核对 `MIT AND Unicode-3.0` 表达式 |
| ESDB / en-wl wordlist（`en-wl/wordlist`） | MIT-like（授权文本在根 `Copyright` 文件，不在 `LICENSE`） | 只作 `english-words` 数据资产（不进 `.lx`）；分发时保留 `Copyright` 声明 | 忽略 notice 义务；当作公有领域处理 |
| CSpell software-terms（`streetsidesoftware/cspell-dicts`） | 子目录 `dictionaries/software-terms/LICENSE` 为 MIT；**仓库根 `LICENSE` 是 GPL-3.0，不可用** | 只取该子目录的五个词表文件，作 `english-words` 数据资产 | 取用子目录之外的任何词典；按仓库根许可理解；引入 CSpell 代码 |
| crate-ci/typos | MIT（根 `LICENSE-MIT`） | 只取拼写数据（`words.csv` / `english.csv` / `allowed.csv`）作误拼对照 | 引入 typos 的任何代码 |
| rime-wanxiang / 万象拼音（`amzxyz/rime-wanxiang`） | 仓库根一份 **CC BY 4.0**；`dicts/` 无逐文件声明；词表由未具名「32GB 多领域语料」生成（2026-10-21 复核后由 UNCLEAR 改为**有条件可用**） | 只取 `dicts/{zi,jichu,diming}.dict.yaml`，经 `corpus lexicon wanxiang` 清洗后进 `base.lx`（`comprehensive`，默认词源）与 `base-wx.lx`（`comprehensive-wanxiang`）；两本都是首启下载，须履行 CC-BY-4.0 署名义务 | 进 `seed.lx` / 装机包；取用 `en.dict.yaml`（派生自 GPL-3.0 的雾凇英文词库）、`mixed`、`abbrev`、`t9_abbrev`、`cuoyin`（code 是错误读音）；`custom/jm_flypy.txt`（商业输入法导出件，永久不可用）。残余不确定性见 `core/assets/licenses/rime-wanxiang/SOURCE.md` |

- 不引入任何 GPL 代码；不引入任何第三方 UI 依赖。
- 安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。`base.lx` 不是 GPL-3.0-only 了，
  但也不是宽松许可产物：它的语言模型派生自中文维基（share-alike），整产物按 `CC-BY-SA-3.0 AND
  GFDL-1.3-or-later AND MIT AND Unicode-3.0` 传播——这仍然满足「不进安装包」，但分发时必须带
  NOTICE-base.txt（内含署名与许可全文）并同样以 CC-BY-SA-3.0 公开衍生作品。真正全宽松的大而全
  等价物是 `base-wx.lx`（仅 LCCC 语料，`CC-BY-4.0 AND MIT AND Unicode-3.0`）。
- `assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`；对外分发前逐个核对（`wikipedia/` 目前缺 GFDL-1.3 全文）。

---

## 数据许可准入规则

以下四条对所有数据集生效，与具体来源无关（配套流程见 `docs/governance/dictionary-management.md` §3）：

1. **无许可声明即拒绝。** 判定以可引用的授权文本为准（`LICENSE` / `COPYING` / 根 `Copyright` / 子目录 `LICENSE`）；来源说明、数据集名称、上游作者自述、「是官方文件的转录」都不构成授权。
2. **UNCLEAR 一律不入库。** 无声明、声明不足、语料来源未具名、含无法履行的限制（如 LDC 商业限制）——都属 UNCLEAR，未拿到作者书面确认前不得进入任何产物。
3. **子目录 `LICENSE` 只覆盖该子目录。** 仓库根许可不自动覆盖逐文件声明，逐文件声明也不向上覆盖整个仓库；实际取用范围必须在 `core/assets/licenses/<id>/SOURCE.md` 里写明。
4. **GPL 数据禁止进 `seed.lx` 与装机包。** 含测试固定件、样例、注释、`--report` 输出；受限来源的丢弃样例只能走 `--samples` 落 `data/`（gitignore）。

---

**备注**：宪法层（`CLAUDE.md`、`AGENTS.md`、`core/CLAUDE.md`）在决定商业化与开源发布前不会引用本文件。具体引入新代码 / 依赖 / 数据集时仍按"不引入任何 GPL 代码、不引入任何第三方 UI 依赖"原则审查。
