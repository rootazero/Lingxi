# swiftffi 身份说明（2026-10-08 审查条件补记）

- 测量记录中的 `source_tree_sha256=61d0d1ee…d926d330` 是测量当时在未提交树上计算的指纹（`tree_includes_uncommitted=true`），当时的哈希输入清单没有随记录冻结。独立审查用多种算法与输入集都没能复现它，所以**不把它当作可复核的身份**。
- 可复核的身份改为提交 `9e27be4`（git tree `95fa61eaf03287d1cb8b1473046dffb60968e99c`）。测量结束后只做了 `git add`/`commit`，测量代码没有再修改（审查已确认重组记录与原始 stdout 逐字节一致）。
- `source-manifest-9e27be4.json` 列出参与构建的 233 个文件（`apple/`、`core/crates/`、`core/Cargo.{toml,lock}`、runner）及其逐文件 sha256 和字节数，取自 `git show 9e27be4:<path>`，可直接复算。
- 记录与 budget 中的原值保留不改，以免篡改测量数据；后续比较只看环境、fixture、layout 等维度，不比较代码身份（见 runner 的 producer 身份规则）。
