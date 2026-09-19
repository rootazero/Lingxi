# lingxi-core

灵犀（Resonance）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼到候选词。

- 设计：`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`
- 计划：`docs/superpowers/plans/`

```bash
cargo test --workspace
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
```

许可：MIT OR Apache-2.0。
