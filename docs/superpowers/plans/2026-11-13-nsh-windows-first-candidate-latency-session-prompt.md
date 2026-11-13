# 下一会话执行提示：Windows 首候选可见延迟

你正在 `D:/Workspace/Lingxi` 中继续工作。上一阶段已经合并到本地 `main`，合并提交是：

```text
ccc21897 feat(nsh): establish cross-platform UI boundary
```

当前任务的完整计划是：

```text
docs/superpowers/plans/2026-11-13-nsh-windows-first-candidate-latency.md
```

请严格按该计划执行，使用 `superpowers:subagent-driven-development`（推荐）或 `superpowers:executing-plans`。如果使用子 agent，必须从 `main` 创建隔离 worktree，每个 task 使用新的 implementer，逐 task review，最后做 whole-branch review。不要推送远端。

## 任务目标

解决或明确隔离 Windows release packaged Workbench 的真实首候选可见延迟问题。当前基线：

- 真实测量：release packaged Workbench、1×1 GDI fixed-pixel observation、20 warmups、201 samples。
- stopwatch：立即位于同步 `SendWait('n')` 之前，包含 OS 输入注入。
- 当前记录：P50 31.5297 ms，P95 33.9529 ms，P99 62.6547 ms，max 63.2300 ms。
- `WindowsHost::process_key` direct P95：1.9224 ms。
- 已知应用侧成本：key handler 71–114 µs，commit 15–29 µs，candidate measurement/layout <0.8 ms，host/controller <3 ms。
- 观察到的 display-phase bands：约 31–33 ms 和 62–65 ms。
- 以前的 `requestAnimationFrame` 实验将 P95 恶化到 62.2745 ms，已经移除，不得重新引入类似延迟方案。

目标是让真实 pixel P95 朝 ≤20 ms 收敛；只有在相同口径下连续三次测量都满足 P95 ≤20 ms，才能声称达标。如果 repository-owned code 已经明显低于剩余 gap，且仓库没有 compositor/frame/present 控制面，则停止代码优化，记录外部 present/compositor blocker，保留“未达标”事实。

## 必须遵守的边界

- 保留 `DesktopHost`、`DesktopSnapshot`、`DesktopSettings`、raw/display pinyin、absolute candidate index、one-shot commit、error snapshot retention 和现有 settings 语义。
- 不修改 core/FFI 算法，不改公共 host contract，不引入 IPC、TSF、fcitx5、AI/L2/L3/L4、语音、剪贴板、账号、Linux 或 Android 实现。
- 不做 installer、signing 或 separate-user installation；这些是后续独立任务。
- 不用 sleep、polling、requestAnimationFrame 或人为延迟伪造优化。
- 不添加 speculative cache/memoization/framework abstraction；只有 profile 证明候选测量或布局在 critical path 中占有 material 成本时，才允许做最小修改。
- 不提交 `core/data/out`、词库、manifest、exe/zip/iss、截图、trace 或其他生成物。
- 不推送远端。

## 执行顺序

1. 记录 clean `main`、HEAD 和 package/resource identity。
2. 用现有 `platform-only/windows/scripts/measure-ui-latency.ps1` 在相同环境下重复三次 baseline，确认计时边界、20 warmups、201 samples 没有漂移。
3. 沿 `nsh/desktop/App.tsx` → `workbenchController.ts` → `DesktopHost.processKey` → `CandidateView.tsx` → `candidate-layout.ts` 检查并测量 repository-owned path。
4. 把 host/controller/render 成本与 first fixed-pixel observation 分开。若 gap 主要发生在 NSH runtime compositor/presentation，停止代码改动并准备 blocker evidence。
5. 只有 profile 指向具体 repository-owned critical-path 成本时，才做一个最小改动，并增加对应行为回归测试。
6. 以 release package 重跑三次完整 pixel measurement，记录 P50/P95/P99/max 和环境。
7. 运行：

   ```powershell
   cd platform-only/windows
   cargo test --all-targets
   C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/nsh/desktop
   C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/nsh/desktop
   ```

8. 更新 `platform-only/windows/README.md` 和 `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`，只写已验证事实。
9. 生成 diff review package，做独立 review；修复 Critical/Important/Spec gap 后再复审。
10. 只有以下两种结果之一可以结束：
    - 三次真实测量均 P95 ≤20 ms，且行为与测试无回归；或
    - 证明 repository-owned path 远低于 display gap、无安全有效的应用侧修复，文档明确记录外部 compositor/presentation blocker，性能目标仍标记为未达标。

开始执行前先读完整计划、现有 Windows foundation spec、Windows README、现有 validation report、测量脚本和 `AGENTS.md`。不要把旧 worktree、旧报告或旧的 48/48 统计当成当前状态；当前 NSH desktop 测试基线是 52/52，Rust Windows 测试基线是 32 项。
