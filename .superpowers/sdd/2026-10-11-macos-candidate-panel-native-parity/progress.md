# SDD ledger — plan: docs/superpowers/plans/2026-10-11-macos-candidate-panel-native-parity.md

## 执行边界与身份

- Worktree: `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`，branch `impl/macos-nav-bundle-closeout`。
- Plan/spec base: `c933a49`。仅 UI 视觉 unknown 豁免；#28 与 main/install 门未关闭。
- Baseline agent: `2c4b06f9-b534-4d3`，只读跟踪文件，guard 下全量 Swift 测试；结束前不派产品写入者。
- 根工作树保护证据 `.local/native-ui-boundary.json`。根 index SHA256 `6af7d16e3a530c7fc29ac9009ba8af04ead301eda942e940e1dcdc1a01fd07b0`。

## Preflight：任务自身一致性

| Task | 检查结果与裁决 |
|---|---|
| 1 | 字段、宽度、偏好窗口与尺寸测试一致；组合边界测试应验证现有真实组合状态，不为测试另造 production 状态机。 |
| 2 | 新 normalize 参数影响既有调用者；需要更新所有编译引用，旧重载如保留必须推导 hasCandidates 的限制并报告，不能静默以 hasComposition 冒充候选可用。 |
| 3 | Files 列表遗漏 InputController.swift，但接 toggle 是明确实施步骤；允许此接线。 |
| 4 | Files 中部分裸文件名只表示 CandidatePanelController 模块；按绝对 worktree 路径实施。Packing 随收展变化失效所有旧 geometry/payload。 |
| 5 | 验包命令无参数无法检查包；应先构建，再根据脚本实际接口传 bundle/header 路径验证。已安装老包不是新 UI 证据。 |

## Preflight：共享接口/文件

| Pair | Produces → consumes / 文件 | 结果 |
|---|---|---|
| 1/2 | InputController.swift、panel composition/session状态 | 串行；偏好组合边界与候选可用镜像独立。 |
| 1/3 | showPinyinInPanel、默认宽、CandidatePanelController.swift | 串行；默认无拼音不留辅助行空间，显示偏好 true 为额外行。 |
| 1/4 | CandidateLayout.swift 的宽与偏好、panel/controller | 串行；宽=398仅缺失key，显式存储宽不得改。 |
| 1/5 | 偏好入口/高度 | 测试+后续人工，不能用界面截图替代组合状态检查。 |
| 2/3 | directive消费、InputController.swift、CandidateGeometry.swift | 串行；chevron toggle不等价于expanded下[`行移动，需直接收起helper。 |
| 2/4 | 接受候选状态、layoutRevision、InputController.swift、CandidateGeometry.swift | 串行；stale事件消费但不得提交或跨FFI process。 |
| 2/5 | 修饰键/候选态与无候选态 | 保留真实客户端人工checkpoint，单测不代替。 |
| 3/4 | CandidatePanelLayout/hit/theme、CandidateGeometry.swift、panel | 串行；control/footer不进入CandidateSelectionPayload。 |
| 3/5 | 所有视觉角色、AX/hit | 差异报告不自造passing阈值。 |
| 4/5 | span行边界/编号/导航/45上限 | 全量功能与既有性能门，不重采封存once。 |

Ruling: Task 3允许修改InputController.swift以实现计划明文指定toggle回调 — 否则回调无法接线 — 错误代价为小范围接线回退。
Ruling: Task 5先构建再按脚本实际CLI验包，不执行无参数verify命令当作通过 — 验证必须检查新产物 — 错误代价为重新构建/校验，绝不授予安装或main通行。
Ruling: 全部任务串行实施，基线结束前不写产品文件 — 共享Swift构建输入与控制器文件需要稳定 — 代价为等待一次基线测试。

## Task states

Baseline: complete — c933a49, 282 tests (279 passed, 3 existing gated skips), 0 failures. Log SHA256 5abda14ee8eea3381c32db69c7e9cd2a24649ceedf8eeab43e8f61d0755e3d99; report `.local/native-ui-baseline/report.md` recovered after runtime returned Agent not found.
Task 1: completed — BASE c933a49, implementer a180a804-1e31-4c9 (t8star/gpt-6.1-sol)，接续 fd8c18b6-7869-4e2 的未提交实现；原代理因 ssopen API error (403) local:insufficient_quota 退出，非代码失败。接续完成提交 cb66973ed4d57d64524ca6d83dcb06f94fe82dd6，主代理核对 HEAD/diff5文件/clean；GREEN24/0；full日志独立解析为289/0/3（作者288漏单数1 test）。报告路径错误与计数已纠正。review d21463ca-1c08-4cd (deepseek/deepseek-v4-pro) 0tooluses即402 Insufficient Balance；已换 262e69ac-0dae-469 (t8star/claude-sonnet-5-5) 只读审查；review 262e69ac-0dae-469已APPROVED，无Critical/Important；Minor为markedText未出现在diff但实际Pending/Raw排除committed单测覆盖，非阻塞。主代理更正review报告错误模型署名为实际t8star/claude-sonnet-5-5。Task1已验收，真实IMK/menu交互留Task5。
Branch isolation: 发现根树与交付worktree共享 impl/macos-nav-bundle-closeout ref，导致交付提交把root HEAD从c933a49同步到cb66973（index SHA2566af7d16e3a530c7fc29ac9009ba8af04ead301eda942e940e1dcdc1a01fd07b0未变）。为防后续ref副作用，已仅在交付worktree switch -c impl/macos-native-panel-ui，HEAD仍cb66973；根树保留原分支/HEAD，不reset或改index，main未merge。

Task 2: blocked-incomplete — implementer11b4ba87-b6aa-480触及24turn/37tools，留下3个未提交文件，尚未GREEN。失败日志test-run-2-normalizer-green.log实际是接口迁移未完的RED（InputController.swift:281 missing argument for parameter 'hasCandidates' in call）；后续该caller已改，但无新PASS。checkpoint为.local/native-ui-task-2/task-2-checkpoint-turn8.md，非task-2-report.md。Todo#44定向补齐，#40等待技术阻塞解除及独立review。恢复代理88af98ac-ceab-408，t8star/gpt-6.1-sol medium/18turn，fresh context从3文件检查点接手。Lead实际发现consumes缺参、handlePanelDirective仍返回状态变化布尔、resetEngine/openPreferences/applyNavigation未更新candidate镜像；已给具体代码路径、consumer语义与旧client/临时geometry隐藏区别，不作无依据重试。
Recovery 88af98ac-ceab-408触及18turn/31tools，未测试或提交，报告误把root的旧Task1 staged状态当交付树；实际7个Task2文件编辑绝对路径正确，但相对bash命令误跑root（不作证据）。Root HEAD cb66973/index6af7d16e3a530c7fc29ac9009ba8af04ead301eda942e940e1dcdc1a01fd07b0仍未变。主代理绝对package-path实测恢复log-absolute-01缺测试callerhasCandidates；一行补后absolute-02暴露openPreferences捕获self跨MainActor错误；将mirrorclear放hostContext.sync解除；absolute-03能编译，PanelControllerLifecycle9tests12assertionfail。不是GREEN。
Opus只读判决确认consumer/action解耦最小方案：handle候选镜像true后只返回true；nil/stale visible无动作；删除apply无条件mirror覆写；geometryhide保留组合；panel程序化expand/collapse与消费条件分开。已交1ad384a1-88af-4bf (Sonnet低thinking/16turn)，含接入生产的minimal纯decision helper和全矩阵测试，所有git/Swift/文件路径必须绝对。该代理未完成测试/提交，后续ssopen/gpt-6-astra在任何工具前因403 `user quota is not enough`退出，非代码失败；已换t8star/gpt-6.1-sol恢复代理79ce0e3a-d399-4fd。
BASE cb66973ed4d57d64524ca6d83dcb06f94fe82dd6，implementer 11b4ba87-b6aa-480 (t8star/claude-sonnet-5-5)，branch impl/macos-native-panel-ui。短brief修正无候选ASCII通用Char等价测试陷阱：reserved-bracket维持passthrough；真实全角标点所有权留Task5，不由单测追认。
Ruling: 偏好窗口隐藏候选时保留尚未结束组合的偏好快照/isComposing，但失效geometry与AX；真正组合结束继续按原hide复位 — 原hide()令isComposing=false会让下一次同组合update提前读新偏好，与下一组合生效冲突 — 错误代价为本组合显示偏好短暂延迟，需组合边界回归；已steer实现者补RED覆盖。
Task 2: GREEN — implementation completed in the current diff; focused final 122 PanelGeometry + 64 Navigation + 43 KeyEventNormalizer, all 0 failures; full suite 292/0/3 existing gated skips. Report `.superpowers/sdd/2026-10-11-macos-candidate-panel-native-parity/task-2-report.md`; logs `.local/native-ui-task-2/focused-final.log` and `recovery-full-after-turn-limit.log`. Independent review findings were dispositioned in the report; pending commit `feat: consume bracket keys only with candidates`.
Task 3: complete — Collapsed panel native-like visual implementation. Modified CandidateTheme (candidateFont/numberFont/footerFont separation), StableNumberMetrics (digits-only labels, no period), CandidateListView drawing (9pt monospace numbers, 398×29 size, chevron hit region), CollapsedPanelVisualTests. Test font mismatch fixed: StableNumberColumnTotalTests now uses numberFont for number column expectations. GREEN: focused 131 PanelGeometry + 64 Navigation, all 0 failures. Report `.superpowers/sdd/2026-10-11-macos-candidate-panel-native-parity/task-3-report.md`; log `.local/native-ui-task-3/green-final.log`. Pending commit `feat: draw native-like collapsed candidate panel`.
Task 4: pending — Task 3 review prerequisite
Task 5: pending — Task 4 review prerequisite; install requires valid current authorization

Worktree cleanup phase 1 (user approved): read-only inventory recorded 49 registered worktrees, 9 dirty, 10 HEADs ancestor of main; removed only three clean in-main directories (`Lingxi-macos-candidate-navigation-design`, `Lingxi-main-merge`, `Lingxi-nav-runner-adapter`). Branch refs retained; no deletion/merge/reset/root mutation. Manifests: `.local/worktree-audit/cleanup-batch-01-pre.json`, `.local/worktree-audit/inventory-after-batch-01.json`. Root index SHA256 remains `6af7d16e3a530c7fc29ac9009ba8af04ead301eda942e940e1dcdc1a01fd07b0`; root HEAD remains `cb66973ed4d57d64524ca6d83dcb06f94fe82dd6`.
