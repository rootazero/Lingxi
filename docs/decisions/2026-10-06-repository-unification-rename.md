# 单仓库重命名与最终核验（2026-10-06）

以下前三节及「用户新增命名收口」记录此前静态阶段；最终执行结果见末节。

## 历史与边界

主代理已使用真正的无 squash `git subtree add --prefix=core legacy-core feat/voice-rust-kernel` 完成导入。本轮基于已有双父提交 `a4add30341d6bd2478aa1b8a0d918f60e064c676`，不重新导入、合并或改写历史：

- 第一父：`6a912c0b1f263bab1bca40e1fb922eb0a1ef16e7`。
- 第二父：源 `524d912f54a6ff77fa9b7e7ca412c255be7f26aa`，仍是当前 HEAD 的祖先。
- 本轮仅修改目标 worktree，不运行 Cargo、不提交、不 push、不操作远端。
- 源 refs / worktrees / status、父 main / status、Git 本地配置和当前 HEAD / 双父关系均与本轮操作前相同。

上一轮未提交的 read-tree 尝试已由主代理回滚，不是当前历史保留方式；本轮没有待完成的合并，也不需要保留或创建 `MERGE_HEAD`。

## 当前命名与布局

- Cargo workspace 保持 `core/Cargo.toml`，不提升到仓库根。
- `engine`、`ai`、`format`、`pinyin`、`dict`、`lm`、`learning`、`cli` 同时作为短目录名、Cargo package 名和 Rust crate / import 名。
- CLI 产品二进制仍叫 `lingxi`，`lx-build` 保持原名；用户新增的命名收口已将 Python 模块改为 `corpus` / `experiments`（见下节）。
- 未来 C ABI 落在 `core/crates/ffi/`，Swift 宿主落在 `apple/`；均不创建空目录。
- CI 移至根 `.github/workflows/ci.yml`，run 默认在 `core/`。
- 根忽略规则不再整体忽略旧独立仓库路径；target / data / `.lx` 产物与本地 `.migration/` 快照保持忽略。
- 根治理改为当前整体私有、未来整体公开；`core/CLAUDE.md` 自包含 Rust 边界、工程、隐私与资源门禁，不依赖父目录私有文件。

实验工具的 `--repo` 继续指 Rust workspace：当前单仓库使用 `core/`，历史独立检出使用其 Git 根。提交 / 干净校验覆盖整个单仓库，锁文件仍从 workspace 读取；仅适配目录边界，不改评分、拼音、学习或 AI API。

## 静态核对与限制

- 使用 Python `tomllib` 检查所有 manifest、workspace member、path dependency 与 Cargo.lock 本地 package，名称和路径相符，共 9 个 package（含 `lx-build`）。
- 71 个 Python 源文件通过 AST 解析；195 个 Rust 文件与本轮基点比较，仅包含批准的命名 token 替换，没有算法或 API 编辑。
- 首轮 crate 迁移验收时，1142 个历史评测 / 数据报告 / 决定 / 研究 / 既有任务报告保持基点原字节；本次新增命名收口仅对其中的当前文件名、链接与操作入口做精确映射。历史 SHA 索引 JSON 与配置不重写。
- 当前源码、构建入口与当前文档操作入口没有未处理的旧 crate 引用或本机绝对路径。旧名仅保留在原始提交、历史证据、原文记录与迁移映射中；当前 tracked path 中仅根产品文档保留品牌名。
- 根 2026-09-23 方向 spec / plan 仅加迁移提示，正文原始命令保留，不作为当前操作入口重新执行。
- 没有嵌套 `core/.git`、根 Cargo workspace 或空 `apple/`；已核对生成物忽略规则。
- 相对已提交 subtree 的本轮 `git diff --cached --check` 和未暂存 `git diff --check` 均通过；没有新增失效 Markdown 本地链接。变更全部暂存，无未暂存改动或非忽略未跟踪文件。
- 与上一轮整树导入检查不同，本轮不会把未修改的源 TSV 空尾列 / 历史 Markdown 换行计为新增 diff 空白；历史 TSV 和原始 JSON 收据仍不改字节。

本轮尚未运行 Cargo metadata / fmt / test / clippy / iOS check，不能宣称编译或最终验收完成。锁文件只做等价名称替换，后续需遵守资源门禁做 `--locked` 验收。原 README 的 AI API 介绍时效性是导入前既有问题，公共契约以已批准 AI spec 和源码为准，不借本轮重命名重新设计 API。

公开前仍须审核完整历史、所有分支 / tag、敏感信息与第三方许可；源其它未合入分支的保留与旧来源清理由主代理最终验收后处理。本轮不授权远端、来源 worktree 或数据清理。

## 用户新增命名收口（2026-10-06 修订）

- 在同一 HEAD 和 worktree 上使用 17 次 `git mv`，重命名 56 个 tracked path，包括 `core/` 的 spec / plan、两组 Python 模块目录、隐藏 SDD 目录，以及根 `docs/` 下的方向与迁移文件。
- `core/tools/corpus/corpus/`、`core/tools/experiments/experiments/` 是当前模块目录；命令分别采用 `python -m corpus.cli`、`PYTHONPATH=tools/experiments python3 -m experiments`。同步 imports、测试、Makefile、README、pyproject 和 uv.lock。
- 当前 tracked path 中仍含 `lingxi` 的完整清单仅有根 `Lingxi_Architecture_Notes.md`；其作为产品文档保留，根仓库 `Lingxi` 名称同样不改。
- 历史索引 JSON 的原始 argv / SHA、已明确标为历史核对的归档命令和构建收据固定 schema `tool` 标识保持原样。收据标识不是 Python import，不因改模块目录而使旧收据失效。
- 宿主共同资源锁与产品 CLI 不改名；没有创建空 `apple/`、根 Cargo workspace 或新的算法 / API。
- 本次新增收口仍只静态核对并暂存；Cargo、提交、push 和远端操作均未执行。

## 独立收口与最终门禁（2026-10-06 修订）

仅在 `/Volumes/TBU/Workspace/Lingxi-repository-unification` 检查已有 staged / unstaged 差异，不复用旧 agent、旧核验脚本，不重新 subtree 导入、不改写历史、不操作父工作树或远端。

- 恢复 E 批历史索引中六处 `e-batch/old-source/docs/` 原路径；历史索引 JSON 与导入提交保持原字节，不为零旧字符串改写归档证据。
- 保留产品文档名、CLI `lingxi` 二进制名、宿主共同资源锁和收据 schema 标识；Rust 改动限于批准的命名替换及 rustfmt 的 import 排序 / 换行。
- experiments 全量测试暴露直接 unittest discover 缺少模块路径；当前 README 入口补充 `PYTHONPATH=tools/experiments`，重新测试通过。不改历史调用证据。
- `tomllib` 静态核对 9 个 manifest、path dependency、Cargo.lock 本地包通过；Python AST 解析通过；当前 Rust / Python / Cargo / Makefile / CI 入口无旧 crate / 模块路径（归档 `tool` 标识除外）。
- `core/.git` 和根 `Cargo.toml` 均不存在；唯一 Rust workspace 为 `core/Cargo.toml`。本次差异新增的 12 个 Markdown 相对链接均存在。

所有 Cargo 命令串行使用以下共同前缀，每条执行前由 guard 重查 `(free + inactive + speculative) * page_size >= 4 GiB`，本次约 12 GiB，未触发清理或绕过。每条命令有独立全量日志、退出码与超时；日志和限时记录器保存在被忽略的 `.migration/final-validation/`，不提交。

```sh
lockf -k /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo …
```

以下命令均从单仓库根运行（Cargo 行带上述前缀）：

| 命令 | 结果 | 记录 |
|---|---|---|
| `cargo metadata --manifest-path core/Cargo.toml --locked --no-deps` | PASS | 9 个包；workspace root 为目标 worktree 的 `core/`；限时 180s |
| `cargo fmt --manifest-path core/Cargo.toml --all --check` | 首次 FAIL，修复后 PASS | 短名改变 import 排序和换行；执行带 guard 的 `cargo fmt --manifest-path core/Cargo.toml --all` 后复查；各限时 180s |
| `cargo test --manifest-path core/Cargo.toml --workspace` | PASS | 55 个 suite，828 passed、0 failed、1 ignored；限时 900s |
| `cargo clippy --manifest-path core/Cargo.toml --all-targets --all-features -- -D warnings` | PASS | 退出 0；限时 600s |
| `cargo check --manifest-path core/Cargo.toml -p engine --target aarch64-apple-ios` | PASS | target 已安装，退出 0；限时 600s |
| `uv sync --locked --directory core/tools/corpus` | PASS | 使用 Python 3.12.10；跨文件系统不能硬链接时自动复制，无失败；限时 300s |
| `uv run --directory core/tools/corpus pytest -q` | PASS | 13 passed；限时 300s |
| `python3 -m unittest discover -s core/tools/experiments/tests -v` | 首次 FAIL | 8 个导入错误，`ModuleNotFoundError: No module named 'experiments'`；限时 300s |
| `PYTHONPATH=core/tools/experiments python3 -m unittest discover -s core/tools/experiments/tests -v` | PASS | 90 tests，OK；使用 fake executor，不启动 Cargo；限时 300s |

唯一 ignored 项为既有满容量验收 `tables::tests::full_capacity::full_capacity_churn_records_index_and_resident_high_water`，要求 `LINGXI_CAPACITY_INPUT` 及显式 `--ignored --nocapture`；本轮不下载或构造容量数据，不把该项计为通过。未执行额外的全历史扫描、远端清理、公开发布、coverage 或 audit。

最终暂存前后执行 `git diff --check` / `git diff --cached --check`，检查暂存树不含 `.migration/`、`target/`、`data/`、嵌套 `.git` 或错误根 workspace。提交采用 `refactor:`，不署名。双父导入与源历史通过以下只读命令验证：

```sh
git show -s --format='%H %P' a4add30
# a4add30341d6bd2478aa1b8a0d918f60e064c676 6a912c0b1f263bab1bca40e1fb922eb0a1ef16e7 524d912f54a6ff77fa9b7e7ca412c255be7f26aa
git merge-base --is-ancestor 524d912f54a6ff77fa9b7e7ca412c255be7f26aa HEAD
# 退出 0
```
