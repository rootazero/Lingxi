# LCCC (Large-scale Cleaned Chinese Conversation)

- 上游：数据集分发在 Hugging Face `silver/lccc`（与 `thu-coai/lccc` 镜像一致）；原始
  代码/发布仓库是 https://github.com/thu-coai/CDial-GPT
- 钉死版本：HF revision `5bd582fa28cd7143f2f9c852e08e23089d677c44`
  （`silver/lccc`，文件 `lccc_base_{train,valid,test}.jsonl.gz`，见
  `tools/corpus/sources.toml`）
- 许可：MIT（依据：HF 数据集卡 `license:` 字段。2026-09-20 核验
  `https://huggingface.co/datasets/silver/lccc/resolve/5bd582fa28cd7143f2f9c852e08e23089d677c44/README.md`
  的 frontmatter，内容为 `license:` → `- mit`）
- 取用范围：只进入统计计数（`lx-build count`，`seed.lx` 与 `base.lx` 的 bigram/unigram
  语言模型统计），不作为词表来源，原句不进入产物。
- 说明：
  - `silver/lccc` 这个 HF 数据集仓库在钉死 revision 下**没有**独立的 `LICENSE` 文件
    ——已尝试
    `https://huggingface.co/datasets/silver/lccc/resolve/5bd582fa28cd7143f2f9c852e08e23089d677c44/LICENSE`，
    返回 404。许可判定以上面的数据集卡 `license:` 字段为准。
  - 本目录的 `LICENSE` 文件取自上游代码仓库 `thu-coai/CDial-GPT` 的 GitHub `master`
    分支（2026-09-20 从
    `https://raw.githubusercontent.com/thu-coai/CDial-GPT/master/LICENSE` 取得，内容为
    MIT，`Copyright (c) 2020 lemon234071`）。**注意**：这是 `master` 分支 HEAD 上的文件，
    不是与 HF 数据集钉死 revision 一一对应的快照，只作为 MIT 许可的佐证材料，不是权威
    依据——权威依据是上面的 HF 数据集卡字段。

## 2026-12-29 修订 · 新增用途全部拒绝

上文记录既有统计配方。固定版本的 [HF 数据集卡](https://huggingface.co/datasets/silver/lccc/blob/5bd582fa28cd7143f2f9c852e08e23089d677c44/README.md)
在元数据标记 MIT，正文许可段未补全。[原始项目中文免责声明](https://github.com/thu-coai/CDial-GPT#免责声明)
明确将 LCCC **数据集和预训练对话模型**限于科研。仓库代码许可无法解决数据集条款冲突。

`[lccc.accuracy]` 分别拒绝新增词表发现、本地模型训练、权重分发。只用固定版本
`valid` 和 `test` 作排重，不读取 `train`，不提供 LCCC 短语、训练文件或权重。旧混合文本
含验证和测试内容，也不能用作独立评测。旧统计配方仍有许可风险，须另行裁决。
