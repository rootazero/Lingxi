# 许可红线（暂不生效）

> **本文件已从 `CLAUDE.md` 迁出**（2026-10-20 修订）。当前灵犀项目不做商业化与开源发布决策，本文件内容仅作历史与设计意图保留参考；CLAUDE.md 不引用、不链接。

> **工程基本约束保留**：`apple/macos/Sources/` 与 `core/` 仍按"不引入任何 GPL 代码，不引入任何第三方 UI 依赖"原则工作；迁出本文件的目的不是放开这条约束，而是把它从宪法移到设计意图层，等到商业化与开源设计决定时再行回引。

---

## 许可红线（迁自 `CLAUDE.md` §4，铁律）

| 来源 | 许可 | 允许 | 禁止 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | 学设计：crate 分层、词图、个人 n-gram、评测方法；**AI 引擎设计**（字级 LM 重打分、云联想序号与防抖、`Predictor` 接缝）（2026-09-23 修订） | 依赖、复制代码 |
| rime-ice（雾凇拼音） | GPL-3.0-only | 数据经 `lx-build import-rime` 导入为可下载的 `base.lx`，以 GPL 分发 | 进安装包；进测试固定件、样例、注释、`--report` 输出 |
| squirrel / librime | GPL-3.0 / BSD-3 | 学 schema 与 translator 设计；librime 另学拼写可信度、纠错、补全、n-best、用户词排序（2026-09-23 修订） | 封装、复制 |
| KeyboardKit | tag ≤ 8.9.0 为 MIT | 提取布局参数与色值 | 引入依赖（v11 二进制闭源） |

- 不引入任何 GPL 代码；不引入任何第三方 UI 依赖。
- 安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。
- `assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`；对外分发前逐个核对（`wikipedia/` 目前缺 GFDL-1.3 全文）。

---

**备注**：宪法层（`CLAUDE.md`、`AGENTS.md`、`core/CLAUDE.md`）在决定商业化与开源发布前不会引用本文件。具体引入新代码 / 依赖 / 数据集时仍按"不引入任何 GPL 代码、不引入任何第三方 UI 依赖"原则审查。
