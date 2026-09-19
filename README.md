# lingxi-core

灵犀（Resonance）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼到候选词。

- 设计：`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`
- 计划：`docs/superpowers/plans/`

```bash
cargo test --workspace
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
```

许可：MIT OR Apache-2.0。

## 开发门禁

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
```

计划 1 交付：`.lx` 容器、全拼与小鹤双拼音节层、mmap 词库查询、前缀候选引擎、`lingxi query` / `lingxi pack`。整句转换、学习与数据生产见后续计划。
