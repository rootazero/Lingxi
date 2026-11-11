# Local Context Delivery Acceptance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 核验已有固定资源，产出并验证真实携带25M模型的macOS签名开发包，关闭非安装交付链缺口，明确区分离线证据、UI控制测量和仍待授权的实机验收。

**Architecture:** 复用已经合入main的唯一Scheduler、原生scorer、既有打包脚本与资源验证器，不重新设计模型或评分。资源在新worktree内显式离线materialize，原始证据只读；安装和live IMK另设授权边界。原则上这是资源/构建/验证任务，只有真实失败证明需要时才修改最小第一方代码。

**Tech Stack:** Rust workspace + guarded Cargo; Swift 6 / Swift Testing; official ORT1.24.2 CPU; Python3 `-I`; existing macOS Mach-O/codesign/resource/receipt gates.

**Spec:** `docs/superpowers/specs/2026-11-10-local-context-reranker-design.md` §§3、8.1、8.3及2026-11-11打包修订。接手上下文：`docs/superpowers/plans/2026-11-11-local-context-delivery-acceptance-prompt.md`。

## Global Constraints

- 实现基点：`3091725041e350fe657df4332413726b9a2c4a6c`，已本地ff-only合入main；旧七任务及两项终审打包修复均已完成。不要重新实施Tasks1–7。
- 新会话从main核对状态，再用原生worktree工具建立新的隔离工作区；不要复活已删除的旧worktree，不修改其他会话的worktree。
- 模型固定25M/8x448/rerank-v2，图SHA `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f`；ORT1.24.2/build3ba85bd/CPU/intra-op1/ORT_ENABLE_ALL。完整pins以仓库 `apple/macos/Resources/LocalContextModel/manifest.json` 为准。
- `local-context-v1`不变：严格合法候选Top12后同字长过滤、不补足；原首选1–4 scalar；自产上下文末64 scalar；双臂sum(log-prob)、beta0、全竞争者margin≥2.0、相对空上文偏好增益>0。不改词库补绿，不调阈值。
- final163条已且仅已评分一次。不得为本计划、smoke、覆盖率、重建、review或性能重跑final；LCCC test不解封；原四份eval JSON/manifest保持字节不变。普通测试清除所有FINAL/REPLAY/PERF opt-in，Task3仅对明确选择的UI控制测量设置其必要变量。
- L1永远独立、AI不进Track A。只在用户显式启用 `ai_master_enabled && l2_enabled && provider=local` 时准入；profile已通过不等于L2默认开启，缺失模型只保留L1，不转FM/cloud。
- Rust不联网、不读时钟、不起线程；Cargo含fmt从新worktree的 `core/` 经 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo ...`。正式build脚本使用既有dual-wrap、双锁和4GiB guard；缺guard停止，不造弱替代。
- 原始上下文、候选、分数只留本机忽略目录；不入Git、不发外部服务/Artifact/remote reviewer，不记录凭据。密码/安全输入拒绝AI；不读宿主整篇文档或剪贴板。
- GPL本地参考仓库只参考文档/资源身份，不复制、移植、链接或执行其实现/脚本。权重Apache-2.0与ORT MIT/ThirdPartyNotices原字节随包。
- 资源准备只用显式参数、固定只读目录。禁止自动cache/cwd发现、运行时下载、伪造receipt、降低40MiB生产门槛、放宽签名/精确资源白名单/seal或使用不匹配的 `--no-build`。
- 本计划默认不安装、不替换已安装bundle、不发pkg/DMG、不push/merge。不把上一会话Git收尾授权外推为新会话安装/发布授权。阶段提交仅在新会话明确获准时执行，代码提交前 `/verify`；无署名行。
- 新增Swift用Swift Testing；可以扩展既有XCTest案例但不新建XCTest案例。新Python测试用pytest。业务逻辑改动TDD、覆盖率≥80%；供应商二进制不算第一方覆盖率。

## Review Focus

1. 主checkout资源存在但新worktree没有：只从核验来源显式复制，不能悄悄使用别的base或符号链接到可变资源（Task1）。
2. notice-only目录与完整模型目录混淆：两种包的精确inventory、许可和模型可用性必须不同（Task2）。
3. 字节正确但资源未封入签名或旧receipt：真实签名包严格验证；篡改的临时副本必须拒绝（Task2）。
4. UI测量受secure-input/GUI环境影响、harness未接AI：具名阻塞并保留负面结果，不把控制组draw-submit冒充live IMK或native L2延迟（Task3）。
5. 普通回归或交付review误启final/scoring入口：显式环境清理、检查具名skip与四份冻结hash；不由归档脚本重放历史（Task4）。

---

## File Structure / Deliverables

- Read-only：批准spec、旧实施plan、四份冻结eval、资源manifest、打包/验证脚本与现有测试。
- Ignored only：新worktree的 `core/data/out/`、`core/data/levels/`、`apple/macos/.build/local-context-model/`、`apple/macos/dist/local-context-acceptance/`、`.superpowers/sdd/local-context-delivery-acceptance/`。
- Create：`docs/eval/2026-11-11-local-context-delivery-acceptance.md`，仅元数据、命令、hash、结果、限制，不含第三方原始候选或用户输入。若执行日不同，新建实际执行日文件并更新本计划指针，禁止伪造日期或覆写既有报告。
- Conditional modifications only：`apple/macos/Scripts/{prepare-local-context-model.py,build-input-method.sh,verify-navigation-bundle.sh}`及对应Swift Testing测试。先证明具体失败、核对spec、写RED；不预设有产品缺陷，不借机重构。
- 原存档：`/Volumes/TBU/Workspace/Lingxi-local-context-handoff-2026-11-11`。不得覆盖或删除，inventory中的历史路径不改写。

### Task 1: Verified offline inputs in a fresh worktree

**Files:** Read `core/{CLAUDE.md,dictionaries.toml,Makefile}`、`docs/{architecture/platform-boundary.md,governance/dictionary-management.md,governance/licensing-redlines.md,data/base-lx-recipe.md}`；创建上述忽略数据目录和本地 `resource-intake.json`。

**Interfaces:**
- Consumes：接手prompt列出的主checkout九项out资源与两项levels资源；归档的八文件模型；仓库固定manifest。
- Produces：不可覆写的本机 `resource-intake.json`，逐项记录source/destination、bytes、SHA256、构建/许可来源及接受/阻塞原因；供Task2直接使用的显式模型目录和完整词库目录。

- [ ] **Step 1: 核对入口。** 先读prompt/spec/本计划，再执行 `git status --short`、`git rev-parse HEAD`、`git worktree list`。记录main包含30917250；新建worktree并验证数据/证据/产物目录被忽略。缺失、脏状态或并发更新不得覆盖。
- [ ] **Step 2: 检查guard与归档身份。** 对照prompt的两个guard hash、归档SHA、inventory SHA、四份eval SHA。先只读验证；不因为 `/tmp` 缺文件就执行测试壳中的临时弱stub。
- [ ] **Step 3: 核对资源出处。** 主checkout九项资源及levels存在不是完整provenance证明；从registry、recipe、现有NOTICE/构建记录确认所需版本、许可与共享资源契约。base/domain必须分别匹配 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`、`f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`。不符则停止该交付，不重建另一套词库来保持旧准确率结论。
- [ ] **Step 4: 显式materialize。** 来源通过后，仅复制所需out/levels到新worktree，逐字节hash对账，不用共享可变symlink、不改主checkout。模型用已有preparer `--copy ARCHIVE_MODEL NEW_MODEL_DIR`；目标必须新建，不能覆写。
- [ ] **Step 5: 验证输入。** 从worktree根运行 `python3 -I apple/macos/Scripts/prepare-local-context-model.py --verify apple/macos/.build/local-context-model`；预期exit0且八项固定inventory。记录所有资源与源码commit/hash。这里只做hash/copy，不调用ORT推理。
- [ ] **Step 6: 检查点。** 保存intake和命令日志到本机忽略目录；若没有代码改动，不虚构TDD RED。来源不全的资源具名BLOCKED，不降低build gate。允许执行下一任务的条件是输入身份和契约均有证据。

### Task 2: Real fixed-model signed development bundle

**Files:** Existing `apple/macos/Scripts/{build-input-method.sh,prepare-local-context-model.py,verify-navigation-bundle.sh}`；Test `apple/macos/Tests/NavigationTests/{LocalContextPackagingTests.swift,BundleCompatibilityTests.swift}`；输出仅进入忽略dist及本地日志。

**Interfaces:**
- Consumes：Task1核验后的模型目录和worktree内 `core/data/out` / levels。
- Produces：真实 `Lingxi.app`、自带 `Contents/Resources/navigation-build.json`、签名/seal/资源验证日志与hash；不是可安装许可或生产release receipt。

- [ ] **Step 1: 跑真实资源copy/hash测试。** 清除FINAL/REPLAY/PERF及 `LINGXI_LOCAL_CONTEXT_MODEL_DIR` 等不相干opt-in，仅设置 `LINGXI_PACKAGING_MODEL_DIR="$PWD/apple/macos/.build/local-context-model"`：
  `swift test --package-path apple/macos --disable-automatic-resolution --filter 'LocalContextPackagingTests|BundleCompatibilityTests'`。
  预期 `actualPinnedModelPackagePassesWithoutInference`实际执行通过，不是skip；已有notice-only、missing/corrupt/unknown/signature拒绝用例通过。该测试不推理。
- [ ] **Step 2: 正常构建，不复用来历不明二进制。** 从新worktree根，以全新忽略dist运行：

  ```bash
  bash apple/macos/Scripts/build-input-method.sh \
    --app-only \
    --dist "$PWD/apple/macos/dist/local-context-acceptance" \
    --full-dictionaries "$PWD/core/data/out" \
    --local-context-model "$PWD/apple/macos/.build/local-context-model"
  ```

  保持源码clean；若有经审查的未提交必要修复，spec允许开发包显式加 `--allow-dirty`，报告dirty状态，仍不能安装/发布。不得加 `--no-sign`/不匹配的 `--no-build` 或绕过build内最终verifier。缺离线依赖则具名阻塞，不自动换runtime/网络下载。
- [ ] **Step 3: 验证真实产物。** 对新产物执行：

  ```bash
  codesign --verify --deep --strict apple/macos/dist/local-context-acceptance/Lingxi.app
  bash apple/macos/Scripts/verify-navigation-bundle.sh \
    --bundle "$PWD/apple/macos/dist/local-context-acceptance/Lingxi.app" \
    --manifest "$PWD/apple/macos/dist/local-context-acceptance/Lingxi.app/Contents/Resources/navigation-build.json" \
    --repo-root "$PWD" --archive "$PWD/core/target/release/libffi.a"
  ```

  要求exit0、符号/提交树/header/archive/binary身份一致、base/domain/辅助资源/八个模型文件/两份ORT notice的固定hash均匹配。记录签名性质为ad-hoc开发签名，不称Developer ID/notarization。
- [ ] **Step 4: 保留生产原包，仅损坏临时副本。** 在新的忽略临时目录复制产物，改单个模型字节或删一个notice，再运行同一strict签名/资源验证，预期非0；不得对损坏副本重新签名后冒充原receipt。现有参数化测试继续覆盖未知相邻文件与自报hash伪造，不另造生产注入旗标。
- [ ] **Step 5: 真失败才修。** 若发现第一方实现缺陷：保存原RED、定位owning boundary、必要设计变更先修spec，再在Swift Testing写对应失败用例、最小修复、GREEN及相关全量回归。已有测试通过时不为了仪式写新测试或改实现。
- [ ] **Step 6: 交付检查点。** 保存真实bundle/manifest/archive的hash和命令日志到本机；不提交二进制/原始模型/原始候选，不运行安装，不把toy Mach-O测试通过替代真实开发包证据。

### Task 3: Reuse the existing UI latency control, without claiming live AI acceptance

**Files:** Read `apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift`、`docs/superpowers/plans/2026-10-27-key-handler-latency-{optimization,long-run-failure}-verification.md`；输出新的忽略 `ui-l1-control.json` 和日志。

**Interfaces:**
- Consumes：Task2正常重建的release FFI与Task1资源；当前GUI/secure-input状态。
- Produces：分全拼/小鹤双拼、横/竖布局的现有L1控制组P50/P95/P99、样本数、设备/OS/secure状态；明确不含真实IMK IPC/扫描显示或native L2最终可见延迟。

- [ ] **Step 1: 核对harness当前契约。** 它明确 `ai = disabled; no provider attached`；只测同步InputController和AppKit draw-submit，不能测本模型或host完整链。当前还要求 `LINGXI_UI_PERF_EMOJI`，不要照旧文档漏传。记录 `SecureInputState.isSecure() == false`；若当前安全输入/GUI不可用，报告环境阻塞，不擅自关闭应用/改系统输入源。
- [ ] **Step 2: 仅显式运行该控制组。** 清除final/replay/其他perf/model opt-in后设置下列值，输出必须新建：

  ```bash
  LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a" \
  LINGXI_UI_PERF=1 \
  LINGXI_UI_PERF_DICT="$PWD/core/data/out/base.lx" \
  LINGXI_UI_PERF_ENGLISH="$PWD/core/data/out/english-words.tsv" \
  LINGXI_UI_PERF_EMOJI="$PWD/core/data/out/emoji-annotations.tsv" \
  LINGXI_UI_PERF_REPORT="$PWD/.superpowers/sdd/local-context-delivery-acceptance/ui-l1-control.json" \
  LINGXI_UI_PERF_SAMPLES=250 \
  swift test -c release --package-path apple/macos --disable-automatic-resolution \
    --filter MixedInputUILatencyTests
  ```

- [ ] **Step 3: 按实际边界统计。** 每组P50/P95/P99及完整sample counts都保留；当前预算handler P95≤5ms、首次候选P95≤20ms。旧2026-10-27控制报告handler曾不达标，不能假设现在会绿、也不能把修复旧控制性能扩成此次架构重写。记录失败组和raw测量metadata，资源与输入边界变化不作跨版本因果结论。
- [ ] **Step 4: 记录尚未测得的量。** native L2按键到最终可见、live IMK端到端、模型独占内存仍标unmeasured。RSS/footprint包含测试宿主的值不能命名model-only。此任务不重跑旧Task6性能或final、不新造测量框架；发现测量缺口作为后续独立授权/协议的输入。

### Task 4: Close non-install delivery evidence and hand off the live gate

**Files:** Create aggregate-only delivery report；更新本计划checkbox和结果指针；read-only复核原四份eval、manifest、打包产物和本机日志。

**Interfaces:**
- Consumes：Tasks1–3记录、真实产物、原封存证据。
- Produces：明确的DONE_WITH_CONCERNS或BLOCKED报告、未完成live验收列表与所需授权；不产生新的模型准入结论。

- [ ] **Step 1: 普通回归。** 取消所有测量/model/final/replay opt-in，运行guarded `cargo fmt --all --check`、`cargo clippy --all-targets --all-features --locked --offline -- -D warnings`、`cargo test --workspace --locked --offline`；普通 `swift test --package-path apple/macos --disable-automatic-resolution`；`bash apple/macos/Scripts/test-build-install-gates.sh`。记录实际pass/fail/skip；新worktree资源存在时skip数可能不同，不硬编码上一会话数量。
- [ ] **Step 2: 冻结保护。** 对四份原eval文件复核prompt中的SHA；检查普通测试的 `sealedFinalExportsProductionScoresOnce` 具名skip。比较模型、numeric scorer/policy、profile授权与默认L2配置无意外更改；没有必要不要重新复算旧bootstrap，更不能重推理。
- [ ] **Step 3: 独立聚焦review。** 请一个本机reviewer只审本计划实际变化、当前真实bundle与资源门禁证据，不派重复68文件review或重新审统计。若改了文件/输入边界，依项目要求补安全review；复用既有broad+scoped审查作为旧实现覆盖，不冒称重新全面认证。
- [ ] **Step 4: 写可核验报告。** 包含commit/tree/source与资源hash、设备/工具链、签名性质、实际资源测试非skip、真实bundle verifier/codesign与tamper拒绝、测试统计、UI控制预算结果、全部未做项。只存元数据进Git；原始文本/向量/日志/二进制保持本机忽略。
- [ ] **Step 5: 单列live安装授权关卡。** 若要验证真实键盘与候选显示，先向用户明确说明：将影响哪个已安装输入法路径、当前bundle SHA、如何备份/恢复、需何种重启/输入源切换、只用原创非敏感输入及测量边界。获得新的明确同意之前，停在这个边界，不临时替换bundle、不注册另一输入法规避授权。
- [ ] **Step 6: 交接live验收矩阵。** 后续需覆盖：AI关/L2关/local启用/模型缺失；全拼/小鹤双拼；快速取消与generation过期；provider/config/focus/privacy允许→敏感→允许；候选冻结/手选/撤销；可观察的起床→la诊断与参考→shili负面边界。诊断不取代冻结验收，不重跑163条。测handler/L1首见/最终置换P50/P95/P99，附设备、候选/上下文范围、样本数和可归因的内存方法；模型独占内存尚无验证方法时先约定协议，不以总RSS代替。
- [ ] **Step 7: 收尾。** 保留新worktree与新证据，除非新会话用户另外授权集成清理。结束明确说明非安装交付是否关闭、哪些性能不达/未测、安装授权是否仍缺，不能因本计划checkbox完成就宣称整体产品已交付。

## Self-review

- Spec§3与§8.3非安装包路径由Tasks1–2覆盖；§8.1普通回归/资源拒绝由Tasks2/4覆盖。模型研究、数值实现、校准、封存final已完成，主动不重复。
- 五项Review Focus分别落在Task1 intake、Task2真实资源与notice-only测试、Task2 strict/tamper、Task3环境/测量边界、Task4冻结保护。
- 没有新增生产接口或跨任务未定义类型；只有已有CLI/测试选择器和本地证据文件。资源准备、签名与测试失败不得引入未审查fallback。
- Task3仅L1控制，不承诺本计划内完成live IMK或model-only memory；Task4明确保留安装授权和测量协议缺口。这是计划范围，不是将未验收项改名为通过。
- 本计划只准备下一会话实施；在编写它的收尾会话中尚未执行这些新任务。
