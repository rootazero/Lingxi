# 灵犀（Lingxi）

意图感知输入系统：L1 确定性输入引擎始终离线可用，AI 只编排输入引擎；Swift 掌握平台，Rust 掌握语言引擎与编排状态机。

## 许可

灵犀自己编写的代码与文档以 [MIT 许可](LICENSE) 公开。词库、辅助码表、语料统计、模型和其他第三方内容**不**适用 MIT，各自保留原许可：

- 词库与词表来源：[`core/assets/licenses/`](core/assets/licenses/)，每个来源附许可全文和取用说明。发布的词库附件同时带对应的 `NOTICE` 文件。
- macOS 本地模型与运行库：[`apple/macos/Resources/LocalContextModel/`](apple/macos/Resources/LocalContextModel/) 和 [`apple/macos/Runtime/`](apple/macos/Runtime/)。

默认基础词库含中文维基百科语料的统计结果，再分发时须遵守其 NOTICE 中的 CC BY-SA 与 GFDL 条款。

## 布局

- `Cargo.toml`、`Cargo.lock`：仓库根目录的 Rust workspace manifest 与锁文件；`core/` 保留 crates、工具和相对路径数据。
- `core/crates/{engine,ai,format,pinyin,dict,lm,learning,cli}/`：短名 Cargo package / Rust crate；CLI 二进制仍叫 `lingxi`。
- `core/crates/ffi/`：平台宿主共用的 Rust C ABI 边界。
- `core/tools/`、`core/assets/`：离线工具、受许可约束的数据样例。Rust 文档位于 `docs/`。
- `docs/`：平台、仓库治理、决定与研究文档。
- `apple/`：macOS 与 iOS 宿主、Apple 共享模块及构建脚本。

词源、客户端加载、输入候选与验收入口见[功能定位](docs/reference/FEATURE_LOCATOR.md)。

## NSH cross-platform UI status

The NSH cross-platform boundary is documented in [the platform architecture map](docs/architecture/platform-boundary.md) and [the approved UI boundary design](docs/superpowers/specs/2026-11-13-nsh-cross-platform-ui-design.md). The shared desktop surface is the TSX workbench in `nsh/desktop`; its stable `DesktopHost` contract is the boundary between that UI and a platform host. The Rust engine, FFI semantics, and official dictionaries remain shared under `core/`.

| Target | Current status | Native evidence and next gate |
| --- | --- | --- |
| Windows desktop | Implemented and tested | `nsh check`, `nsh test`, Windows Rust tests, release packaging, real input, settings, resize, theme, and resource-failure evidence are recorded in the [cross-platform validation report](docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md). The real-screen first-candidate P95 is 33.9529 ms, above the 20 ms target; installer creation, installation under another user, and signing remain incomplete. |
| Linux desktop | Design-defined; native implementation and acceptance blocked | Shares the desktop TSX contract in the approved design. No runnable Linux target, runner, or display backend is available in the recorded environment, so no Linux host or support claim is made. |
| Android IME | Design-defined; native implementation and acceptance blocked | Uses an independent Kotlin `InputMethodService` and `InputConnection` boundary. Android SDK/NDK/JDK/Gradle, emulator, and device evidence are unavailable, so no Android project or support claim is made. |

Platform hosts own lifecycle, configuration paths, resource resolution, learning data, and native input integration. The only complete resource source is `core/data/out/base.lx` plus `core/data/out/domain.lx`; generated/staged dictionaries and packaged artifacts stay out of version control. Unsupported or unverified targets stop at their documented validation gate.


Rust 规则与命令见 [core/CLAUDE.md](core/CLAUDE.md)，子系统说明见 [core/README.md](core/README.md)。常规 Cargo 命令从仓库根运行；路径依赖 `core/` 内数据的命令可先 `cd core`。每条本地 Cargo 命令（含 fmt）遵守共同排他锁与 4 GiB 内存门槛，检查方式及清缓存规则见 Rust 工程规则。

CI 位于根 `.github/workflows/ci.yml`，命令从仓库根运行。`core/target/`、`core/data/` 与 `.lx` 产物不入库；旧 linked worktree 与外部真实数据不复制进来。

当前治理以 [CLAUDE.md](CLAUDE.md) 和 [单仓库设计](docs/superpowers/specs/2026-10-06-monorepo-unification-design.md) 为准。历史命名与测量记录保留原始身份；本轮重命名与历史核对见 [迁移台账](docs/decisions/2026-10-06-repository-unification-rename.md)。
