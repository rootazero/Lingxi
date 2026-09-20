# lingxi-core

灵犀中文输入法的核心引擎，平台无关的 Rust workspace。设计见 `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`，计划见 `docs/superpowers/plans/`（计划 1–3 已实施）。

## 硬约束
- 引擎 crate（lingxi-format / pinyin / dict / lm / engine / learning）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进引擎；rayon 只准在 tools/。
- unsafe 只允许在 lingxi-format，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 unwrap/expect（clippy deny）。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；按键处理永不 panic、永不返回错误。
- 覆盖率 ≥ 80%。
- 不引入 GPL 代码；GPL 数据只能经 lx-build 导入器进入可下载的 base.lx。
- 测试固定件、样例、注释不得复制 rime-ice 内容；GPL 数据只经 `lx-build import-rime` 运行时读取。

## 常用命令
```bash
cargo test --workspace
cargo clippy --all-targets -- -D warnings
cargo fmt --all
cargo llvm-cov --workspace --fail-under-lines 80
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
cargo run --release -p lingxi-cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
make eval            # 六份基线报告到 docs/eval/
make hand-keys       # 重生成 hand-200 的按键列
cargo check -p lingxi-engine --target aarch64-apple-ios
make all LIMIT=3000
uv run --directory tools/corpus pytest -q
```

## 提交
`<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci。不加署名行。交流用中文，标识符用英文。
