# macOS Track B/C G0 工程契约/实施计划批准

记录日期：2026-10-12（宿主本地日期）。

本决定在前置设计批准（`docs/decisions/2026-10-12-macos-track-bc-design-approval.md`）之上，记录用户对 G0 工程契约与实施计划（9 任务工程文件）的批准，并冻结实际审阅版本的逐文件 SHA 作为后续实施基线。

## 用户审阅与批准范围

- 用户在前置设计批准后，审阅了 G0 工程契约（`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`）与实施计划（`docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md`）的完整文本，连同产品稿（`docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md`）与三轮独立复核记录（`docs/superpowers/reviews/2026-10-12-track-bc-contract-review.md`），明确回复批准 G0 工程契约/计划。
- 批准范围包含按计划执行的 9 个任务的工程文件（Task 1–9）落入既定的工程门禁与子项目顺序内：受控 mock 接入、本地测试、debug FFI 重建、manifest 链接、bootstrap 提交、独立 review 与隔离证据采集。
- 不属于本批准范围、仍需另行用户 checkpoint：
  - 真实 Apple Foundation Models 平台测量与 Apple FM/IMK/TextEditG4 等平台验收；
  - 真实 Wokey 服务端的正式隐私合规与生产凭据；
  - 真实 release 重建、装机交付、main 合入、宿主启动/停止、输入源切换；
  - 真实 G4 TextEdit Apply 在宿主外应用的写回启用。
- 工程预算、质量阈值、内存/性能与延迟数据在本批准中**仅作为可执行的工程门槛**列入计划；批准门槛不等于已实测达标，未在本文后续标"已通过"或同义宣称。

## 冻结版本与逐文件 SHA-256

下列 SHA-256 与第三方复核记录（`docs/superpowers/reviews/2026-10-12-track-bc-contract-review.md`，最终轮 APPROVE_FOR_USER_REVIEW）所记录值一致，作为唯一获准的 G0 基线。后续实施只能从该冻结版本起算，孤立 worktree 必须能从该冻结 commit 读取全部合同，不得以旧工作区 untracked 文档替代。

| 文件 | SHA-256 | 行/字节 |
|---|---|---|
| `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md` | `0bbbe92b283de3488ebdc4403bba2f507fc971ada0d6fb33201d8f10d2de4fef` | 439 行 |
| `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` | `6ac17328c8316036ad6dce87414c571349f6a07df3c01a577bdb9a71cce7ed69` | 688 行 / 63585 bytes |
| `docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md` | `9cde0ca1bff47e20e8fb2582b84fe2045afa9cdf5e693e40cb72c2a37dd87c4f` | 294 行 / 57227 bytes |
| `docs/superpowers/reviews/2026-10-12-track-bc-contract-review.md` | （按 review 文档当时冻结） | 95 行 |
| `docs/decisions/2026-10-12-macos-track-bc-design-approval.md` | `be99e0d4eebba1fe5b170dff5eb24cf35f82165efee57d6e2feeb53e20cc6660` | 9 行（前置设计批准） |

工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`；分支：`impl/macos-native-panel-ui`；基线 commit：`7d4db06fc8d477d77fb950bb960614c5e1488357`。

## 授权与禁用

- 授权（仅在 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout` 隔离 worktree，按 plan Task 1–9 的具体范围执行）：
  - 写入 `core/crates/{ai,ffi}` 与 `apple/macos` 的工程文件，按 plan §"Files:" 列表执行 modify/create；
  - 重建 debug FFI、记录 archive 与全部 Swift 链接输入 SHA，按 §11.4 验证 `LINGXI_FFI_ARCHIVE`；
  - 提交受控 mock 测试与本地 cargo/swift test 验证；
  - 采集并落盘 `.local/track-bc/` 与 `.superpowers/sdd/2026-10-12-macos-track-bc-ai/` 内不被 git 跟踪的本地证据。
- 禁用（不在本批准范围，需另行用户 checkpoint）：
  - 修改根 `/Volumes/TBU4/Workspace/Lingxi`，改既有导航预算、封存实验或 main/install/native checkpoint；
  - 自动合入 main、安装、真实输入源切换、宿主启动/停止、真实 release 重建；
  - 真实 Apple Foundation Models 平台测量、真实 Wokey 服务端请求、TextEdit G4 Apply 的启用；
  - 冒称本批准已包含真实平台/质量/性能/隐私/交付验收；预算与质量阈值未经实测不得称作已通过。

## 复核、边界与证据

- 复核证据：`docs/superpowers/reviews/2026-10-12-track-bc-contract-review.md` 三轮（REQUEST_CHANGES×2 + 最终轮 APPROVE_FOR_USER_REVIEW），最终 delta 复核 `9b339006-4045-414` 闭合；不冒称该 delta 复核重新全文审过全部材料，也不把短答复当作代码验收。
- 边界证据：`.local/track-bc-plan/root-before.json`（root HEAD/index/status/working/staged diff 全部与指纹一致）、`.local/track-bc/g0-final-review-boundary.json`（root_head `cb66973e…`、root_index_sha256 `72b447c2…`、approved_proof_sha256 `5a37a736…` 在根与 `/Volumes/TBU4/Workspace/Lingxi-all-todos-closeout` 中均未变）、`GIT_OPTIONAL_LOCKS=0` 复核。delivery HEAD 仍 `7d4db06f…`，tracked modifications 为 0。
- 旧审批状态：之前同分支的 design-approval 文档保留为前置快照，本记录在其之上建立 G0 工程契约/计划的版本授权；不重写、不改字节。
- 仍待用户决定的门禁（不属于本批准）：真实 Apple FM、IMK、TextEdit G4 写回、Wokey 服务端正式隐私、release/install/main 合入、宿主启动/停止、输入源切换。

## 下一步

1. 在本工作树按精确路径 `git add` 并 commit 本批准记录、product spec、contract、plan、design-approval 决定、review 记录共 6 份文档，提交消息 `docs: freeze approved macos track bc contracts`（无署名行）。
2. 由 SDD ledger 在 `.superpowers/sdd/2026-10-12-macos-track-bc-ai/progress.md` 仅记录 freeze commit、授权/禁用、任务状态 not started 与本轮运行时限制；不冒称已 AI 验收，不修改既有 ledger。
3. 任何 Task 1 的 `git add` 必须严格按 plan Task 1 §"Files:" 列表，不超出、不带入其它差异；每 Task commit 独立、保留可复现 SHA。
