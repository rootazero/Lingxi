# Windows 输入预览前台验证 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 区分六项旧失败与真实漏键、错选、漏写，提供可复跑的独立验证。

**Architecture:** 在同一隔离副本上比较 NSH 默认、离屏、前台驱动与独立进程的 Win32 按键。使用测试副本内的观测点和固定样本关联实际捕获、消费及历史读回。只改有失败证据的产品行为。

**Tech Stack:** PowerShell 7、Win32、NSH `=0.12.0`、TypeScript、Rust。

**Spec:** [已批准的前台设计 77d15d03](../specs/2027-01-02-windows-foreground-design.md)

## Global Constraints

- 只用 `Windows-test`，核对 `10.10.10.45`、`WINDOWS11-VIRT` 和设计记录的 UUID。普通权限、独立随机根、所有缓存与数据隔离，禁止复制 `Explorer.acceptance.tsx`、真实云端请求、访问个人窗口及数据、安装和注册。
- 同一提交及五份资源两端核对 SHA-256，离线测试。Cargo 串行经 `bash apple/Scripts/cargo-guarded.sh cargo …`。正式构建不含探针，保持 ABI，行为变化先修订规范。
- 所有结果在本树 `.superpowers/sdd/2027-01-02-windows-foreground/`，只提交明确路径。不得合并、推送或发布。

## Review Focus

- 运行目录标记不符或测试数据路径越界时拒绝执行和清理。
- 测试退出码为零但未收集或跳过必跑用例时不得判通过。
- 同名窗口或 PID 复用不能取得发键资格。
- 焦点或会话在两次输入间变化后不再投递，旧事件不能重放。
- 预览成功但历史为空、重复或重启后丢失必须分别检出。

---

### Task 1 — 基线和可重复入口

**Files** `nsh/desktop/scripts/tests/foreground.ps1`、`nsh/desktop/scripts/tests/foreground.tests.ps1`。复用 `nsh/desktop/NativeUi.test.tsx`、`Keyboard.acceptance.tsx`、`AiWorkbench.fixture.tsx`。

**Interfaces** `foreground.ps1 -Root <path> -RunId <id> -Phase <Default|Headless|Foreground>` 在已核验的副本中运行，返回退出码和分阶段日志。

- [ ] 只传清单内源码、共享依赖和独立五件资源。验证 `base.lx`、`domain.lx` 与设计指定来源一致，记录实际解析路径、工具版本和二进制哈希。
- [ ] 先跑原始默认、离屏、活动前台命令，记录每项结果和实际分支。无活动桌面时记录阻塞，继续非交互项。
- [ ] 写 `foreground.tests.ps1`，断言 `wrongMarker`、`outsideRoot`、`zeroCollected`、`skippedRequired` 都失败。用 `pwsh -NoProfile -File scripts/tests/foreground.tests.ps1` 观察缺失守卫的红灯。
- [ ] 实现目录验证、独立进程环境、日志判定和前台副本 `finally` 删除。使用设计中三条原命令。重跑守卫检查，要求四个反例均被拒绝且正常汇总可通过。
- [ ] 按路径提交脚本与测试，保留失败日志在忽略目录。

### Task 2 — 独立输入与过程证据

**Files** `nsh/desktop/scripts/tests/foreground-input.ps1`、`foreground.tests.ps1`、`nsh/desktop/Keyboard.acceptance.tsx`、`WorkbenchKeyboard.fixture.ts`、`AiWorkbench.fixture.tsx`。仅测试副本观察 `nsh/desktop/src/window_input.rs`、`src/lib.rs`、`Workbench.tsx`。

**Interfaces** 驱动接收 `-Root`、`-RunId` 及本轮窗口证明，按运行、会话、顺序号返回固定场景的投递和读回结果。沿用 Task 1 的隔离根。

- [ ] 写纯判定测试 `wrongPid`、`reusedPid`、`wrongHwnd`、`inactiveSession`、`lostFocus`、`unknownInput`、`partialSend`，断言发键次数或后续发键次数为 0。运行 Task 1 的脚本测试确认失败。
- [ ] 实现逐次身份、前台与焦点检查，独立进程仅发送固定序列，每批包含释放。测试副本将窗口消息、队列入出、目标判定、宿主、代次、身份、回执与读回关联，失效即停，正式构建不带观测。
- [ ] 增加 `nihao` 前缀、首选「你好」、一次空格一次提交、历史 1 条非零、活跃 1 天、重开读回和清零检查。负例分别拒绝空、重复与重开丢失。后台新目录断言 L1 可用、0 条和 0 天。
- [ ] 对比 `v` 正负资源、展开收起、失焦重试、换目标、按住和连打。八项场景按设计七次 Tab、Ctrl+/、9/0、箭头、Tab、空格、点击分别重建组合，断言原编号、选中身份、代次和提交唯一。验证多星次项为主时首项不变。
- [ ] 运行守卫检查，再在活动独占桌面执行 `foreground-input.ps1`。逐键缺证据、回退或重复写入均不通过。单独提交测试工具与夹具。

### Task 3 — 按首个分歧修复并复测

**Files** 按故障层选 `nsh/desktop/NativeUi.test.tsx`、`Workbench.fixture.tsx`、`WorkbenchKeyboard.fixture.ts`、`Workbench.test.tsx`、`Workbench.tsx`、`src/window_input.rs`、`src/window_input_tests.rs`。宿主层仅在证据指向时检查 `platform-only/windows/src/host.rs`、`desktop_tests.rs`。

**Interfaces** 消费 Task 1、2 的同一场景证据，保持 `verified_workbench_target`、`verified_capture` 和宿主输入接口契约。

- [ ] 按设计的六行表定位第一个分歧，记录窗口、尺寸、DPI、可见性、代次与焦点。对每个确认缺陷建立同输入的失败断言，并保留失败输出。
- [ ] 在发生分歧的层做最小改动，移除临时诊断和被取代路径。改热路径前先测基线，之后同机比较宿主 P95 ≤5 ms、引擎 P99 ≤5 ms、首候选可见 P95 ≤20 ms。
- [ ] 复跑失败用例和反例，核对 UTF-16、旧事件、重复回执、AI 失败与乱序、隐私、暂停学习和主动选择阈值。每项修复与测试一起按路径提交。
- [ ] 真实关键流程连续三轮后复跑完整默认、Win32 离屏、前台和受影响 Rust 测试。共享层变化再跑格式、Clippy、workspace、正式词库回放。记录未通过及未测范围。

### Task 4 — 审阅和交付

**Files** `FEATURE_LOCATOR.md`、`docs/reference/FEATURE_LOCATOR.md`、`docs/reference/desktop-preferences.md`、`platform-only/windows/README.md`、`docs/eval/2027-01-01-candidate-ranking-native.md` 和 `docs/eval/2027-01-02-windows-foreground.md`。

**Interfaces** 复用前三项的日志、命令和六项判因表。

- [ ] 核对引用、命令、测试数和产品边界，写明备选、回退、用户影响和未测范围。执行 `git diff --check` 并核对相对链接，按路径提交。
- [ ] 独立审阅整个分支并处理有证据的问题。脱敏证据回收后按标记清理本轮任务、进程、目录和本地临时文件，分别复查为零。报告分支、提交、证据与合并建议。
