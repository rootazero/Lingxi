# 中英文混输主线集成与验证记录 — 2026-10-27

## 范围与结论

用户要求将开发 worktree 合并到 `main`、删除开发分支和 worktree，在主线完成全面测试、修复编译测试阻塞、测量 UI 延迟，最后构建安装。

`mixed-input` 已快进合并到 `main`，原开发分支和 worktree 已删除。核心实施提交为 `aa60ed5`、`76a9d04`、`bda4dfa`。主线的全量格式、严格 Clippy、Rust、Swift、Python 与安装事务测试均通过。UI 延迟测量已完成，但**按键处理 P95 尚未达到 5 ms 基线**，不将整个性能验收标为通过。

本地完整日志位于 `.superpowers/sdd/2026-10-27-main-integration/`，不提交构建输出、用户配置、学习文件或截图二进制。安装必须从干净提交执行下述正式脚本，最终来源以安装 bundle 中的 `navigation-build.json` 和本地构建日志为准。

## 修复内容

- 按全仓库 `rustfmt` 统一先前阻塞格式门禁的文件，包括既有测试与 AI/FFI 接线，不改变其行为。
- 合并 `append_sentence_candidate` 的嵌套条件；对共享验证边界保留现有参数契约，局部解释 `too_many_arguments`；共享测试模块的 `wire::*` 只在各测试二进制使用不同子集处局部允许 `unused_imports`。全量严格 Clippy 通过，不依赖命令行全局 allow。
- 为 `RustFFIBackend` 增加可选的显式英文资源路径，默认仍从 app bundle 读取，以便包外测量使用与安装相同的真实资源。
- 新增 opt-in 的 `MixedInputUILatencyTests`：真实 `NSEvent` → `InputController.handle` → `RustHostBridge` / `RustFFIBackend` → 候选布局与 `NSPanel` 绘制。使用隔离配置、空学习目录、暂停学习，不附加 AI provider。

## 主线自动验证

所有 Cargo 命令经过 `/tmp/lingxi-cargo-dual-wrap.sh` 的双锁与内存门禁，顺序执行。

| 检查 | 实际结果 | 日志 |
| --- | --- | --- |
| `cargo fmt --all --check` | 通过 | `fmt-main.log` |
| `cargo clippy --all-targets --all-features -- -D warnings` | 通过 | `clippy-main.log` |
| `cargo test --workspace` | 1,747 passed，0 failed，3 ignored | `test-main.log` |
| `cargo llvm-cov --workspace --fail-under-lines 80` | 通过，行覆盖率 93.25%；LLVM 报告 129 functions have mismatched data，保留原日志，不将其描述为无警告 | `coverage-main.log` |
| `cargo check -p engine --target aarch64-apple-ios` | 通过 | `ios-main.log` |
| guarded `cargo build -p ffi --release --locked --offline --target-dir core/target` | 通过，后续 Swift 显式链接该 archive | `release-ffi-main.log` |
| `LINGXI_FFI_ARCHIVE=…/core/target/release/libffi.a swift test -c release --package-path apple/macos` | 15 个测试 bundle，1,436 项，0 failures，13 项条件跳过；含本次默认跳过的 opt-in UI 测量 | `swift-main.log` |
| `uv run --directory core/tools/corpus pytest -q` | 96 passed | `python-main.log` |
| 构建／安装脚本 `bash -n` | 通过 | 执行记录 |
| `bash apple/macos/Scripts/test-build-install-gates.sh` | 15 passed，使用隔离安装根 | `install-gates-main.log` |
| 显式启用 `MixedInputUILatencyTests` | 1 test，0 failures，257.562 s；排序与面板显示断言通过 | `ui-latency.log` |
| `cargo audit --no-fetch --no-yanked` | 通过：1,380 条已加载公告、90 个依赖未发现公告漏洞 | `audit-offline-main.log` |
| 完整 `cargo audit` | 未通过：registry yanked 查询超时，`couldn't check if the package is yanked`；不能称完整依赖审计通过 | `audit-main.log` |

Swift 全量编译仍有既有测试代码的 actor isolation warnings；它们未阻塞当前工具链编译与测试。本次未将无关的测试并发模型重写混入混输排序修复。

## UI 测量方法与边界

- 环境：Apple M3 Max，36 GiB 内存，macOS 27.0.1（26A434），release Swift 与 release Rust archive。
- 资源：正式打包的 `core/data/out/seed.lx` 与 `core/data/out/english-words.tsv`；每页 8 项，横排宽度 420，全拼／小鹤双拼 × 横排／竖排 × 7 组输入，共 28 组。
- 每组先预热 25 次组合输入，再采样 250 次；共 7,000 次计入统计的组合输入、30,500 次按键。逐键无 sleep，用 Escape 重置组合，学习暂停且不写用户配置。
- `handler_ms` 从调用 `InputController.handle` 前计时，到该函数返回，包含其同步候选布局／显示工作。
- `appkit_draw_submit_ms` 继续计时到实际候选窗口 `displayIfNeeded()` 及 `CATransaction.flush()` 返回；`first_candidate_draw_submit_ms` 只取每次组合首次非空候选，`terminal_draw_submit_ms` 只取完整单词最后一键。
- 统计使用 nearest-rank：排序后取 `ceil(n × p) - 1`。JSON 保留每组样本数及 P50/P95/P99。下面是**各组相应分位数的最大值**，不是合并所有样本后的全局分位数，也不是均值。
- 测量覆盖真实控制器、FFI、布局、AppKit 绘制和提交，不包含系统事件分发、外部 IMK IPC 或物理屏幕扫描显示；客户端为无 I/O 的 `IMKTextInput`，因此不是任意目标 app 的系统级端到端延迟验收。
- 本轮中曾短时附加 2 秒 `sample` 以定位调用栈，数字包含该诊断活动的潜在扰动；测得同步路径包含 CoreText 尺寸计算与候选导航。没有以此扩展为未经验证的布局重构。

| 指标（ms） | P50 最大值 | P95 最大值 | P99 最大值 |
| --- | ---: | ---: | ---: |
| 按键处理函数返回 | 3.953 | 9.283 | 11.141 |
| 按键至 AppKit 绘制提交 | 8.145 | 14.353 | 15.818 |
| 组合首次候选绘制提交 | 11.407 | 14.560 | 20.115 |
| 完整单词最后一键绘制提交 | 12.018 | 15.483 | 16.304 |

按布局与方案分别取组内最差 P95：

| 方案／布局 | 按键处理（ms） | 首次候选绘制提交（ms） |
| --- | ---: | ---: |
| 全拼／横排 | 8.479 | 12.185 |
| 全拼／竖排 | 6.262 | 5.580 |
| 小鹤／横排 | 9.239 | 14.560 |
| 小鹤／竖排 | 9.283 | 14.043 |

首次候选的 AppKit 绘制提交测量值低于 20 ms；这不证明物理可见时间达标。按键处理的 5 ms 目标未达标，需另行针对同步显示路径优化后复测。

真实资源回放首项：`app` → `app`、`net` → `net`、`application` → `application`、`wall` → `Wall`，其中大小写沿用英文资源。全拼 `can` → “餐”、`an` → “安”、`nihao` → “你好”；小鹤 `can` → `can`、`an` → “安”、`nihc` → “你好”。四个英文词缺少明确中文时排首位；明确中文词条存在时仍然优先。横竖布局各保存一份真实候选视图像素快照，共 28 张。

资源 SHA-256：

- `seed.lx`: `1ebb768e5e0a74b69c005c3122c2ea5b1cad2f86e174f67d627c5a5d5c4e9910`
- `english-words.tsv`: `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540`

首轮调试探针用了非生产的 45 项页大小，并有资源显示大小写／小鹤编码的错误断言，已修正后重跑。首轮日志与数据保留于 `stress45/`，不纳入上述结果。

复现 UI 测量：

```sh
LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a" \
LINGXI_UI_PERF=1 \
LINGXI_UI_PERF_DICT="$PWD/core/data/out/seed.lx" \
LINGXI_UI_PERF_ENGLISH="$PWD/core/data/out/english-words.tsv" \
LINGXI_UI_PERF_REPORT="$PWD/.superpowers/sdd/2026-10-27-main-integration/ui-latency.json" \
LINGXI_UI_PERF_SAMPLES=250 \
swift test -c release --package-path apple/macos --filter MixedInputUILatencyTests
```

报告父目录须预先存在。一般 `swift test` 会跳过该重型测量；没有图形会话时会明确 skip，不伪造 UI 测量通过。

## 构建安装与剩余边界

正式构建安装命令：

```sh
bash apple/macos/Scripts/build-input-method.sh --install
```

脚本从干净提交重建 Rust archive 并强制 Swift 重链接，校验全部 ABI 符号、资源与图标、commit/tree/producer manifest，进行 ad-hoc 签名，并在安装的 pre-swap／post-swap 两侧核对；失败按原事务回滚。安装位置是 `~/Library/Input Methods/Lingxi.app`。不使用 `--allow-dirty`、`--no-sign` 或未知来源的二进制绕过门禁。

本次不推送远端，不清理或迁移历史英语学习记录，不改用户 AI 凭据或输入设置。外部 IMK 客户端的交互回放、物理显示延迟、5 ms 按键基线及联网 yanked 查询仍是独立的剩余验证／优化项。
