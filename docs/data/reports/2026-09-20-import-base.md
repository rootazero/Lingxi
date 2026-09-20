# lx-build import report

> 更新记录：`no_code` 列改名展示为 `no_code_dropped`（final-fix-report 的
> docs 修正，字段含义不变——数的是因没给字表而丢弃的无注音行）；此前这里
> 有一条「样例段已按许可规则省略」的说明，现在 `import-rime` 的掉行样例
> 从不进入 `--report`（改由独立的 `--samples` 文件承载，gitignored，见
> `docs/data/base-lx-recipe.md`），所以这份报告本身就是完整、可直接提交
> 的输出，不再需要脱敏这一步。`make vocab` 已重新跑过一遍，数字与
> 2026-09-20 原始构建逐项一致，确认这次改动只是展示层，没有动
> `import-rime` 的统计逻辑。

| file | rows | kept | no_code_dropped | unmappable | too_long | duplicates | inferred | ambiguous | unknown_char |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 8105 | 8757 | 8757 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| base | 542897 | 537857 | 0 | 0 | 5040 | 0 | 0 | 0 | 0 |
| ext | 339179 | 338228 | 0 | 0 | 951 | 0 | 0 | 0 | 0 |
| tencent | 981032 | 992995 | 0 | 0 | 180 | 0 | 980909 | 11328 | 0 |
| others | 359 | 301 | 0 | 0 | 0 | 59 | 213 | 1 | 0 |
| **total** | 1872224 | 1878138 | 0 | 0 | 6171 | 59 | 981122 | 11329 | 0 |
