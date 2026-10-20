# 单仓库与发布边界（暂不生效）

> **本文件已从 `CLAUDE.md` 迁出**（2026-10-20 修订）。当前灵犀项目不做商业化与开源发布决策，本文件内容仅作历史与设计意图保留参考；CLAUDE.md 不引用、不链接。

---

## 单仓库与发布边界（迁自 `CLAUDE.md` §3，2026-10-06 修订）

```text
├── Cargo.toml     根 Rust workspace manifest
├── Cargo.lock     根 workspace 锁文件
├── docs/           平台、Rust、方向与仓库治理的 spec、计划、决定、评测与研究文档
└── core/           平台无关 Rust 源码、工具与数据目录
    ├── crates/{engine,ai,format,pinyin,dict,lm,learning,cli}/
    └── tools/
```

- `core/` 是普通受 Git 跟踪的子目录，不含独立 `.git`，不使用 submodule；Cargo workspace manifest 与锁文件位于仓库根，crate 与工具仍落在 `core/`。
- `apple/` 仅预留未来 Swift 宿主边界；没有实际实现前不创建空目录。目录分工不代表公开与私有分工。
- 公开前审核整个 Git 历史、分支、tag、文档、截图、生成物及第三方数据许可；当前也不得提交密钥、token、用户数据或不可公开的运行记录。
- 历史决定和测量记录保留原文及原始身份；过时 Open Core 表述仅解释当时决策，当前治理以本文件和单仓库设计为准。
- 英文名只有拼音 `lingxi` / `Lingxi`（2026-09-21 定案）；不得为项目另起任何英文词作名称或代号，历史代号已从全部文件中删除。

---

**备注**：宪法层（`CLAUDE.md`、`AGENTS.md`、`core/CLAUDE.md`）在决定商业化与开源发布前不会引用本文件；docs 子目录布局仍按此结构维护。
