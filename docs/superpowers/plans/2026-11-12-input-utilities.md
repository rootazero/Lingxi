# 输入工具与翻译 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. 用户已经指定“双线并行、主 agent 同时验证和集成”；保留该方式，不重新询问执行模式。

**Goal:** 在隔离分支交付完整 macOS 输入工具、翻译与可选自动空格，保持传统输入和旧 iOS ABI 可用。

**Architecture:** Rust 拥有候选、纯工具规则、工具/草稿状态及 AI 调度有效性；Swift 拥有系统输入、面板、网络、时钟、剪贴板和模型进程。沿现有接缝扩展，不重写整个会话框架。三个子计划分别验收，最后统一构建与审查。

**Tech Stack:** Rust edition 2024 / rust-version 1.99.1、现有 workspace crates、cbindgen、Swift tools 6.4 / Swift 6、macOS 26+、Python corpus tooling、固定 llama.cpp 与官方 HY-MT GGUF。

**Spec:** `docs/superpowers/specs/2026-11-12-input-utilities-design.md`，用户已确认，设计提交 `8b3e96e784d94853128da9f66c01db99cdbe6e48`。

## Global Constraints

- 所有产品修改在 `/Volumes/TBU/Workspace/Lingxi/.worktrees/input-utilities` 的 `input-utilities` 分支及其隔离辅线；基点 `246802dd5953390193b4550751b0b0e20d70b181`。不合 main、不推送、不安装替换现有输入法、不删除工作树。
- Rust 单线程；无网络、系统时钟、线程、timer 或 Tokio。Swift 异步执行，Rust 使用宿主注入的 `now_ms`。保留 `Learner`、`SentenceScorer` 和原始 L1 快照。
- 旧 HostConfig v5 的 112 bytes、既有按键和枚举值不改；新增 ABI 版本和函数，头文件只由 cbindgen 生成。iOS 本轮无新 UI、无格式化入口、无 helper 依赖。
- 凭据只使用 config.json 的现有 `cloudApiKey`；不引入 Keychain。云端翻译的自定义端点许可不放宽 L2/L3/L4。
- 历史默认关闭、最多 20 条、单条最多 64KiB UTF-8、只在内存；常用语最多 1000 条、每条正文最多 16K Unicode scalar。两个自动空格开关默认 false。
- 每次 Cargo 子进程必须持有 `/tmp/lingxi-cargo.lock`、`/tmp/lingxi-cargo-build.lock`，在锁内实测 `(free+inactive+speculative)*page_size >= 4GiB`；不足就停止并等待/报告，禁止 purge/sudo/删文件。Task 0 修正现有守卫后才运行 Cargo。
- 正式词库只读使用 `core/data/out/base.lx`、`domain.lx`；不改用户配置/学习数据。Unicode 数据从官方来源再生，不复制参考项目代码或数据。
- 使用真实实现测试；写测试前读取匹配的仓库/已安装测试技能。每项先验证失败，再实现、验证和提交。测试入口见本文；不运行另一仓库的 bun 命令。

## Review Focus

1. 分段输入、鼠标移动后继续英文输入：只对有目标和 caret 证明的邻接边界加空格；A3 的跨提交和 proof 失效测试负责。
2. 午夜/时区切换与候选导航同时发生：提交屏幕上冻结的时间文本；A2 的 token 冻结测试负责。
3. 持续编辑、改端点、旧取消回调穿插：绝不恢复旧译文或覆盖新状态；C1/C2 的乱序时序测试负责。
4. 开启历史后进入密码框再返回：安全期不采集、不补录，关闭清空；B1 的 secure transition 测试负责。
5. helper 加载/解码崩溃和下载中断：L1 继续工作，不上云兜底，不把损坏模型标记为已安装；C3 的真实进程及 artifact 测试负责。

## 子计划与执行顺序

| ID | 独立交付 | 计划 | 前置 |
| --- | --- | --- | --- |
| 0 | 无 purge 的共享构建门禁 | 本文 Task 0 | 无 |
| A1 | 第三槽 Emoji + 可检索官方资源 | [A：确定性内核](2026-11-12-input-utilities-core.md) | 0 |
| A2 | 工具 ABI、日期、计算器和数字 | 同 A | A1 的搜索接口 |
| A3 | 带来源提交与双开关空格 | 同 A | A2 的 CommitPlan |
| B1 | opt-in 内存剪贴板 | [B：工具面板与数据](2026-11-12-input-utilities-tools.md) | 0；集成依赖 A2/A3 |
| B2 | 版本化常用语 CRUD | 同 B | 0；集成依赖 A2/A3 |
| B3 | 统一工具面板、热键和设置 | 同 B | A1/A2/A3、B1/B2 |
| C1 | 翻译草稿、Scheduler 与 ABI | [C：翻译与离线模型](2026-11-12-input-utilities-translation.md) | A2/A3 |
| C2 | 云端翻译、模式和设置端到端 | 同 C | C1 |
| C3 | 可下载、真实运行的 HY-MT helper | 同 C | C2 的 Provider 接口 |
| 10 | 分支审查、构建和交付证据 | 本文 Task 10 | 全部 |

### 两线所有权

- 主线由当前 agent 在 `input-utilities` 维护 Rust/FFI、生成头、输入分派与提交接缝、集成和验证。
- 辅线执行时从已冻结的契约提交建立独立工作树 `/Volumes/TBU/Workspace/Lingxi/.worktrees/utilities-host`，分支 `utilities-host`。先 B1/B2 的独立数据模块；之后 B3 的新面板文件或 C3 的 helper/原生桥。只保留一个活跃辅线作者。
- 主线持有 `Package.swift`、`InputController.swift`、配置 schema、构建脚本的最终写入权；辅线只改任务列明的新文件和独立测试；B2 的 Rust 全目录检索由主线实现。主线负责 A2/A3 之后 C1 的扩展和最终 ABI 再生；辅线提供需要集成的公开接口。不要在同一 cwd 并发写文件，不通过互相覆盖工作目录来交接。
- 契约未冻结时不并行猜接口；每个检查点审阅辅线提交后整合到功能分支。整合后两线再基于该提交继续；不触碰 main。辅线遇到共享文件需求向主线报告。
- 架构难点/原生 helper 使用可用的 `88api/claude-opus-5-5`；契约、实现和审查优先 `88api/gpt-6.1-sol`。先用 Jev 做任务类型路由，不把模型分类当验证结果。所有 specialist 使用 Pi 子 agent；主线在其运行时做实际开发/验证。

## 文件与契约总图

- `engine/src/utilities/`：纯日期、decimal 算式、工具 snapshot/token、翻译草稿；不存平台剪贴板历史。
- `engine/src/commit_format.rs`：纯空格规则；`engine/src/emoji_search.rs`：有限检索。保留现有候选证据与唯一排序入口。
- `ffi/src/utilities*.rs`：JSON 边界解码成强类型值、同一 `LxHostInner` 下的版本化入口、借用帧与 token 生命周期。
- `ai/src/translation.rs`、现有 Scheduler/Runtime：专用输入/输出/请求证明；不借用 L2 拼音候选类型。
- macOS `RustHostBridge/Utilities.swift`、`InputController` 的 utility/translation/commit 文件：FFI DTO、薄渲染/事件桥、一次实际插入；新 UI 不维护第二套可提交状态。
- `ClipboardHistoryService`/`ClipboardHistoryStore` 在 macOS InputController；纯 Foundation `CustomPhraseStore` 在 HostSupport，不向导出的 HostSupport SDK 引入 AppKit 或模型库。
- `AIProvider`/`CloudAI` 的翻译 Provider；macOS 新 executable `LingxiTranslationHelper` 和 `HYMTBridge` native target。模型不打进 app；helper 必须由装包脚本复制并先签名。

## Task 0：修正并统一 Apple Cargo 守卫

**Files:** Create `apple/Scripts/cargo-guarded.sh`, `apple/Scripts/cargo-memory-guard.sh`; Modify `apple/ios/Scripts/cargo-guarded.sh`, `apple/ios/Scripts/cargo-memory-guard.sh`, `apple/ios/Tests/Tooling/test_cargo_guard.py`, `apple/macos/Scripts/release-gates.sh`, `apple/macos/Scripts/build-input-method.sh`, `apple/macos/Scripts/README.md`, `core/CLAUDE.md` 的本地 Cargo 规则、approved design §12.

**Interfaces:** `apple/Scripts/cargo-guarded.sh COMMAND [ARG...]` 按上述顺序取得双锁，调用相邻 memory guard，再原样传播退出码。低内存或 vm_stat 无法解析时不启动 COMMAND。iOS 原路径转发到共享 Apple 守卫；macOS receipt 继续记录实际 wrapper/guard 的 SHA256，不弱化 provenance 校验。

- [ ] **Step 1:** 在现有 `test_cargo_guard.py` 把“purge 后重查”的旧行为替换为 `test_low_memory_never_purges_or_runs_command`、`test_exact_four_gib_formula_and_command_status`、`test_malformed_memory_fails_closed`、`test_both_locks_held_in_command_and_memory_check`。用该测试现有的子进程/PATH fixture 驱动真实脚本，断言低内存时 sentinel、purge、sudo 均未运行，4GiB 恰好可运行且传播子进程退出码。低内存用例至少包含以下断言（result 来自现有 run_gate fixture）：

```python
self.assertNotEqual(result.returncode, 0)
self.assertNotIn("COMMAND_RAN", result.stdout)
self.assertFalse(self.events.exists())
```
- [ ] **Step 2:** `python3 -I -m unittest discover -s apple/ios/Tests/Tooling -p 'test_cargo_guard.py'`，预期旧实现因尝试 purge 失败；保存失败证据。此步骤不启动 Cargo。
- [ ] **Step 3:** 把现有双锁逻辑归入 `apple/Scripts`，删除低内存清理分支；随后把 test fixture 的 SCRIPTS 改为新共享目录，继续只在测试副本中重定位锁路径，另验旧 iOS 入口转发。更新 iOS 转发、macOS fixed wrapper 路径与说明，保留 release receipt 的 hash/命令/工作目录字段。同步 `core/CLAUDE.md` 的旧 purge 许可与设计 §12 的守卫路径；用户最新确认的无清理规则优先。不修改共享 `/tmp` 脚本。
- [ ] **Step 4:** 重跑 Step 2 和全部 iOS tooling unittest；预期 PASS。静态确认新 guard 没有 purge/sudo 调用，锁顺序未变。记录真实 vm_stat 及脚本 SHA256。
- [ ] **Step 5:** `git add` 上述精确文件，`git commit -m "fix(build): enforce non-destructive cargo memory guard"`。

## 实际验证命令

以下均为待执行命令，不能从此清单推断已经通过。`ROOT` 是当前隔离工作树；所有 Cargo 都走 `cg`，包括 fmt、cbindgen 间接 metadata 和构建脚本中的 Cargo。运行前核查调用链；不可套两层 flock 导致自锁。

```bash
ROOT=$(pwd)
export CARGO_TARGET_DIR="$ROOT/core/target"
cg() { (cd "$ROOT/core" && ../apple/Scripts/cargo-guarded.sh "$@"); }
cg cargo test -p engine --test utilities
cg cargo test -p ffi --test utilities_abi
cg cargo test -p ai --test translation_runtime
cg cargo test --workspace
cg cargo fmt --all -- --check
cg cargo clippy --workspace --all-targets --all-features -- -D warnings
(cd "$ROOT" && apple/Scripts/cargo-guarded.sh cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h)
(cd "$ROOT" && apple/Scripts/cargo-guarded.sh cbindgen --config core/crates/ffi/cbindgen-ai.toml --crate ffi --output core/crates/ffi/include/lingxi_track_b_ai.h)
cg cargo build -p ffi --release --locked --offline
swift test --package-path apple/shared
swift test --package-path apple/macos
(cd core/tools/corpus && python3 -m pytest tests/test_lexicon_emoji.py)
python3 -I -m unittest discover -s apple/ios/Tests/Tooling -p 'test_*.py'
bash apple/ios/Scripts/prepare-ios-ffi-tests.sh
swift test --package-path apple/ios --enable-code-coverage
swift build --package-path apple/macos -c release --product LingxiHost
bash apple/macos/Scripts/build-translation-runtime.sh
bash apple/macos/Scripts/build-input-method.sh
```

工作树当前没有 `libffi.a`、SwiftPM ORT artifacts 或 iOS FFI fixtures；先由守卫构建真实 ffi archive、走已有 fixture 脚本，并解析 Package.swift 的现有依赖。`LINGXI_FFI_ARCHIVE` 只能指向已验证、当前源构建的绝对 archive；不借旧 archive 假通过。网络资源无法取得时保存具体阻塞，不声称 Swift/HY-MT 已验。

## Task 10：整合、清理、完整验证和交付

**Files:** Modify affected tests/docs and `apple/macos/Scripts/{build-input-method.sh,verify-navigation-bundle.sh}` as required by C3; evidence only under `.superpowers/sdd/2026-11-12-input-utilities/`.

**Interfaces:** 消费所有子计划的公开接口和任务提交；输出已审查的功能分支、签名 app 构建产物、与最终 HEAD 绑定的验证清单。此任务不改变产品契约。

- [ ] **Step 1:** 阅读最终 diff，运行本文完整 Rust/Swift/资源/tooling 命令，确认头文件再生无未提交差异；失败先修复再继续。测试统计区分 passed/failed/ignored/环境跳过，不重复刷已通过检查。
- [ ] **Step 2:** 运行真实 HY-MT 双向用例、取消和进程崩溃测试；检查 app 内 helper/资源/架构/签名清单以及主进程不持有模型权重。不得以 IPC fixture 冒充模型测试。
- [ ] **Step 3:** 取得真实已安装 simulator UDID 后，按现有 `build-ios.sh --simulator --destination UDID` 产生当前 build receipt，再执行 `run-ios-gates.sh --simulator --current-receipt RECEIPT --destination UDID`；若无可运行设备则明确区分 SDK 编译与 simulator 未验，不伪造 receipt。
- [ ] **Step 4:** 清理被替代的 Emoji 邻接插入/测试、重复提交格式化和模式分派；旧 Emoji spec 加取代指针。保留仍有调用者的个人表达、L4、ASCII 结构。同步 CLAUDE.md/AGENTS.md 的窄例外；`git diff --check` 无错误。
- [ ] **Step 5:** 新鲜 Pi reviewer 独立审查整分支，对照设计检查学习隔离、目标/版本证明、FFI 内存和实际插入；修复重要问题并重跑对应测试。自动化不能证明的原生 IMK 试打/性能，逐项标注。未经授权不为试打安装替换输入法。
- [ ] **Step 6:** 保存最终 HEAD、设计/计划/资源/构建产物与日志 SHA256、精确命令/退出码、测试计数、跳过项。性能若测，只报实测 P50/P95/P99；不得宣称未测的 P95 达标。提交剩余受审改动 `test: verify input utilities integration`，检查主工作区未被改动。

## 自审覆盖表

| 设计章节 | 落实位置 |
| --- | --- |
| §1–5 意图/决定/边界 | 本文全局约束、所有权、A2/C1 ABI |
| §6 Emoji/搜索/资源 | A1、B3 |
| §7 输入、Scheduler、Provider、HY-MT | C1/C2/C3 |
| §8 日期/算式/数字 | A2 |
| §9 工具、常用语、历史 | B1/B2/B3 |
| §10 空格与实际提交 | A3、B3/C2 接入 |
| §11 配置迁移/失效/清理 | 各功能任务、Task 10 |
| §12 自动化/构建/资源/兼容 | 各任务 RED/GREEN、本文命令、Task 10 |
| §13 非目标 | 本文全局约束与最终未验清单 |

计划审阅通过后按既定双线方式执行。计划中的新符号为拟定接口，文中标为“现有”的路径/签名已从源码核实；任何实现调整须同步消费者和相应测试，不能留下两个命名不同的同义接口。
