# 万象词库迁移（base.lx 词源替换）执行计划

- 日期：2026-10-22
- 上游调研：`docs/research/2026-10-21-dictionary-sources-survey.md`
- 用户决策（四条，均为明确答复）：
  1. **替换 `base.lx` 词源**，先用 variant 验证，数据达标才切默认；
  2. **去掉中文维基语料**，`counts` 只用 LCCC → 大而全层许可收敛为 `CC-BY-4.0 AND MIT AND Unicode-3.0`；
  3. 纳入 `jichu + zi + diming` 三本（词条 + 多音字先验 + 行政区划专名）；
  4. gstack 暂不升级。
- 用户授权：词库协议可与程序协议分离，可继承上游协议；必要时可建独立词库仓库 `Lingxi-data`。

## 不变量（不可破坏）

1. `seed.lx` / `category.lx` 的构建路径、许可、体积门禁**一行不改**。
2. `basic ⊂ category ⊂ 大而全` 的嵌套断言在**每一本**大而全产物上都成立。
3. `make check-policy`（10 项）与 `make check` 保持全绿；`cargo fmt/clippy/test` 不退化。
4. 现有 `base.lx`（rime-ice 词源）在切换决议前保持可构建，作为回归基线。
5. GPL 词条不得进入任何标称宽松许可的产物；`.lx` 与 `core/data/` 不入库。

## 阶段

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| P1 注册 | `sources.toml` 加 `rime-wanxiang`（钉 tag commit）；`assets/licenses/rime-wanxiang/{LICENSE,SOURCE.md}`；Makefile 加 `WX/V_WX/NOTICE_SRCS_BASE_WX` 与 `vocab-wx`/`base-wx` 目标；`dictionaries.toml` 加 `comprehensive-wanxiang` 条目（`delivery=artifact`） | `make check-policy` 10/10；`make base` 未受影响 |
| P2 构建 | `make base-wx` 产出 `base-wx.lx`；`counts/base-wx` 只用 LCCC；跑三层嵌套断言 | 产物存在；`seed ⊂ base-wx`、`category ⊂ base-wx` 差集为 0；名额溢出为 0 |
| P3 评测 | `LINGXI eval` 六份（wiki/lccc × 全拼/小鹤 + hand-200 × 全拼/小鹤），对比现有 `docs/eval/` 基线 | 硬门禁：维基 ≥85%、hand-200 ≥89.35%（全拼）；不得低于现有基线超过 1pp，关键集不劣化 |
| P4 切换（条件） | 仅当 P3 达标：默认词源切万象、`counts/base` 改 LCCC only、许可串与 NOTICE 改、`rime-ice` 降级/移除、policy/docs 同步 | `make all` 干净重跑 + `make check` + 六份 eval 全绿 |
| P5 验收 | 独立 reviewer 复核 diff、许可洁净、产物与门禁 | 通过才报告 DONE |

P3 未达标 → 停止 P4，保留 variant，报告实际数字与差距，由用户定是否接受。

## P3 结果与决策变更（2026-10-21 实测）

`base-wx.lx`（万象词表 + 仅 LCCC 语料，29,967,536 B）六组评测：

| 集合 | 字准确率 | Δ vs 基线 | 整句首选率 | Δ |
| --- | --- | --- | --- | --- |
| wiki-quanpin | 65.21% | **−20.47** | 20.65% | −31.05 |
| wiki-xiaohe | 68.75% | **−18.71** | 18.70% | −31.01 |
| lccc-quanpin | 91.69% | +2.90 | 66.41% | +8.15 |
| lccc-xiaohe | 92.68% | +3.06 | 65.74% | +8.26 |
| hand-200-quanpin | 93.66% | +2.04 | 78.00% | +5.50 |
| hand-200-xiaohe | 93.89% | +2.19 | 78.00% | +5.50 |

归因用对照产物 `base-wx-ctl`（**同一份**万象词表 + wiki+LCCC 语料，`data/experiments/base-wx-ctl.lx`，53,928,528 B，不入库不发布）：

| 效应 | wiki | lccc | hand-200 |
| --- | --- | --- | --- |
| ①→② 纯词表（rime-ice 词表 → 万象词表） | +0.21 / +0.26 | −0.40 / −0.24 | 0.00 / −0.08 |
| ②→③ 纯语料（wiki+LCCC → 仅 LCCC） | **−20.68 / −18.97** | +3.31 / +3.30 | +2.04 / +2.27 |

机制：`counts/base` 的 LM 有 5,319,129 kept pairs / 353,706 覆盖行；仅 LCCC 降到 1,590,368 / 153,430（bigram 表 30%、覆盖行 43%）。维基书面语搭配大量 OOV，回退吃 `backoff_penalty -4`，beam 退化成近 unigram；LCCC 是口语分布，于是正式书面语直接选错字。跳过行数三列完全一致（3464/638/1031/218/0/0），因此不是分母效应。

**结论：`base-wx`（仅 LCCC）在「维基 ≥85%」门禁下结构性不可达**，且词表侧无需改动（±0.4pp 中性）。真正决定成败的是语料，而语料是许可决策的直接代价。

**用户决策（2026-10-21，替代原「只用 LCCC」决策）**：默认 `base.lx` 换成 **万象词表 + wiki+LCCC 语料**（即上表 ② 那套），许可改为 `CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0`。理由：准确率不动（wiki +0.21/+0.26，lccc −0.40/−0.24，hand-200 持平），但彻底移除 rime-ice 的 GPL-3.0 与 `en_dicts` 里混入的 LDC 商业限制数据，且数据层用数据许可而非套 GPL。代价：仍 share-alike，拿不到「全宽松」标签（`base-wx` 变体保留该路径）。

## P4（按新决策修订）

1. `vocab` 配方：`vocab-base.tsv` 改由 `lexicon-wanxiang` 三个清洗文件 + `vocab-basic` + THUOCL 生成，删除 rime-ice 的 `import-rime` 调用；`vocab-rime.tsv` / `RIME` / `V_RIME` / `NOTICE_SRCS_BASE` 里的 `rime-ice` 一并移除。
2. `counts/base` 保持 wiki + LCCC 不变（这是新默认的语料口径）。
3. `comprehensive` 条目：`license` 改 `CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0`，`sources`/`notice` 用 `rime-wanxiang` 替换 `rime-ice`；`base-wx.lx` 变体保留，语料仍仅 LCCC，定位「全宽松许可变体」，其验收口径为 lccc + hand-200。
4. 许可材料：`assets/licenses/rime-ice/` 与 `sources.toml` 的 `[rime-ice]` 删除；`wikipedia` 的 LICENSE 材料保留（改用 CC-BY-SA-3.0 明确标注）。
5. 文档：`licensing-redlines.md`、`dictionary-management.md`、`base-lx-recipe.md`、`assets/licenses/rime-wanxiang/SOURCE.md`（「只用于 `base-wx.lx`」改为「用于 `base.lx` 与 `base-wx.lx`」）、`docs/eval/2026-10-21-*` 不动的说明。
6. 验证：干净重建 `base.lx`（期望 ≈53,928,528 B、wiki 85.89% / lccc 88.38% / hand-200 91.62%），`make check`、`check-nesting`、`check-policy`、六份 eval、`cargo fmt/clippy/test`、pytest 全绿。

**状态：P4 已实施（commit 待定）**——2026-10-22，词源已换万象、`WX_*` 旁路已收敛为 `counts` 里一条 `counts/base-wx`、rime-ice 依赖已删除，重建与验证结果见本轮交付报告。

## 记录的设计假设（本计划自行决定，不阻塞）

- 钉 `v18.1.4`（或更新的稳定 tag）commit，不跟 branch head。
- `base-wx` 的 `--name` 用 `comprehensive-wanxiang`，文件 `base-wx.lx`；切换成功后（P4）再决定是否占用 `base.lx` 文件名。
- 万象 `en/mixed/abbrev/t9_abbrev/cuoyin` 不入库（英文键空间 `.lx` 不支持；cuoyin 是容错表不是词表）。
- `duoyin.dict.yaml` 视调研结论决定是否纳入（若与 `zi.dict.yaml` 重复则排除）。
- `delivery` 暂保持 `download`：全宽松只是解除了法律障碍，是否进安装包是独立的体积/更新策略决策。
