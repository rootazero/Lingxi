# Windows TSF 固定宽度 L1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复真实 Windows TSF 输入法的候选框自动换行：固定宽度、可变条数、默认一行，其余候选可翻页或主动展开访问。

**Architecture:** 度量阶段产生完整的 L1 行/页边界；Runtime 发布一个带版本的候选视图，键盘、点击、绘制和 COM 共用它。L1 可独立交付，不依赖工作台或系统 L2。

**Tech Stack:** Rust、Windows TSF/COM、Win32 GDI、NSH 设置页。

**Spec:** [`2026-11-25-windows-tsf-candidate-layout-local-l2-design.md`](../specs/2026-11-25-windows-tsf-candidate-layout-local-l2-design.md)；按键冲突以 [v2.0 §5.2–6](2026-10-20-keyboard-input-v2-spec.md) 为准。

## Global Constraints

- 横排默认 398 DIP，用户可配 280–800 DIP，再按目标显示器工作区裁宽；首词过宽独占一行，显示可省略、提交始终保留全文。收起一行，展开最多五个 L1 行，竖排单列。
- 不改变 L1 排序、词库、双拼回车原码、敏感目标拒绝、宿主拒绝绘制时直通、外部学习/网络边界。`pageSize` 现有序列化不变，横排含义为每行上限，竖排仍为每页上限。
- 按键 P95 ≤ 5 ms、按键至 L1 可见 P95 ≤ 20 ms；实机记录 P50/P95/P99。签名信任、原安装范围变更须另有授权；不改默认输入法或公开发布。
- 从仓库根跑命令；`nsh` 使用项目已经验证的绝对 CLI，确认与当前 checkout 匹配。各提交先 `git diff --check`，只暂存任务文件。

## Review Focus

- 完整词/注解刚好跨预算边界：溢出移到下一页而非缩短前面的候选（任务 1）。
- DPI 改变后重复文本分别保留原绝对身份；旧视图点击不提交（任务 2）。
- `[` 与双拼分号/辅助码冲突，或横纵向切换：只路由有意义的动作（任务 2）。
- 屏幕边缘在上下都无展开空间、宿主 veto 或布局失效：不报假可见、不吞逃生键（任务 2、3）。
- 物理系统输入输出一致而非工作台模拟：新 DLL、实际键击与屏幕证据（任务 3）。

---

### Task 1: 以实测宽度构建完整 L1 行和页

**Files:** `platform-only/windows/tsf/src/candidate_layout.rs`（度量到边界和几何），`platform-only/windows/tsf/src/candidate_popup.rs`（GDI 度量）；测试放现有 layout/popup test module。

**Interfaces:** 新增 `pack_l1_rows(measures: &[CellMeasure], work_width_px: i32, dpi: u32, presentation: Presentation, item_limit: usize) -> Option<L1Rows>`；`L1Rows` 持有 `panel_width_px` 与有序、不重叠的 `Vec<Range<usize>>`。新增 `L1Rows::page_ranges(&self, rows_per_page: usize) -> Vec<Range<usize>>`；行/页均使用候选绝对索引。随后 `layout_candidate_popup` 消费这些边界，而不是再按列数装满固定页。

- [ ] 写 `collapsed_packs_a_measured_prefix_and_retains_every_overflow_index`：工作区宽于 398 DIP、上限 8、实测 8 项仅 5 项能放首行，断言首行 `0..5`、其余连续可访问，最后一页末尾为 `8`；输入更短仍得到 398 DIP。
- [ ] 写 `annotation_exact_fit_overwide_and_vertical_have_stable_boundaries`：预算精确相等可入行，多 1 px 则到下一行；超宽首项 `0..1`，正文只在渲染省略；竖排单项、页容量不随水平度量改变。增加 96/144/192 DPI 与窄屏显式输入。
- [ ] `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked candidate_layout`；旧代码应在固定宽度或溢出页断言失败。
- [ ] 实现纯装箱和分页，不平均缩字、不按词文本去重。正文、注解、编号、padding、gap、chevron 预留均用同一 DPI 度量；无足够屏幕几何返回 `None`。横排展开几何采用可用侧高度，按最多 5 行截成页，不默默丢行。拼音行独立计高度。保留已验证的 16/11 DIP 字号。
- [ ] 重跑定向测试，运行 `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked`；全部通过后提交 `feat: pack Windows TSF L1 rows by measured width`。

### Task 2: 原子切换真实 TSF 面板、导航和 COM

**Files:** `platform-only/windows/tsf/src/{keys,keys_tests,candidate,candidate_tests,candidate_popup,runtime}.rs`，新增 `platform-only/windows/tsf/src/candidate_view.rs`；目标/布局生命周期测试用现有 `platform-only/windows/tsf/tests/com_lifecycle.rs`。

**Interfaces:** `CandidateView` 保存 `view_id: u64`、展开态、当前页/活动行、当前绝对选择、L1 行/页与绘制格；`CandidateView::number_target(&self, ordinal: usize) -> Option<usize>`；`CandidateView::page_starts(&self) -> Vec<u32>`；`CandidateHit { view_id: u64, action: CandidateHitAction }`，动作仅 `Select(usize)` 或 `ToggleExpanded`。`Draft` 保留候选及原码，不能继续从 `highlighted / page_size` 推导画面。候选身份使用当前组合中的绝对索引，不使用字符串相等。

- [ ] 写 `variable_page_keys_click_and_com_share_the_same_view`：使用任务 1 页边界，断言第二页 Number(1)、点击、`GetSelection`、`GetPageIndex`、`GetCurrentPage` 索引一致；不可见/非活动行编号不接受；相同文字也不混同两索引。加入 `stale_click_and_reflow_cannot_commit_a_different_candidate`，DPI/重排保留当前候选，旧 `view_id` 不触发写入。
- [ ] 写 `expand_collapse_preserves_selection_and_never_intercepts_idle_keys`：`[`/↓ 展开，`]`/↑ 收拢，`-`/`=` 按设置翻页，Tab/Shift+Tab、左右箭头逐项；横排已展开 `[ / ↓` 下翻，已收拢 `] / ↑` 按可用前页处理，竖排保持原导航/方括号分页配置；无组合不拦截。覆盖已有双拼/辅助码先匹配、Esc 隐藏、Enter 原码。
- [ ] 跑 `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked`，确认旧绝对页/键路径与点击功能的回归断言失败。
- [ ] 在 `runtime.rs` 以当前目标 `GetTextExt`、monitor work area、DPI 建视图，先度量再生成页，按发布版本驱动 `Draft` 导航与 `Candidates` 的 COM/弹窗更新。缓存组合内度量，视图改变只重排所需部分；不在 `OnTestKeyDown` 创建候选视图。没有可用视图禁用编号/点击/页操作，保留原码、取消和已知安全选择原有降级；不在已经失效的目标写。宿主 `pbShow = FALSE` 维持现有 `E_NOTIMPL` / 直通。
- [ ] 在 `candidate_popup.rs` 仅对可用候选格/chevron 接受点击，保持窗口非激活；窗口回调以 `CandidateHit` 投递给所属 apartment，不能在 paint/hit-test 回调中编辑。接收侧比对版本、焦点和组合所有权，再走现有 TSF 编辑/提交门，旧命令无效；活动行编号用视觉和可访问名称一致表达，非活动行不显示可用编号。
- [ ] 跑 TSF 全量测试及 `cargo fmt --manifest-path platform-only/windows/tsf/Cargo.toml -- --check`。确认 COM 生命周期、Secure Mode 和 no-layout 路径仍绿；提交 `fix: drive Windows TSF candidate navigation from rendered pages`。

### Task 3: 设置语义与签名实机验证

**Files:** `nsh/desktop/{Preferences.tsx,Preferences.test.tsx}`，`platform-only/windows/README.md`，`docs/superpowers/verification/2026-11-25-windows-tsf-candidate-l1.md`。

**Interfaces:** 保留 `DesktopSettings.pageSize` 和现有 NSH/离线设置桥；用新测试收据作为系统验收的唯一交叉引用。

- [ ] 写 `candidate_count_names_the_cap_for_current_orientation`：横排显示「每行候选上限」、竖排显示「每页候选上限」，选择 5/8 仍透传相同值。`nsh test nsh/desktop/Preferences.test.tsx` 在旧标签失败。
- [ ] 修改标签、不迁移数值；补 README 的横竖排、显式展开、活动行选择和翻页说明。跑 `nsh check nsh/desktop` 与 `nsh test nsh/desktop`。
- [ ] 按 Windows README 的验签流程和 `nsh/desktop/scripts/build-windows-tsf-payload.ps1` 从本任务 checkout 建 QA 包并核对实际内嵌 DLL/registrar 的哈希与 signer。待精确临时信任和安装范围获准后，同范围安装，不改默认输入法。对新 Notepad/Edge 进程核对载入 DLL 路径和 SHA-256；未取得授权仍完成建包/离线验证，实机门保留开放。
- [ ] 以实际键击记录 `nihc`、`nihao` 的固定宽度单行、Tab/数字/Space/鼠标词条、- /=、主动展开/收拢、双拼 Enter、Esc、拼音行/竖排；100%/150%/200% DPI、移屏、窄工作区和读屏分别记结果。记录主机、样本数、采集方法与 P50/P95/P99；缺设备或未达标不得记通过。
- [ ] 把实测与不可测项目分别写入收据，信任清理按 README 核验；提交 `docs: verify installed Windows TSF candidate layout`（只记录目击事实）。
