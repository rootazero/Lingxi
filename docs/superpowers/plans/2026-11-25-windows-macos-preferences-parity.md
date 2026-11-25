# Windows–macOS Preferences Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 还原 macOS 的十页设置、补齐已有平台允许的功能，并让交付清单上的离线选项实际影响 Windows 系统输入。

**Architecture:** 先对齐 NSH 页面和已有 typed host，再独立完成 Workbench 后端，最后由仅含离线字段的 Windows 进程间快照把设置接入 TSF。每阶段可以单独构建、测试、保留证据；不把前一阶段宣称为最终 1:1。

**Tech Stack:** NSH 0.6.0 / TSX / Rust / Lingxi Core C ABI / Windows TSF、Win32 / PowerShell 打包。

**Spec:** [`../specs/2026-11-25-windows-macos-preferences-parity-design.md`](../specs/2026-11-25-windows-macos-preferences-parity-design.md)，macOS 功能基线 `b259d0ce`；验收绑定候选包实际构建 commit。

## Global Constraints

- 固定 200 逻辑单位左栏、导航行 30、默认内容区 820×600、最小目标 780×540；右栏 20 边距、内容最大 520、右对齐标签宽 110、列间距 10、行高至少 24、行间距 8、分组间距 16、标题 15/13。保留真实 Windows 系统外壳、缩放、滚动与无障碍；不仿制标题栏。
- TSX 不调用 Win32；平台 I/O 在 Windows 宿主。复用现有配置、保存桥、词库管理、语音、AI 授权、Core 输入及统计，不搬 AppKit 或写替代算法。明确区分只读、可操作、待应用、失败和平台差异。
- 凭据仅按现有 `config.json` 规则，不出现在 TSF、标签值、录屏或测试日志。Workbench 的云端发送门和 L3 证明保持原样；无 TSF 云端、学习、历史、语音插入、周边读取、全局钩子或模拟输入。明确敏感/只读/禁用/安全及关键状态未知直通；有可编辑证明但无语义标记，只能使用现有暂态离线路径。
- 已打开的 TIP 下一次组合采用纯设置；需资源的配置重新激活后采用；当前组合不跳变。明确禁用/移除/撤销不可继续开启使用旧资源的新组合。工件从候选源码单独构建，禁止复用旧 DLL；不修改信任、安装范围或默认输入法，除非另有对应授权。
- Shell 命令从仓库根运行；NSH 使用 `(cd nsh/desktop && nsh check && nsh test)`。Windows 宿主用 `cargo test --release --manifest-path platform-only/windows/Cargo.toml`；TSF 用 `cargo test --release --manifest-path platform-only/windows/tsf/Cargo.toml`。各任务提交前跑 `git diff --check`；精确暂存本任务文件后提交，最后再做全分支核验。

## Review Focus

1. 调宽到最小窗口、切换浅深主题、滚动再返回：键盘焦点、配置草稿和确认状态不能串页（任务 2）。
2. 成功写工作台配置、离线快照被锁而发布失败：旧 TIP 状态不变，重试不覆盖更新的用户值（任务 7）。
3. 更新下载失败与明确移除旧词库效果不同：前者保留有效旧快照，后者不得开新组合继续使用（任务 9）。
4. 微软双拼及小鹤双拼的组合中途切换方案后按 Enter：只提交旧组合原始编码一次（任务 8）。
5. 录音期间失焦、历史过期/超容量加清除失败：停止新采集，不能显示确认成功、更不能发送或插入（任务 4、6）。

---

## 阶段 A：设置窗口与现有设置

### 任务 1：生成逐行实现及证据矩阵

**Files:** 创建 `docs/superpowers/verification/2026-11-25-windows-macos-preferences-matrix.md`。读 `apple/macos/Sources/InputController/{PreferencesWindowController,PreferencesLayout,StatisticsPageView,DictionaryUpdatePreferencesView}.swift` 及 `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`，和 `nsh/desktop/{Preferences,Workbench}.tsx`。

**Produces:** 每行稳定 ID、macOS 源码位置/分组顺序/默认及选项/动作、配置与生效时点、目标（Workbench／TSF／OS）、Windows 负责人、测试与截图字段。

- [ ] 对照 `git show b259d0ce:<path>` 记录所有实际装配的行、相关动作和数据源，包括动态显隐、禁用、错误；顺序固定为通用、候选窗口、中文输入、模糊音、云服务、语音输入、词库、统计、高级、关于。
- [ ] 对照设计的 TSF 必交清单填入对应任务，不允许把未实现标作不适用。登记 Windows 扩展、真正平台差异和已停用的 macOS 行。记录 macOS 参考图的系统/比例/来源；确实没有则明确空缺，Windows 生产截图不能替代。
- [ ] 重新按装配代码逐组扫过矩阵，核对十页、TSF 交付清单和动态条件均有目标及验证入口。提交 `docs: inventory macOS preferences parity rows`。

### 任务 2：固定侧栏、紧凑分组和可访问交互

**Files:** `nsh/desktop/{Preferences,Workbench}.tsx`、`nsh/desktop/Preferences.test.tsx`；创建 `nsh/desktop/PreferenceLayout.tsx` 仅放复用的布局组件及度量。

**Produces:** `PreferenceCategory` 十个稳定 ID；`PreferenceFormRow(props: { label: string; children: JSX.Element })` 和 `PreferenceSection(props: { title: string; children: JSX.Element })`。既有 `Preferences` 的动作 props 和 `DesktopSettings` 不为换布局而改。

- [ ] 在 `Preferences.test.tsx` 把八类/760 顶栏测试替换为 `ten_categories_keep_the_left_sidebar_at_minimum_width`（10 个按顺序、780 与 820 均左栏、正文可滚动），新增 `category_switch_preserves_ai_draft_and_expires_maintenance_confirmation`；沿用现有 AI 草稿、输入法组合 Enter、焦点和主题测试。运行 `nsh test`，确认旧布局至少在十页/左栏断言失败。
- [ ] 修改设置窗口尺寸、侧栏与滚动结构，统一表单行和分组度量。设置相关状态放所属页面；不可用与可编辑分开表达。先迁移已有控件，不接新后端，不添加假动作；缺失行留在矩阵跟踪。保持草稿、授权、确认和焦点。
- [ ] `nsh check`、`nsh test`；打开真实候选构建，在默认和最小窗口可达十页，滚动可达末行。提交 `feat: align Windows preferences window and navigation`。

### 任务 3：让高级／关于与常规输入选项走真实路径

**Files:** `nsh/desktop/{Preferences,Workbench}.tsx`、`nsh/desktop/native.ts`、`nsh/desktop/src/lib.rs`；Windows `platform-only/windows/src/{config,host,types,ffi_host}.rs` 及对应测试。

**Produces:** `PreferencesInfo { version: string; license: string; updateStatus: string }`，`openPreferencesLocation(target: "file" | "directory"): { opened: boolean; error: string }`；扩展现有 `DesktopSettings` 和 `applySettings(settings)`，不另造输入配置文件。

- [ ] 增加 `preferences_location_accepts_only_owned_targets`、`chinese_input_draft_applies_only_on_apply`、`page_keys_use_active_choice_without_changing_raw_enter` 和 `about_reads_build_version`；断言任意路径不被接受、双拼显隐/草稿不提前写入、重启回读、无自动更新时无假按钮。运行相应宿主/NSH 测试先见失败。
- [ ] 已知配置位置由 `ConfigStore` 和平台宿主解析；真实打开结果传回。关于读打包版本与许可。按矩阵迁移候选窗、中文输入、模糊音尚缺的字段，区分草稿与即时项，保存失败不误报。补齐 L1 的 Workbench 输入工具与翻页设置的实际调用；辅助码设置与其资源统一由任务 5 完成，避免先交付无效控件。TSF 尚未接入时不宣称系统生效。
- [ ] 运行宿主全量和 NSH；在隔离配置根打开真实设置位置并对照值。提交 `feat: complete native preferences actions and input options`。

## 阶段 B：补齐 Workbench 能力

### 任务 4：通用隐私规则、输入历史和统计

**Files:** 新建 `platform-only/windows/src/workbench_history.rs`；修改 `platform-only/windows/src/{lib,types,config,host,ffi_host}.rs`、`nsh/desktop/{native.ts,Preferences.tsx,Workbench.tsx}` 和 `nsh/desktop/src/lib.rs`。

**Produces:** `WorkbenchHistoryStatus { enabled, record_count, byte_count }`；`Host` 的 `history_status`、`clear_workbench_history` 以及已有 config 写入路径扩展；复用 Core `lx_host_statistics`、`lx_host_set_statistics_day`、`lx_host_set_statistics_levels_path`（Core ABI 未缺能力时不改 ABI）。

- [ ] 写 `history_only_records_enabled_verified_l1_acceptance`、`history_retention_applies_limits_and_reports_clear_failure`、`unknown_identity_denies_history_learning_and_ai` 和 `detailed_statistics_distinguishes_empty_and_unavailable`。断言默认禁用、无历史补录、各非 L1 来源不写、隐私模式立即停写、清除失败状态准确、两个学习清除保持独立。运行 Windows 宿主及 NSH 测试先见失败。
- [ ] 在 Workbench 已验证 L1 提交分支接本地记录，限制按批准设计与矩阵。不得从普通文本字段或外部目标读原文；不交给 AI。使用真实平台身份；不接收不能验证的外部 ID。统计读取 Core 五组真实值与本机占用，不用学习维护汇总伪造。接入页内状态和分别确认，做到关闭时静止、清除时结果真实。
- [ ] 用隔离临时用户目录验证退出重启、过期/容量、坏文件和权限失败；重跑全量宿主和 NSH；提交 `feat: add private Workbench history and detailed statistics`。

### 任务 5：云服务分组和词库管理

**Files:** `platform-only/windows/src/{ai,host,config,dictionary_library,resources}.rs`、`nsh/desktop/{native.ts,Preferences.tsx,DictionaryUpdatesView.tsx}`、`nsh/desktop/src/{lib,library_dialog}.rs`。测试使用既有 AI、词库和 Preferences 测试文件。

**Produces:** `AiPreferences`/`AiSettingsDraft` 增加按矩阵定义的响应速度；`DictionaryRole` 及相应 bridge 增加 `"auxiliary"`，保持基础只能一个、扩展零个或多个、辅助最多一个生效，以及真实兼容/组词规则。

- [ ] 写 `speed_configuration_is_used_and_save_failure_keeps_cloud_closed`、`auxiliary_import_select_remove_round_trips`、`untrusted_dictionary_never_becomes_active`。用合成服务验证选项实际影响已定义行为而非只保存；保存不全时抓到零新请求。测试导入兼容模式、已启用项导出、失败不覆盖活跃配置；先运行失败样本。
- [ ] 复用现有云端检查、草稿/授权机制和词库更新 worker；拆成 macOS 对应的分组和动作反馈。辅助资源使用经验证的文件与 catalog，不影响基础/扩展、不开键盘网络。接入「中文输入 → 辅助码」和「词库 → 辅助词库」的真实控件，两处复用同一已验证的资源与设置状态，不污染草稿。
- [ ] 运行 Windows 宿主、`nsh check`/`nsh test`。隔离目录做实际导入、重启、导出确认和失败状态；提交 `feat: complete cloud and dictionary preferences`。

### 任务 6：语音设置、语音生命周期和平台替代入口

**Files:** `platform-only/windows/src/voice.rs` 与 `platform-only/windows/src/voice/`、`platform-only/windows/src/config.rs`、`nsh/desktop/src/voice_bridge.rs`、`nsh/desktop/{native.ts,Preferences.tsx,Workbench.tsx,voiceStatus.ts,voiceWorkbench.test.tsx}`。

**Produces:** `VoicePreferences { enabled, locale, overlayDismissMs, hotkey, refinement, route }` 和既有 `VoiceState` 的真实模型、权限、快捷键/冲突状态；只接受宿主定义的权限入口和可证明的按住/释放。

- [ ] 写 `voice_disabled_denies_start`、`focus_loss_ends_capture_invalidates_insertion_and_send`、`permission_denied_reports_windows_action` 与 `hotkey_without_release_proof_is_not_available`；测语言、结束延时、模型状态实际生效，模拟失焦/撤销时不会产生第二次插入。运行当前宿主/NSH 测试先见失败。
- [ ] 扩展已有 owner/bridge、复用已有模型与权限打开入口、按矩阵落盘和回读；提供 Workbench 按住可验证的目标，不能安全验证的 Windows 快捷键状态明确不可用。润色/云端语音保留独立现有发送门，如无批准安全路径则禁用并标出具体差异。不为通过 UI 测试打开实机麦克风。
- [ ] 测试运行先用合成音频；有权限时做真实应用可见状态、拒绝/撤销、按住与释放验证。不以合成覆盖冒充实机音频。提交 `feat: align Workbench voice preferences and lifecycle`。

## 阶段 C：系统输入法落地与实机验收

### 任务 7：不含凭据的离线快照与刷新

**Files:** 创建 `platform-only/windows/offline-settings/` 小型共享 Windows crate（含 `Cargo.toml`、`src/lib.rs`）；接入 `platform-only/windows/{Cargo.toml,src/config.rs,src/host.rs,tsf/Cargo.toml,tsf/src/runtime.rs}`、两个 Windows 锁文件及依赖者 `nsh/desktop/Cargo.lock`；更新现有 typed `SettingsResult`。

**Produces:** `OfflineSettingsSnapshot` 只含显式版本、可排序代次、离线输入字段和已校验资源身份；`publish(root: &Path, snapshot: &OfflineSettingsSnapshot) -> Result<(), OfflineSettingsError>`，`load(root: &Path) -> Result<OfflineSettingsSnapshot, OfflineSettingsError>`。Workbench `SettingsResult` 分开给出持久化错误和系统发布状态；不把发布当作进程采用。

- [ ] 写 `publishes_no_keys_or_user_paths`、`publish_failure_keeps_previous_snapshot`、`retry_publishes_latest_saved_generation`、`active_tip_adopts_option_only_on_next_composition`。断言模拟写入失败不改旧文件、并发保存/重试不回写旧 generation、坏/未来版本不覆盖有效快照、缺省使用安全的版本默认值。跑 Windows 宿主和 TSF 先见失败。
- [ ] 固定用户根下的专用快照及单一写入规则；先落桌面配置，随后原子发布。读取和校验在非按键路径完成；运行时跨线程交接仅用 owned 数据，停止与 COM 生命周期配对；回调读已验证状态。发布失败的标签与重试进入设置 UI；启动/打开设置检查并补发最新已保存值，不得回显凭据。
- [ ] 运行共享 crate、宿主和 TSF，验证更新中的旧组合及退出卸载；提交 `feat: publish restricted settings to Windows TIP`。

### 任务 8：系统离线输入与候选呈现消费快照

**Files:** `platform-only/windows/tsf/src/{keys,l1,runtime,candidate,candidate_layout,candidate_popup}.rs` 及现存 `keys_tests.rs`、`l1_tests.rs`、`candidate_tests.rs`。

**Consumes:** 任务 7 的已验证组合代次和 `OfflineSettingsSnapshot`。

- [ ] 写 `scheme_change_preserves_inflight_raw_enter_once`、`configured_fuzzy_pagination_and_page_size_reach_candidate_frame`、`offline_punctuation_and_switch_keys_respect_target_gate`、`popup_respects_orientation_width_and_pinyin_without_stealing_focus`。覆盖全拼和七个方案，选中绝对索引、原码回车、无效目标无处理、候选 UI 关闭配对；先跑 TSF 见失败。
- [ ] 原有 TSF 规划和 L1 改为消费当前组合固定设置；复用 Core 输出 display/raw，避免自己切分或计算候选。接入简拼、标点、中英文切换、翻页键、模糊音、词窗拼音和方向；不自行读取宿主拼音或周边文本，只允许已验证自有编辑/绘制路径。保留 UIElement 销毁和焦点处理。
- [ ] 跑 TSF 及 COM 测试；以冻结组合、失焦再激活、无 UI 权限输入、窄屏候选为专项。提交 `feat: apply offline input settings inside TSF`。

### 任务 9：TSF 资源选择与离线补充候选

**Files:** `platform-only/windows/tsf/src/{dictionary,l1,runtime}.rs`、`dictionary_tests.rs`、`l1_tests.rs`；Windows `platform-only/windows/src/{dictionary_library,resources,host}.rs`；任务 7 共用 crate 的资源值类型。

**Consumes:** 已验证库 catalog 和资源身份；使用任务 8 统一 L1 取词，不造第二个候选引擎。

- [ ] 写 `enabled_offline_english_emoji_and_auxiliary_candidates_use_verified_resources`、`resource_change_waits_for_activation_cycle`、`failed_update_keeps_old_but_revoked_resource_blocks_new_drafts`。断言外部路径不能被装载、撤销不等下一次激活才停止使用、新资源未就绪绝不按键补加载。运行 TSF/宿主先见失败。
- [ ] 重用独立分发校验和已验证的基础、扩展、辅助配置以及英语/emoji 资源，允许同一周期持有不可变资源，撤销显式失效。任务 7 的发布带资源身份只引用宿主管理目录契约，不传任意路径。无合法资源则直通并诚实报告状态，不能伪造已生效。
- [ ] 全量宿主/TSF 测试；以新激活、卸载、资源错误/移除、隔离目录、线程退出做回归。提交 `feat: honor verified offline dictionaries in Windows TIP`。

### 任务 10：候选包十页对照及 Notepad/Edge 输入验收

**Files:** 修改任务 1 矩阵；新增 `docs/superpowers/verification/2026-11-25-windows-macos-preferences-parity.md`；使用 `nsh/desktop/scripts/{build-windows,build-windows-tsf-payload}.ps1` 及 `platform-only/windows/README.md` 的本机 QA 流程。

- [ ] 验证所有测试、包 revision 与哈希。`powershell -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows.ps1`；`powershell -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows-tsf-payload.ps1 -OutputDirectory <未存在的专用目录>`。按实际批准的 QA 签名流程核对内嵌签名件，不用旧目标缓存或裸自签 EXE 冒充可直接安装发行包。
- [ ] 用真实 macOS 参考和真实 Windows 窗口逐行核查 10 页，在 100%/150% 缩放、明/暗主题和最小/默认尺寸收截图、键盘顺序、读屏与持久化证据。缺 macOS 参考只报告源码对照，不关闭视觉 1:1。
- [ ] 获得必要安装/信任授权后，以实际加载候选 DLL 的 Notepad/Edge 各做 TSF 清单的 A/B 对照，含下次组合刷新、重启、词库重新激活、撤销、原码回车、失焦、密码/PIN/只读/未标记字段；不以 Workbench、合成回调或已有旧 DLL 证据代替。收据记录产品配置保存状态、DLL 路径/摘要与版本，不收原文或凭据。
- [ ] 报告各基准使用的样本量及 P50/P95/P99；按键处理 P95 ≤ 5 ms、L1 首次候选可见 P95 ≤ 20 ms，无实测不标达标。每行分别标注「NSH 已验」「TSF 已验」「平台差异」「未验/阻塞」。如仍有门槛未通过，不宣称 1:1 完成；提交实际取证结果 `docs: record Windows preferences parity evidence`。
