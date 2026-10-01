# F 批公开证据索引、历史产物整理与交付 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. 用户已选 Native：根代理顺序实施，最终安排一次 fresh-context 整分支审查。

**Goal:** 补齐 D/E 逐组配置、完整命令与 SHA 公开索引，完成欠账追溯和有证据保护的历史产物整理，并准备准确的远端交付内容。

**Architecture:** 在现有 Python 实验包中新增只读历史索引入口，复用 JSON 与哈希模块，按 D/E 证据格式分别提取。Markdown 导航由 JSON 明细生成，原始收据通过独立路径映射核验。产物整理采用清单驱动的隔离操作，远端发布独立记状态。

**Tech Stack:** Python 标准库、unittest、现有 lingxi_experiments、Rust workspace 工程门禁、Git worktree；不新增依赖。

**Spec:** `docs/superpowers/specs/2026-10-01-evidence-index-delivery-design.md`（已批准）。

## Global Constraints

- 产品参数、评分规则、引擎 API、学习格式及实验选参协议沿用已合入版本。F 不开展新一轮选参或质量修复。
- 原始 provenance、success、command、build 和学习表保持原字节。
- SHA 验证证明本地字节身份与记录一致，不能证明抗恶意伪造。
- 公开仓库只收公开代码、原创配置与技术元数据。原始语料、词库、学习表、二进制和受许可限制的逐词结果保持本地忽略。
- E 两项质量失败继续公开：历史全量 LCCC 全拼字符匹配少 1；LCCC 教学后的 wiki 开发跨域损失两方案均超过 0.4 个百分点。
- 两仓库分别提交。保留原 Git 历史，登记 `4fb2699` 分类偏差。
- 用途或来源无法确认的文件保持原位置；隔离移动不算磁盘空间释放。
- 文件上限 800 行，函数 50 行内，嵌套 ≤4 层；不引入系统 API、网络或第三方依赖到产品代码。
- 具体 push 或创建 PR 在交付内容可审阅后请求确认；本计划不授权远端合并 PR。

## Review Focus

1. 原命令含路径嵌入参数（例如 `--target-dir=…`），转换应保留参数结构，未知机器路径必须失败；Task 1 覆盖。
2. 同 SHA 的数据承担不同角色，或同一配置覆盖多个方案，索引应保留各组的角色、方案和实际参数；Task 2 覆盖。
3. 成功收据引用的文件后来被覆盖，必须发现失配，不能从最新文件重新计算 SHA 来掩盖；Task 3 覆盖。
4. 归档中同时有失败、重试和最终成功，覆盖计数只能来自显式最终选择，不能按目录名或 success 文件数量推断；Task 5 覆盖。
5. 清理候选存在硬链接或隔离后又有新写入，操作必须复核当前身份并中止冲突，不能删除变化后的文件；Task 7 覆盖。

---

## 文件与责任

所有相对路径以公开仓库为根，标注“父仓库”的文件除外。

| 文件 | 责任 |
|---|---|
| `tools/experiments/lingxi_experiments/evidence_paths.py` | 原路径、归档路径与公开符号根的映射及边界校验 |
| `…/evidence_models.py` | 索引结构、版本、ID、状态及字段验证 |
| `…/evidence_extract.py` | 通用收据、命令、输入与输出提取 |
| `…/evidence_d.py`、`…/evidence_e.py` | D/E 归档布局适配与覆盖清单 |
| `…/evidence_verify.py` | 公开索引/本地完整证据的只读核验 |
| `…/evidence_publish.py` | JSON、公开配置与 Markdown 的确定性输出 |
| `…/evidence_index.py` | 独立离线命令入口；不修改现有实验 CLI |
| `…/evidence_cleanup.py` | 候选登记、引用保护、隔离与恢复入口 |
| `tools/experiments/tests/test_evidence_*.py` | 原创临时证据固定件与具名回归 |
| `docs/eval/indexes/` | D/E JSON 与导航、公开配置、追溯和交付报告 |
| `data/f-sdd/` | 本地清单、路径映射、日志、账本、隔离文件；Git 忽略 |

复用 `json_io.load_json/sha256/verify_hash/write_json`。历史核验不调用 `provenance.load_build`，因为该函数要求当前 HEAD 与原构建来源一致。类型约定：`Index = dict`、`Group = dict`、`Roots = dict[str, pathlib.Path]`；所有输入通过字段校验后使用，错误抛出 ValueError 或 OSError，入口输出非零退出码和具名诊断。

## 执行准备

- [ ] 用 using-git-worktrees 创建 `evidence-index-delivery` 工作树；保存公开和父仓库 HEAD、tracked 状态、用户三个未跟踪文件 SHA、有效 base SHA。实际工作树路径写入账本。
- [ ] 创建执行账本及 `data/f-sdd/`，登记两仓库位置与共享的主检出证据根。预检 spec/plan 的接口、计数、公开边界和命令一致性。
- [ ] 全程使用批准的 executing-plans Native 循环；逐任务记录 BASE、测试、提交、裁决和错误成本。最终审查安排在所有任务完成后。

### Task 1: 路径映射和严格索引契约

**Files:** Create `evidence_paths.py`、`evidence_models.py`；Test `test_evidence_paths.py`、`test_evidence_models.py`（均在上表包/测试目录）。

**Interfaces:**

- Produces: `map_path(value: str, mappings: dict[str, Path], allowed_roots: tuple[Path, ...]) -> Path`。
- Produces: `public_argument(value: str, symbols: dict[str, str]) -> str`；按完整路径组件转换已登记根，支持独立路径参数和 `name=/path`，禁止猜测未知根。
- Produces: `validate_index(index: dict) -> None`；要求版本 1、顶层 spec §4 字段、唯一 group_id、合法状态、必需组字段和 64 位小写十六进制 SHA。

- [ ] **Step 1:** 写 `test_component_prefix_and_embedded_argument`：原 `/old/repo a/data/x` 映射到临时归档中的同文件；`--target-dir=/old/repo a/target` 转成 `--target-dir=${SOURCE}/target`；`/old/repository/x` 抛 ValueError。写 `test_reject_parent_and_symlink_escape`，以及缺字段/重复 ID/null 无理由的结构负例。
- [ ] **Step 2:** Run `python3 -m unittest discover -s tools/experiments/tests -p 'test_evidence_paths.py' -v`；Expected：新模块未实现导致失败，保存 RED。
- [ ] **Step 3:** 实现上述三个接口；使用最长的合法路径组件前缀；检查 resolve 后边界，符号根转换只处理字符串不执行命令。各组 null 必须有 `not_applicable` 字段解释对应字段。
- [ ] **Step 4:** Run `python3 -m unittest discover -s tools/experiments/tests -p 'test_evidence_*.py' -v`；Expected：新测试全部通过。
- [ ] **Step 5:** Commit 本任务明确文件，message `feat: define historical evidence paths and index contract`。

### Task 2: 原始记录提取与 D 适配

**Files:** Create `evidence_extract.py`、`evidence_d.py`；Test `test_evidence_extract.py`、`test_evidence_d.py`。

**Interfaces:**

- Consumes: Task 1 映射和字段校验；`json_io.load_json/sha256`。
- Produces: `extract_run(directory: Path, roots: Roots, mappings: dict[str, Path]) -> Group`；读原 provenance、command、success，保存原文件哈希及展开行为参数。
- Produces: `collect_d(archive: Path, repo: Path, mappings: dict[str, Path]) -> list[Group]`；显式最终选择 v3，旧版本与失败项单独列状态。

- [ ] **Step 1:** 写 `test_one_config_two_schemes_and_roles`：一个原配置产出 q/x 两组，group_id 不同、scheme 正确、原配置 SHA 相同；同字节数据各组角色不同仍保留角色。写 `test_generation_script_is_not_claimed_as_original_config`：脚本参数引用脚本 SHA，原配置字段 null 且说明 script-defined。
- [ ] **Step 2:** Run `python3 -m unittest discover -s tools/experiments/tests -p 'test_evidence_d.py' -v`；Expected：提取/适配接口未实现失败。
- [ ] **Step 3:** 实现接口。D 最终选择八组 `*-v3` 测量、六组 `neighbor-q/neighbor-x/fuzzy-v3-{1,2}` 生成、`fixture-v3` 12/150 子运行、构建及准备检查；计数与汇总/脚本交叉核对。公开字段只保存元数据和原创参数，不复制语料、解释轨迹或学习内容。
- [ ] **Step 4:** 对原创临时目录提取两次，断言结果一致且原目录全文件 SHA 未变；Run 本任务两测试文件；Expected：通过。
- [ ] **Step 5:** Commit `feat: extract D evidence with original run identities`。

### Task 3: 完整核验、公开表示与命令入口

**Files:** Create `evidence_verify.py`、`evidence_publish.py`、`evidence_index.py`；Test `test_evidence_verify.py`、`test_evidence_publish.py`；Modify `tools/experiments/README.md`。

**Interfaces:**

- Produces: `verify_index(index: Index, roots: Roots, *, scope: str) -> dict`；scope 仅 `public`/`full`，返回 `ok`、`missing`、`mismatches`、`coverage`；full 缺一个证据即 ok=false。
- Produces: `publish_index(index: Index, output: Path) -> None`；先验证、暂存再替换；原/公开配置与命令分别 SHA。
- Produces: `materialize_config(config: dict, roots: Roots, output: Path) -> Path`；仅替换已登记符号根，配置本身保留全部行为字段，输出到新的本地路径，未知符号或现有目标拒绝。
- Produces: `evidence_index.main(argv: list[str] | None = None) -> int`，子命令 `extract`、`verify` 和 `materialize`。extract 参数为 `--batch d|e --repo --archive --mapping --output`；verify 为 `--index --roots --scope public|full --report`；materialize 为 `--config --roots --output`。mapping/roots JSON 仅本地，不能发布机器绝对路径。

- [ ] **Step 1:** 写 `test_receipt_hash_beats_current_file_hash`：修改收据所引原文件后 full 返回 mismatch，不得用新 SHA 覆盖预期。写 `test_public_success_does_not_imply_full_success`：外部证据缺失时 public 成功、full missing 且 CLI 非零。
- [ ] **Step 2:** Run `python3 -m unittest discover -s tools/experiments/tests -p 'test_evidence_verify.py' -v`；Expected：未实现失败。
- [ ] **Step 3:** 实现核验/输出/入口；为 `test_distinct_raw_and_public_hashes`、`test_failed_publish_preserves_existing_output`、`test_materialize_preserves_values_and_rejects_unknown_root` 添加 RED→GREEN。materialize 只转换 JSON 路径字符串，不运行 shell、不展开未知环境变量；输入原/公开配置不变。Markdown 由 JSON 生成，包含参数顺序、符号根说明、可用性、materialize→新检出/新 build/新输出复跑步骤。输出目录以暂存包验证完成后替换；冲突不覆盖原输入或归档。
- [ ] **Step 4:** 在原创小词库临时 Git 检出测试复跑说明：按真实 CLI 参数生成新 build 与 run，核对收据；只做具名接线测试，不计性能。Run 全实验 unittest；Expected：通过，历史输入未变，README 新命令与 argparse 一致。
- [ ] **Step 5:** Commit `feat: verify and publish historical evidence indexes`。

### Task 4: 发布 D 逐组配置、命令和 SHA 索引

**Files:** Create `docs/eval/indexes/2026-09-30-d-evidence.json`、同名 `.md`、`configs/d/` 的公开配置；Modify `docs/eval/2026-09-30-evaluation-reproducibility.md`；本地 `data/f-sdd/d/`。

**Interfaces:** Consumes Task 3 `extract/verify`；产出 D coverage 报告及导航，供追溯与清理任务引用。

- [ ] **Step 1:** 登记主检出 D 归档根、原 worktree→归档/源码/二进制的明确映射，保存本地 `data/f-sdd/d/mapping.json` 和 `roots.json`；读取原 build/command 记录确定前缀，不从文件名推测。
- [ ] **Step 2:** Run `PYTHONPATH=tools/experiments python3 -m lingxi_experiments.evidence_index extract --batch d --repo . --archive "$LINGXI_MAIN/data/d-sdd" --mapping data/f-sdd/d/mapping.json --output docs/eval/indexes/2026-09-30-d-evidence.json`。`LINGXI_MAIN` 是账本登记的主检出绝对路径，仅用作环境变量。Expected：八组测量、六生成、12/150 控制链及准备/门禁均有证据定位。
- [ ] **Step 3:** Run `PYTHONPATH=tools/experiments python3 -m lingxi_experiments.evidence_index verify --index docs/eval/indexes/2026-09-30-d-evidence.json --roots data/f-sdd/d/roots.json --scope full --report data/f-sdd/d/verification.json`；Expected：ok=true，missing/mismatches 为空；36 行统计逐行映射。失败则保留诊断，解决提取或证据定位问题后重试，不改原收据。
- [ ] **Step 4:** 更新 D 报告链接和 Minor 处理证据，说明原记录本地忽略、公开索引可用性；只在覆盖和 full 通过后关闭该 Minor。
- [ ] **Step 5:** 检查公开配置无机器路径、语料或私有内容，Run 全实验 unittest 及 diff check；Commit `docs: publish D configuration command and hash index`。

### Task 5: E 适配与公开索引

**Files:** Create `evidence_e.py`、`test_evidence_e.py`、`docs/eval/indexes/2026-09-30-e-evidence.json`、同名 `.md`、`configs/e/`；Modify 四份 E 报告的索引导航（`docs/eval/2026-09-30-{parameter-scan,quality-gates,error-analysis,final-evaluation}.md`）；本地 `data/f-sdd/e/`。

**Interfaces:** Produces `collect_e(archive: Path, repo: Path, mappings: dict[str, Path]) -> list[Group]`；复用 Task 2/3 契约。Task 3 extract 的 e 分支到此接入，Task 3 阶段明确报 unsupported batch，不能空成功。

- [ ] **Step 1:** 写 `test_retry_not_counted_as_final_success`：失败、被替代及最终运行均保留，coverage 只计最终成功。写 `test_frozen_and_measured_sources_stay_distinct`：扫描源为 78b14e9…、测量源为 e944b2d…、文档源另列；original/current 140 不同身份。
- [ ] **Step 2:** Run `python3 -m unittest discover -s tools/experiments/tests -p 'test_evidence_e.py' -v`；Expected：未实现失败。
- [ ] **Step 3:** 实现 E 收据、矩阵及 harness 适配。逐组核对原脚本、配置、日志和 success；缺少独立 command.json 时引用原脚本+完整调用表示并说明来源，不伪造命令记录。4,320 起点按固定件/方案/场景/轮次追溯，各轮完整样本记录另引用。
- [ ] **Step 4:** Run 全实验 unittest；用与 Task 4 相同 extract/verify 命令，把 batch 改 e、输入改 `$LINGXI_MAIN/data/e-sdd`。Expected：214/152/14、68/40、两类 140、历史对照及性能/门禁覆盖与报告一致；full 核验通过。
- [ ] **Step 5:** 更新上述四份公开报告的实际存在链接；保留两项质量失败及默认回退。Commit `docs: publish E scan quality and performance evidence index`。

### Task 6: 公开技术追溯与私有欠账核对

**Files:** Create `docs/eval/indexes/2026-10-01-backlog-trace.md`；Modify `CLAUDE.md`；父仓库 `docs/decisions/2026-09-26-engine-backlog-audit.md`，Create `docs/decisions/2026-10-01-f-batch-results.md`。

**Interfaces:** Consumes D/E 已核验索引；产出清理任务引用的必要证据集合及状态清单。

- [ ] **Step 1:** 从历史审查留存、Git 提交和 spec 修订找回 H05/H06 所指正文；记录检索位置和结果。仅编号可用时保留“正文未恢复”，不能从当前代码猜测已解决。
- [ ] **Step 2:** 建公开问题→spec→提交→具名测试→实测追溯表；登记 `4fb2699` 分类偏差。父仓库保存 H 编号映射和未恢复状态，不把私有账本复制到公开仓库。
- [ ] **Step 3:** 核对全部相对链接及引用提交存在，D 索引 Minor 关闭有 full/coverage 证据；H11/H40 仍开放，iOS 真机和后续子项目停放项仍开放。文档核对无需新增重复实现的测试。
- [ ] **Step 4:** 公开、私有分别 diff check 和明确文件提交；messages 为 `docs: connect backlog fixes to verified evidence` 与 `docs: record F traceability and remaining gaps`。

### Task 7: 登记、隔离与核验历史产物

**Files:** Create `evidence_cleanup.py`、`test_evidence_cleanup.py`；Modify README；本地 `data/f-sdd/cleanup/`、`quarantine/`；公开整理摘要追加到 backlog-trace。

**Interfaces:**

- Produces: `inventory_candidates(repo: Path, candidates: list[Path], protected: set[Path]) -> dict`；每项含 bytes/SHA/用途/引用/重建入口/action，未知为 keep。
- Produces: `quarantine_candidates(manifest: dict, repo: Path, destination: Path) -> dict`；只执行已登记 quarantine，当前 SHA/尺寸/文件类型复核，拒绝硬链接或越界/符号链接候选；移动日志允许恢复。
- Produces: `restore_candidates(log: dict, repo: Path) -> None`；原位已占用则停止，不能覆盖新文件。
- Produces: 独立 `python3 -m lingxi_experiments.evidence_cleanup` 子命令 `inventory --repo --candidates --protected --output`、`quarantine --repo --manifest --destination --log`、`restore --repo --log`；不提供递归永久删除入口。

- [ ] **Step 1:** 写 `test_protected_reference_and_unknown_source_keep`：有效 base、唯一对照、收据引用不能隔离。写 `test_hardlink_or_changed_identity_aborts` 与 `test_restore_preserves_new_file`；Run 新文件 unittest，Expected：未实现失败。
- [ ] **Step 2:** 实现上述接口并通过测试；隔离成功 bytes 写入 quarantined，不写入 freed；副本/hash 未确认、重建入口未确认的项目保持 keep。
- [ ] **Step 3:** 先 full 核验 D/E；登记 `data/eval-tmp/`、`data/plan35/` 与 out 旧变体，提取未版本化脚本到 F 归档，核对版本化替代入口。有效 base/seed、语料/计数、D/E 和唯一历史对照保持。生成候选/保护清单，记录实际字节。
- [ ] **Step 4:** 在主检出执行上述 inventory/quarantine 接口；核对前后清单、base SHA 和用户三文件 SHA。再 full 核验 D/E；失败即停止并恢复已移动文件。永久清除只针对已证明可再生且无依赖的缓存，使用列明具体文件的原生命令并遵守环境授权；唯一证据不进入删除集合。
- [ ] **Step 5:** Run 全实验 unittest；公开摘要分列 freed/quarantined/kept 字节和未决用途。Commit `chore: organize historical artifacts with evidence safeguards`（仅工具和公开摘要入库）。

### Task 8: 最终门禁、整分支审查、归档与本地合入

**Files:** Create `docs/eval/indexes/2026-10-01-delivery.md`；Modify F 私有结果；本地 `data/f-sdd/gates/`、`ledger/`、`integration.json`。

- [ ] **Step 1:** Run 并分别归档 `cargo fmt --all --check`、`cargo clippy --all-targets --all-features -- -D warnings`、`cargo test --workspace`、`python3 -m unittest discover -s tools/experiments/tests -v`、`uv run --directory tools/corpus pytest -q`、`cargo llvm-cov --workspace --fail-under-lines 80`、`cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios`、`cargo audit` 和 `git diff --check`。Expected：退出 0、覆盖率 ≥80%；权限/网络失败按环境规则重试并保留原错误。
- [ ] **Step 2:** 保存最终 JSON/配置/归档保护及用户文件哈希核验，检查公开路径与许可边界。交付报告列最终代码身份、门禁身份、D/E 历史测量源、质量失败、清理结果和未恢复历史缺口；不宣称性能重测。
- [ ] **Step 3:** Commit `docs: record F verification and local delivery evidence`；运行 executing-plans 整分支最终审查：一名 fresh-context reviewer，最有能力模型，输入 spec/plan/BASE..HEAD/五项 Review Focus。按技能 regrade，Critical/Important 一次修补，每项 RED→GREEN，相关全套通过；Minor 如实登记。
- [ ] **Step 4:** F 记录先归档到主检出 `data/f-sdd/`，保留原目录映射与 manifest，逐项 SHA 或 checksum dry-run 无差异。对主检出作 `--ff-only` 合入，复验 Rust/实验 Python 与公开索引；若产品代码未改，不重复历史性能测量。
- [ ] **Step 5:** 私有结果写实际提交/验证/归档/质量未决状态并独立提交。确认归档和主检出通过后移除本批工作树和已合入分支；用户文件、有效 base 与必要证据哈希不变。

### Task 9: 核对远端并准备发布

**Files:** Modify delivery.md；本地 `data/f-sdd/remote/`；父仓库私有结果。

- [ ] **Step 1:** 只读获取两仓库 remote、远端 HEAD/目标分支最新提交及公开仓库已有 PR；需要网络/缓存权限时按环境规则申请。不能把旧 origin/main 当实时状态。父仓库远端信息只留私有。
- [ ] **Step 2:** 生成交付包：公开仓库目标、交付分支、远端基点→本地终点差异、准确提交集合、验证、质量失败、PR 标题/正文。私有决策提交另列，避免跨目录发布。
- [ ] **Step 3:** 交付包可审阅后请求具体 push/PR 确认；未获准时记“材料完成、远端待执行”，不阻塞已完成 F1–F5 的报告。发布确认不是前述计划审批的隐含结果。
- [ ] **Step 4:** 获准后推送明确的交付分支；创建或更新对应 PR，正文使用结构化工具参数或 body-file；不强推、不远端合并、不向他人发送消息。记录实际远端提交、PR 链接与结果，再分别提交必要的公开/私有状态文档；后续文档需交付时也按已批准范围处理。

## 自审与交付要求

- Spec §1–4 对应 Tasks 1–3；§5 对应 Tasks 4–5；§6 对应 Tasks 1–5；§7 对应 Task 6；§8 对应 Task 7；§9–10 对应 Tasks 8–9；§11 的成本逐项保留在账本和最终答复。
- 2026-10-01 自审：接口名和 CLI 参数已统一；五项 Review Focus 均有具名测试；当前实验工具未被历史提取调用；F 的远端授权与完成状态明确分开。
- 实施最终答复列 F1–F6 实际状态、公共提交、索引入口、清理释放与隔离字节、工程检查、所有执行裁决及成本、递延 Minor 与历史缺口。索引完成不代表 E 全部质量门槛通过。
