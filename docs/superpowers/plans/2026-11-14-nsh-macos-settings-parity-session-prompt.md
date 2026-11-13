# 下一会话启动 prompt：Windows NSH 对齐 macOS 设置与主动选词调频

将下面代码块中的内容作为新会话首条任务消息。基线为本地 `main`，不是尚未同步的远端分支。本轮只规划，下一会话才实施。

```text
你是灵犀 Windows NSH 下一批实施负责人。请从当前干净的本地 main 开始，使用 superpowers:subagent-driven-development 执行以下已选范围：Windows NSH 五分类设置 UI + 主动选词调频次数完整闭环。

先读：
1. AGENTS.md、CLAUDE.md、docs/architecture/platform-boundary.md。
2. docs/superpowers/specs/2026-11-14-nsh-macos-settings-parity-design.md。
3. docs/superpowers/plans/2026-11-14-nsh-macos-settings-parity.md。
4. 前序结果 docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md 的 presentation boundary 记录。

本消息选用上述设计范围并授权实施，不必重新让我选择工作目录或是否使用 worktree。先核对实际代码与设计；若出现影响架构/正确性的事实冲突，做最小验证并说明后再调整，不能悄悄扩大范围。

基线与工作方式：
- 本地 main 已合入 b165d3d44bf2c5b8cc046e90e8a283927b40e80a（前序 presentation 调查）及本组三份设计/plan/prompt 文档。读 git status/log/worktree list 确认，不假设 origin/main 已同步，不 reset 本地 main。
- 已授权从本地 main 创建独立 worktree 与短分支 nsh-settings-parity（若已存在先核对状态，不覆盖）；不要在 main 上实施。旧 nsh-presentation worktree 保留历史报告，不复用为新写入目录。
- 每项独立实现者和新鲜审查按 SDD 完成，修复审查问题后再进入下一项。任务报告、进度、最终报告放实施 worktree 的 .superpowers/sdd/2026-11-14-nsh-macos-settings-parity/。
- 不 push、不自动合并、不删除分支/worktree。我会在交付后决定下一步。

目标：
1. 设置只包含有真实内容的五个分类，顺序为通用、候选窗口、中文输入、模糊音、词库；不是移植 macOS 十个页面，也不是修改 macOS。
2. 保留八套方案、简拼、11 条模糊音、每页 5–8 个、暂停学习、候选方向/宽度/拼音显示、真实词库信息；按 spec 重新分组。
3. 补全主动选词调频次数 1/2/3/4 次，默认 1：磁盘 selection_threshold，TS selectionThreshold，native 双向转换和 fixture 完整，contractVersion 升为 "2"。
4. 复用既有 lx_host_set_selection_threshold 与 lx_host_process_with_selection_intent。数字/点击（含第一候选）为 explicit，未导航 Space 为 passive，当前组合导航后 Space 为 explicit；编辑/取消/提交/错误不泄漏导航事实。所有按键和 UI 导航入口一致。
5. 阈值改变只影响下一组合，不发布新帧、不改变当前 generation、不重建 handle。真实测试证明 pending/established 学习行为，不能只测控件保存或 mock ABI 调用。
6. 五分类导航无 native 设置副作用；显示 host 回值；写盘失败如实显示已生效但未保存；错误跨页保留。宽屏左栏/右页，640×800 下顶部分类/单列，验证 200% DPI、长路径、多行错误、键盘和可访问性。

边界：
- 保持同步 L1、DesktopHost 既有方法、DesktopSnapshot、SettingsResult、raw/display pinyin、绝对候选索引、错误快照和一次消费 commit。
- 不改 core/、公开 C ABI、共享词库格式、macOS 源码，不引入运行时/测试依赖，不手改 .nsh 生成声明。
- 不做 TSF/系统输入法注册/跨 App 输入、IPC、Linux/Android、AI/L2/L3/L4、语音、剪贴板、账户、英文/Emoji 资源、中文/英文或标点模式、词库管理/统计、安装/签名/更新。
- 不做 presentation 优化，不添加 sleep/轮询/rAF/人为延迟/推迟输入/预填缓存。前序 package 像素 P95 是 63.6063 / 33.0539 / 32.2648 ms，结论 external_boundary_confirmed；≤20 ms 仍未达标，不能声称本批解决了它，也不能归因到未验证的具体驱动/OS。
- 未知配置字段必须保留，包括其他平台字段；凭据继续使用 config.json，不引入 Keychain/系统凭据服务，不输出真实凭据。

验证与证据：
- 测试前读取适用的测试技能/项目规则，测试实际生产组件及真实引擎；使用测试临时目录，不污染用户学习数据。
- 在当前实施 worktree 的 platform-only/windows 跑 cargo test --all-targets；NSH CLI 使用 C:/Users/zou/AppData/Local/nsh/bin/nsh.exe，check/test 的 app 参数必须指向当前 worktree 的 nsh/desktop，不能误测主工作区。
- 使用现有 nsh/desktop/scripts/build-windows.ps1 和官方 core/data/out/base.lx、domain.lx 构建 release 包。仓外证据目录 C:/Temp/lingxi-nsh-settings-parity-20261114/，记录包/资源哈希、日志、截图、测试数、退出码和手测步骤。
- 打包 UI 手测使用仅对被启动子进程生效的 APPDATA 测试目录，以现有 ConfigStore 路径规则隔离 config/learning；不要设置系统/用户全局环境变量，也不要读取或编辑真实用户凭据。
- 跑现有 cargo run --release --example l1_perf 并报告 P50/P95/P99/max，注明它不含 NSH 渲染。像素探针不是本批必跑检查；若有回归疑点需重测，必须严格保留 release、20 warmups、201 samples、同步 SendWait('n') 前开始计时、固定 1×1 GDI 像素、三轮原始数据，另列新包结果，不替换历史数据。
- 完成五分类、阈值重启/重读、真实学习、窄/宽 UI 与 L1 回归；缺少必验条件时报告未完成项，不用“自动化通过”替代真包验收。

最终交付：完成状态、任务提交 SHA、一句话功能结果、测试/真包证据、剩余 macOS 功能差距、风险和未验证项，以及上述 SDD 目录 final-report.md 的完整路径。不要在我批准前 push/merge/delete。
```
