# rime-ice

- 上游：https://github.com/iDvel/rime-ice
- 钉死版本：commit `158d8a218b974383336d4e2e7c919affc570d410`
- 许可：GPL-3.0-only（依据：`tools/corpus/sources.toml` 记录的仓库许可声明）
- 取用范围：`cn_dicts/{8105,base,ext,tencent}.dict.yaml` 与 `others.dict.yaml` 的
  「叠字」段，经 `lx-build import-rime` 在**运行时**读取生成 `vocab-base.tsv`，只用于
  `base.lx` 的词表与读音；`base.lx` 以 GPL-3.0-only 分发。
- 说明：
  - 本目录除仓库名称、URL、commit 与许可 id 外不包含任何取自 rime-ice 的词条、注释或
    权重；`LICENSE` 是从上面钉死的 commit 下载 rime-ice 仓库后，原样复制的
    `data/raw/rime-ice/LICENSE`（GPL-3.0 全文）。
  - rime-ice 上游文档记录其部分词库源自「华宇野风系统词库」，原始来源不清晰
    （见 spec §13），这是已知的来源风险，不在此修复。
  - `base.lx` 不随 App 打包，只在宿主应用首次启动时下载（spec 约束）。
