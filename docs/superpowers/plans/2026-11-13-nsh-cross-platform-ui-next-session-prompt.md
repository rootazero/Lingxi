# 灵犀 NSH Windows/Linux/Android UI 下一会话 Prompt

请在 `D:/Workspace/Lingxi` 继续灵犀跨平台 UI 工作，直接从 `main` 开始，并按 `docs/superpowers/plans/2026-11-13-nsh-cross-platform-ui-next.md` 逐项执行。

## 开始前必须确认

```powershell
git status --short --branch
git log -1 --oneline
```

预期：当前分支是 `main`，工作树干净，HEAD 至少包含：

- `7b135056 docs(windows): record candidate latency findings`
- `dedd0002 docs(windows): record native visual QA`

当前任务已经在 `main`，不要从旧的 `.worktrees/windows-nsh` 继续，也不需要再次 merge。不要创建新分支，除非执行计划中的隔离实验确实需要；若创建，必须从当前 `main` 创建。

## 先读的资料

1. `AGENTS.md`、`CLAUDE.md`、`core/CLAUDE.md`
2. `docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md`
3. `docs/superpowers/plans/2026-11-12-windows-nsh-foundation.md`
4. `docs/superpowers/plans/2026-11-13-nsh-cross-platform-ui-next.md`
5. `platform-only/windows/README.md`
6. `nsh/desktop/App.tsx`、`nsh/desktop/native.ts`、`nsh/desktop/src/lib.rs`、`nsh/desktop/Workbench.tsx`、`nsh/desktop/Preferences.tsx`、`nsh/desktop/CandidateView.tsx`、`nsh/desktop/workbenchController.ts`
7. `apple/ios/Package.swift` 与现有 iOS shared/layout/bridge 代码

## 已完成的 Windows 状态

- Windows NSH L1 mixed app、候选框、设置、真实词库、资源打包和 Rust host 已完成。
- Rust 32 项、NSH 48/48 和完整 Windows 构建曾通过。
- 已完成真实 Windows 原生视觉验收：横排/竖排、280/800、浅色/深色、resize、重启加载。
- 截图和报告在仓库外：`C:/Temp/lingxi-native-qa-20261113/`。
- 首候选真实像素延迟仍未达到 P95 ≤20 ms。现有证据显示 host/controller/layout 小于约 3 ms，主要延迟位于 NSH Windows 的 frame/presentation 边界；不要先重写 UI 或引擎。
- 安装器和签名仍未完成：本机没有 `ISCC.exe` 和 `signtool.exe`，只生成了 `.iss`、ZIP 和 release exe。
- gstack QA 安装因 `flock: command not found` 失败；手工 PowerShell UI Automation 和真实桌面截图是当前视觉证据来源。

## 下一阶段的产品边界

把目标拆成两个不同的 UI 产品面：

1. Windows/Linux：复用同一套 `nsh/desktop` 桌面 TSX、候选布局、主题 token 和 `DesktopHost` native contract；平台层分别负责窗口、配置、资源和宿主生命周期。
2. Android：使用 Android `InputMethodService` 的移动键盘 UI，复用 Rust core/FFI 和明确的输入帧/设置语义；不要把桌面候选窗口、桌面 resize 或 NSH workbench 直接塞进 Android IME。Android 是否能使用 NSH 组件必须先验证，不能假设桌面 NSH target 在 Android 可用。

## 硬约束

- `core/`、词库和现有唯一 C ABI 保持平台无关；不复制拼音、候选、分页、学习或提交算法。
- 不引入 IPC，不重写引擎，不为了跨平台而改变既有 FFI 语义。
- Windows 当前性能目标未达成，不能修改统计口径、减少样本或用 headless 结果代替真实屏幕像素。
- Linux/Android 目前没有已交付实现；不得把目录存在、编译通过或 headless 测试称为原生验收。
- 凭据继续只存 `config.json` 的 `cloudApiKey` 字段；不使用 Keychain、DPAPI 或其他系统凭据服务。
- 不扩大到 TSF、fcitx5 系统输入法集成、Android 云同步、AI/L2/L3/L4、语音或剪贴板，除非先更新设计并获得明确授权。
- 每个平台必须有自己的构建、功能测试和真实原生验收记录；无法在当前机器验证的项目要明确标记未验证。
- 不提交 `core/data/out`、打包产物或生成客户端文件；不推送远端。

## 执行顺序

1. 先完成执行计划 Task 1 的目标/平台能力核对，并把共享 contract 和 Android 边界写清楚。
2. 只有 contract 不改变现有 Windows 行为后，才抽取 desktop shared/native 边界。
3. 先做 Linux 最小 host spike，再决定是否进入完整 Linux UI；若 NSH Linux target 或本地显示后端不可用，保留证据并停止在设计/适配层，不做大型替代 UI。
4. Android 单独建立 IME 设计和 Rust bridge；先验证构建链、InputMethodService 生命周期和 `InputConnection` 语义，再实现候选 UI。
5. 每个阶段都先跑该阶段的 focused tests，再运行对应平台的真实验收；不要把 Windows 证据复制给 Linux/Android。
6. 最终做独立代码审查，更新架构文档、平台状态和未完成项，然后使用 conventional commit。

## 交付要求

最终报告必须包含：

- Windows/Linux/Android 各自的已实现范围和明确未实现范围；
- shared TSX/native contract 的最终位置和接口；
- core/FFI 是否保持不变，以及任何新增平台边界；
- 每个平台的测试命令和真实原生验收证据；
- Windows 延迟、安装器、签名和 gstack 的现状；
- 新提交 ID、`main` 工作树状态和未推送说明。

如果 Linux 或 Android 的基础能力验证失败，不要绕过失败继续堆 UI；保留最小复现、错误和替代方案，把下一步停在可审查的设计决策上。