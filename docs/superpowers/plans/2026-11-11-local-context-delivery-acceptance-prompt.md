# 下一会话 Prompt：本地上下文模型交付验收

> 从 `/Volumes/TBU/Workspace/Lingxi` 的 main 启动新会话，可将本文件全文作为任务prompt，或让新会话先完整读取本文件及配套plan。本文包含前次上下文；历史spec/清单中的旧路径与阶段状态不是当前指令。

## 任务与执行方式

请执行 `docs/superpowers/plans/2026-11-11-local-context-delivery-acceptance.md`，使用 `superpowers:executing-plans` 在新worktree内按任务实施，并在必要变更后做独立聚焦review。先核对当前main与工作区，不重建已完成的七任务；非安装范围可以连续推进，不在每个检查点反复问是否继续。

目标是：核验本地现有词库/模型资源来源，构建并严格验证真实携带固定25M模型的ad-hoc签名开发包，实际跑通此前具名跳过的copy/hash-only资源测试，记录L1 UI控制测量及尚未完成的live IMK/内存验收。原则上复用已有代码；发现具体失败才按TDD做最小修复，不新增模型管理、下载、fallback或测量框架。

这是下一阶段的**非安装交付验收**，不是重新选模型、调策略或重新验收final。没有安装、替换已安装输入法、注册新输入源、push、发布或合并的授权。上一会话的Git收尾授权不自动扩展到本会话；如需安装，明确影响/备份/恢复方案并另获用户同意。新任务代码在新worktree，不直接改main；阶段commit须遵守当前用户授权与项目规则。

## 1. 用户意图与已完成状态

- 产品意图：使用上次上屏和完整Lingxi自产上下文改善同音词首选，减少数字选词，不阻塞L1。用户使用小鹤双拼，必须覆盖双拼。
- 原始诊断例：“起床”后la希望“啦”更靠前；“参考”后shili希望“示例”更靠前。后者仍未解决，不能用白名单、补词或降低单例阈值补绿。
- 用户已要求先研究测试约100MB内本地模型，再依据分数形成spec并实施；研究/规格/七任务实现/校准与一次final/独立审查均已完成。
- 实现commit：`3091725041e350fe657df4332413726b9a2c4a6c`，`feat: add native local context candidate promotion`，72个文件。本地main已从 `e6feda2a9c1399f440525ef4661d063e5ae7c911` ff-only到该commit。此prompt/plan作为后续docs-only提交进入main，因此新HEAD可以比实现commit更新；验证ancestor关系，不要求HEAD恰好等于30917250。
- 旧 `/Volumes/TBU/Workspace/Lingxi/.claude/worktrees/local-context-reranker` 及 `worktree-local-context-reranker` 分支已删除。其他worktree未动，不要清理它们。没有push或安装。
- 原七任务及两项终审打包缺陷已修复，Broad+scoped独立review闭环；不是所有实际交付/性能验收完成。

## 2. 先读的权威文件

1. 根 `CLAUDE.md` / `AGENTS.md`、`core/CLAUDE.md`，及工作区内更具体指令。
2. **本功能唯一设计依据**：`docs/superpowers/specs/2026-11-10-local-context-reranker-design.md`，尤其§§2.7、3、5、6、8与带日期的修订。
3. 已完成计划：`docs/superpowers/plans/2026-11-10-local-context-reranker.md`。其顶部2026-11-11收尾授权修订与“集成前补验证”是最新状态；前面的“不提交/合并”、26/27、worktree资源缺失是历史阶段记录。
4. **当前要实施**：`docs/superpowers/plans/2026-11-11-local-context-delivery-acceptance.md`。
5. 键盘领域：`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`。`core/CLAUDE.md`仍有历史1018描述，产品L2/L3语义优先看v2和本功能批准spec。
6. 数据/边界：`docs/architecture/platform-boundary.md`、`docs/governance/{dictionary-management.md,licensing-redlines.md}`、`docs/data/base-lx-recipe.md`、`core/dictionaries.toml`、`core/tools/corpus/sources.toml`、`core/Makefile`。
7. 冻结聚合事实：`docs/eval/2026-11-10-local-context-reranker.json`、`-manifest.json`、`-final.json`、`-final-manifest.json`。这四份文件不得改写；旧清单是当时冻结快照，不是要求恢复当时的profile=false或旧路径。

## 3. 持久本机资源和证据：先核验再用

归档根：

```text
/Volumes/TBU/Workspace/Lingxi-local-context-handoff-2026-11-11/
  inventory.json
  evidence.tar.gz
  LocalContextModel/          # 固定八文件，直接可供离线copy/hash
  main-policy-smoke.log       # 合入main后额外跑的7项Rust策略smoke
```

- 目录权限0700。归档保全并逐文件验证了464个文件；压缩包693,693,431 bytes，SHA256：
  `5a5fdee36a3206c374fe9ac838e8ca2f92ab3b34d40509c5c9ce503d15a2353c`。
- `inventory.json` SHA256：`44b3d6a92fe435fe703d1790d14e9369ccd56db304dd04b3cd7c6252755d93bb`。
- `inventory.json.files`逐项列archive相对名、original_path、bytes与SHA；完整八文件model另列 `model_files`。不要把归档脚本当成可直接运行的新工作区工具，许多脚本硬绑定已删除的旧目录。
- `evidence.tar.gz` 内：`sdd/`=旧任务ledger/reviews/logs/raw scores/coverage/snapshots；`bench-results/`=初始实验结果；`bench-harness/`=当时第一方probe/capture源码；`reference-docs/`=当时公开文档；`artifacts/`=旧libffi.a、MsimeORTProbe、macOS ORT静态库；`guards/`=当时两份门禁脚本原字节。
- 看证据只在新的本机忽略目录按需解包，不整包读进上下文，不提交原始文本或向量。压缩包及inventory不可覆写。未压缩/未归档可重建缓存与venv，不依赖旧/tmp长期存在。
- **此前被权限工具拒绝的** `/tmp/lingxi-ime-reranker-bench.vg3Tan/harness/generate_original_cases.py` 未打开、复制、执行或归档。不要重试、绕过或用其他agent读取。
- 原始实验临时root为 `/tmp/lingxi-ime-reranker-bench.vg3Tan`，原校准/final文件在其 `results/original-v2/`；当前以持久归档 `bench-results/original-v2/` 映射为准。旧venv路径不能当作可移植环境；需要派生统计时以清单固定版本重建环境，不重新推理。

优先查看的存档相对名：

- `sdd/progress.md`：任务ledger；顶部最新integration checkpoint优先，下面保留历史pending/blocked，不应重做已完成任务。
- `sdd/task-6-report.md`、`sdd/task-6-review.md`、`sdd/task-6-fix-1-review.md`；`sdd/task-6-replay/`含当前完整batch parity证据。
- `sdd/task-7-review.md`、`sdd/task-7-security-review.md`、`sdd/task-7-final-run/`。
- `sdd/whole-branch-review.md`：初轮两项缺陷；`sdd/whole-branch-fix-report.md`与`whole-branch-fix-review.md`：两项修复及独立Approved。旧report末尾shell26/27后来已被下列integration日志取代，不改原日志。
- `sdd/whole-branch-fix-integration-{fixture-red,fixture-green,shell-green,rust-green,swift-green,rust-checks}.log`：集成前新鲜验证；其中修复仅测试夹具三行，不涉及模型/评分。

## 4. 资源现在实际在哪里

**上一会话缺的是worktree副本，不是整个项目的词库或模型缺失。** 主checkout `/Volumes/TBU/Workspace/Lingxi/core/data/out/` 九项均存在，`core/data/levels/{levels-en.tsv,NOTICE-levels-en.txt}`亦存在。读取hash不等于已经证明完整数据provenance；新计划必须先核验许可/来源再显式materialize到新worktree，不能随意copy/symlink补过build gate。

2026-11-11收尾时主checkout资源快照：

| out文件 | bytes | SHA256 |
|---|---:|---|
| seed.lx | 6814528 | `1ebb768e5e0a74b69c005c3122c2ea5b1cad2f86e174f67d627c5a5d5c4e9910` |
| NOTICE-seed.txt | 5617 | `428e17dce597031346edd4f90b8af17c29d377c2be8bfcca91ff3b1f9b1ce08e` |
| base.lx | 53270120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| domain.lx | 38329568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |
| NOTICE-base.txt | 48110 | `9b87b46834209043e35d90f978a947c1c049082e07fb4ab16f3a33b578efb14d` |
| NOTICE-domain.txt | 48259 | `96e813e7bb85e8ee7b73aff9afddf8d57b7a423a8ee78f052a4bac090c0c9818` |
| english-words.tsv | 10464985 | `4b06de5e9cb9f4158e56703ec38eedb1a85f84f949af466be57c77cf6abc3540` |
| emoji-annotations.tsv | 125031 | `a0981f980cbcbc4693017f15553c3f8802b779e17c69cdda86bf7ebc8d7313d4` |
| NOTICE-emoji.txt | 2478 | `0c98bc59645fe376a654c242d7b63ff677a4e4be2fec9c9c7fbe3ab3c970ade3` |

base/domain与Task6冻结清单已逐项相符；其他hash只是收尾快照，不冒充缺失的构建provenance。资源若变了，不覆盖别人的数据，不悄悄换词库后继续宣称旧准确率成立。

## 5. 固定模型/运行库/注册身份

- 水杉rerank-v2 25M / 8x448。图 `lm_step.ort` 30,834,960 bytes；SHA `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f`。
- model.json 954B SHA `fdeb4f150fd6a9f937b130ccef4f3248436a9b783202e125fd0a2d1fe3661283`；vocab.json 85,613B SHA `d7fb2e70de9f0c2c65b822a8fbf604655bfef6d0dcd8f1975d73f1cd5ea7f038`。
- 全部八文件、URL、NOTICE和许可证pins：`apple/macos/Resources/LocalContextModel/manifest.json`，自身SHA `809aed26fcba75f8116a9aa1a33a4f14f6ad04d0b20f84b9dcda4c0adf35d81e`。不要新建可注入的生产manifest或改NOTICE字节。
- ORT官方1.24.2 CPU，build `3ba85bd`，intra-op1，ORT_ENABLE_ALL，Bool tensor真Bool；SwiftPM官方C API XCFramework zip SHA `f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54`。
- 注册：provider_revision=`onnxruntime-1.24.2-cpu-3ba85bd`；model_revision=图SHA；prompt_revision=`local-context-v1`；policy_version=1。
- 注册字符串仅绑定身份，不是密码学推理证明。威胁模型信任签名的同进程host，不防任意同进程代码执行；raw Provider/cloud不得取得numeric authority。
- 旧release libffi.a（已归档）SHA `d1aef1349ded096b8d9c3a9b6a2b3efbb904d48463ad44d8d250beba10e5e96f`，34,129,616B。它是历史证据，不是新checkout/current commit的build receipt，不能直接用于发布或规避正常build。

## 6. 已冻结行为和实现文件

### 评分/策略

- 先取严格合法完整L1候选Top12，再按原首选Unicode scalar字长筛选，不从后面补足；原首选合法、1–4 scalar、至少两个可比项。
- Scheduler自产ContextRecord顺序拼接，加selected prefix，保留标点，截末64 scalar。不是仅last_commit，不读宿主文档。
- 完整上文/空上文对**相同有序完整batch**逐字sum(log_prob)；beta=0，无静态分、EOS或补全分。winner相对所有同字长竞争者margin≥2.0；相对空上文对原首选偏好增益必须>0。
- 非有限、重复、空上下文、身份/来源不全、原首选非法、竞争不足拒绝。候选任一OOV由Swift整窗拒绝；Rust纯门不持词表。
- 量化图依赖batch：不能切片历史大batch冒充当前小batch参考；不要求singleton/batch不变。同集合排列映射tolerance1e-5。
- 最多稳定移动一个既有完整候选到首位，保留原首选及其他相对次序；不生成新词、不整体重排、不持久学习模型排名、不使用SentenceScorer；数值不是正确率概率，也不是独立语义证据。

### 接线、身份、隐私

- Rust只管数值策略、候选证明/来源、pending/readiness/apply与稳定投影；Swift/ObjC++执行ORT。唯一Scheduler、唯一生产envelope dispatcher，没有第二任务流。
- local preview cap12，实际cloud与旧FM cap5。新numeric schema4/kind6（kind6编码已经是完整envelope），旧L2 kind5保留；顶层/内部kind/schema一致。每项source digest+两个LE f32=40B，≤12项/16KiB，拒绝trailing/pad/nonfinite/重复source/非法tag/status/error。
- 新 `prove_l2_candidate_strict` 要Exact/current full-span/整词正向或逐字音节匹配；旧proof的既有未知字allowance、普通L1/OOV/kind5未改。
- Swift `InputPrivacyPolicy` / `lastPrivacyDecision`是平台事实源；dispatch、callback-to-Rust、readiness/apply三处要完整策略、targetConfigured=true、privacyAllowsAI=true、nonsecure。缺失/未知/敏感拒绝。变化同步reset/invalidate Rust pending；允许→敏感→允许不复活旧结果。
- public admission/cancel actor与private同步worker分离；cancel撤交付资格但不终止Ort::Run，物理slot返回才释放；busy fail-fast、不无界排队；生产进程唯一scorer，配置重建不创建第二slot。
- profile已通过final置true，cfg(test) Option<bool>保留Some(false)/Some(true)/None覆盖；l2_enabled仍默认false。模型缺失只保留L1，不fallback。

### 重点源码与测试地图

- Rust策略：`core/crates/ai/src/{constants.rs,local_context_score.rs}`。
- strict proof：`core/crates/engine/src/engine/l2.rs`及tests。
- numeric wire：`core/crates/ffi/src/ai_wire/{local_context_score.rs,l2_codec.rs}`、`core/crates/format/src/constants.rs`。
- FFI授权/投影：`core/crates/ffi/src/host/local_context_score.rs`及子目录tests、`host/{l2.rs,l2_promotion_apply.rs}`、`ai_host/{wake.rs,exports.rs}`。
- Swift DTO/wire：`apple/macos/Sources/AIHostBridge/{AILocalContextScores.swift,AILocalContextScoring.swift,AIEnvelopeWireCodec.swift,AIWireResultEncoder.swift,RustAIHostBridge.swift}`。
- 原生：`Sources/LocalContextModel/{LocalContextModel.swift,LocalContextResources.swift,LocalContextInput.swift,LocalContextSession.swift}`、`Sources/ORTContextBridge/ORTContextBridge.mm`和include头，均位于apple/macos。
- 生产路由/隐私：`apple/macos/Sources/AIProvider/ProviderDispatcher.swift`；`Sources/InputController/{InputController+Cloud.swift,InputController.swift,PredictionCoordinator.swift}`。
- 构建：`apple/macos/Package.swift`、`Scripts/{prepare-local-context-model.py,build-input-method.sh,verify-navigation-bundle.sh,test-build-install-gates.sh}`、`Resources/LocalContextModel/`。
- 测试：`apple/macos/Tests/AIHostBridgeTests/AILocalContextScoreWireTests.swift`、`AIProviderTests/{LocalContextModelTests.swift,LocalContextDispatchTests.swift}`、`NavigationTests/{LocalContextPackagingTests.swift,BundleCompatibilityTests.swift}`、TrackB/FrameGate已有回归。
- 离线工具：`core/crates/cli/examples/local_context_replay.rs`、`core/tools/experiments/{local_context_replay.py,test_local_context_replay.py}`。本轮不使用其final评分功能。

## 7. 冻结评测：直接引用，不重跑

**产品同构Task6校准**（不是早期旧策略数字）：

- calibration154：127→140正确，13救回/0弄坏/0 wrong_changed。
- directed26：13→17正确，4救回/0弄坏/2 wrong_changed，6次变更；该集是开发诊断，不是独立验收。
- 180例中159可评分，21拒绝（3 Engine +18整窗OOV）；2,004个candidate-arm分值与相同完整batch原生参考max abs diff=0，Rust策略全等。
- calibration92来源簇：39×1+44×2+9×3；增益+8.4416pp，来源簇95%CI约[+4.2683,+13.3333]pp。

**Task7 final已经一次完成**：

- 固定163例，152可评分，7 unknownCandidate+4 Engine不合格仍保留总分母。
- L1 134/163 (82.2086%) →143/163 (87.7301%)；9救回、0 breaks、9 changes、0 wrong_changed。
- +5.5215pp；93来源簇，34×1+48×2+11×3；95%CI [+1.948051948,+9.524567789]pp。MRR0.8752418594→0.9102623093。
- pool hit158、strict preview gold153、scoreable preview gold146；1,778 candidate-arm值。304次实际Rust策略调用使用保存分数full/empty对照，不是再次模型推理。empty控制0变化/134正确；fresh L1为126正确。
- 三项准入条件均通过：净救回>0、baseline-correct breaks=0、来源簇CI下界>0。profile准入不代表默认开启L2，不代表现实错误率上界或语义保证。
- source ID=原hand-200完整三列TSV记录UTF8（无换行）的SHA256，不是case hash。source IDs词典序；NumPy2.5.4 `default_rng(20261110).multinomial`、10,000轮、完整source簇paired case-weighted、双侧95%percentile/linear quantile。
- 排他reservation/输出、部分失败保留原则仍适用；不得因新代码/新ledger更新而重写旧清单。不额外跑reference model，不虚构reference vectors。
- “参考→示例”未解决，directed仍2 wrong_changes。零break小样本不是现实保证。

**四份文件保护SHA256**：

```text
71fd787f25dc076d25bc88506e4b84723367fc571288c822731db207a84b8fdd  docs/eval/2026-11-10-local-context-reranker.json
a230cc61c15938919bb4d5d336ad5fee136a7df269d95141c8b213036e735a87  docs/eval/2026-11-10-local-context-reranker-manifest.json
1bae677058b81f3032752599d040420a09b7f195c1ec02c60fdeea0c224fa351  docs/eval/2026-11-10-local-context-reranker-final.json
d323409add6827e55a73551e87c7ad9e4ad49bf19b93e75aa86e8994e708f10a  docs/eval/2026-11-10-local-context-reranker-final-manifest.json
```

## 8. 性能和当前验证边界

Task6离线M3 Max样本（ms P50/P95/P99）：

| 项目 | n | P50/P95/P99 |
|---|---:|---|
| fresh session load | 30 | 42.573 /43.638 /51.575 |
| full arm | 159 | 2.718 /3.945 /4.499 |
| empty arm | 159 | 1.787 /3.097 /3.343 |
| public steady dual arm | 158 | 4.417 /6.805 /7.582 |
| kind6 validate/stage（两候选toy） | 200 | 0.042271 /0.051057 /0.056090 |
| stable apply（两候选toy） | 200 | 0.010834 /0.012041 /0.013721 |

首次public含load58.574ms。cold指fresh session/warm filesystem，不是设备冷启动。RSS148.7–234MB、footprint37.65–39.08MB含SPM/harness，**不是model-only或已安装IME内存保证**。没有live key-to-visible合格结论。

上一会话集成前新鲜验证：

- Rust normal workspace：2,206pass/7ignored/0fail；更早Task7 all-targets/features2,208pass/7ignored。
- macOS普通Swift：2,002pass/36skip/0fail（XCTest1523pass+28skip；Swift Testing479pass+8skip）。skip包括资源/GUI/live/独立授权及final等，不能全说成模型opt-in。
- guarded fmt/check/all-feature clippy `-D warnings`通过；shell语法/固定模型hash/git diff --check通过。
- shell release/install夹具27/27通过。此前唯一失败是17B base夹具对40MiB gate；最后只稀疏扩测试夹具到40MiB+1B，保留复制/hash/tamper断言，生产门槛未改。原26/27日志保留为历史。
- main合入后7项Rust策略smoke通过；源码树与已完整回归的分支一致。未在main重新重复整套Swift/Rust回归，也未将其称为真实输入法安装验证。
- `/verify`已调用，通用detector的runner信任为untrusted，status为NOT_READY（无通用runner记录）。使用项目规定cwd/flock/guard命令验证；没有修改信任配置、外部sync/telemetry、完整standalone gstack review/verify认证。

**仍未做、正由下一计划承接或保留授权关卡的事项**：

1. 实际固定模型copy/hash-only测试 `LocalContextPackagingTests.actualPinnedModelPackagePassesWithoutInference` 在普通测试中仍具名skip。新计划只设置 `LINGXI_PACKAGING_MODEL_DIR` 实跑它，不推理。
2. 真实携带固定模型的签名开发包、strict resource seal、实际产物tamper拒绝尚未验收；旧toy Mach-O夹具通过不能替代它。
3. live IMK按键到L1/最终置换、打字体验、模型独占内存仍未测。
4. 现有 `MixedInputUILatencyTests` 明确AI关闭/无Provider，只能作L1同步handler/AppKit draw-submit控制；不含外部IMK IPC、系统事件投递或显示scanout。其当前环境还要求 `LINGXI_UI_PERF_EMOJI`；旧2026-10-27文档可能漏此项。
5. 旧UI控制handler P95曾超5ms，不得假设此次能过，也不得为交付模型顺带重写输入法架构。

## 9. 打包、环境与隐私硬约束

- build显式 `--local-context-model DIR`；不cache/cwd自动发现、不运行时下载。目标模型八文件：lm_step.ort、model.json、vocab.json、manifest.json、NOTICE、LICENSE-Apache-2.0.txt、LICENSE-ORT-MIT.txt、ORT-ThirdPartyNotices.txt。
- ORT无论是否携带权重都静态链接。L1-only包仍必须带两项固定ORT notices；notice-only目录无模型manifest/权重，目录存在不等于模型可用。
- 资源verifier只接受精确relative paths；出现模型时按仓库固定manifest校验，不信包内自报hash。符号、signature/seal、clean-tree、provenance、receipt全部保留。
- 允许既有非安装路线 `--app-only --allow-dirty --dist NEW_IGNORED_WORKTREE_DIR --local-context-model VERIFIED_DIR`；若源码clean可不加allow-dirty。新计划也显式 `--full-dictionaries` 指向核验后的资源。dirty开发包不是生产release，也不是可复用旧receipt。
- 所有Cargo含fmt从新worktree/core经 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo ...`；build走既有dual-wrap双锁/4GiB门。当前/tmp guard SHA：
  - lingxi-cargo-guard.sh：`afc744fd63a664f21490eabd303776e376b1bd120195bd721a271be064858b23`
  - lingxi-cargo-dual-wrap.sh：`4f2fc3a4c719dc6fe2325b5d842fac366828f7d01cbc65ec363598a90eba462e`
  它们当时mode0700。重启/tmp可能变化；缺失则报告，不执行测试壳里的弱stub、不自动改设置/恢复门禁。若需恢复，先另获用户批准且保留原字节/锁/信号/退出状态规则。
- 不能使用共享bare stash；不动其他worktree/分支；不为继续推进执行git clean -fdx或丢弃唯一证据。平台资源只进macOS platform-only，Rust不引Apple/ORT，iOS接线不在本轮。
- 凭据只在用户config.json的既定字段，禁止Keychain/Security.framework/SecItem，不把凭据进日志/环境/正文/仓库/测试输出。项目宪法优先于通用Swift Keychain建议。
- 密码/安全输入强制断网、敏感输入不得进入AI、上云先本地脱敏、剪贴板只hasStrings嗅探且读取须用户主动点击。新计划不需要云请求，不读取真实用户API key。
- 任何外部浏览使用 `/browse`，禁止Chrome MCP。下载必须新空目录、作者脚本与下载物分离、Python `-I`，不运行模型仓库脚本/`trust_remote_code`。但本轮优先复用已核验离线资源，无需重新上网选型。

## 10. 参考项目和公开资料

以下为2026-11-10/11前次研究核实来源，不冒称本次重新查询：

**用户提供的本地参考项目**：`/Volumes/TBU4/Github/msime`。当时HEAD `a1ad987fdd0b5c74559058bb90485a814acbaf8d`，GPL-3.0；`resources/rerank-model.lock.json`身份与已测模型相符。只参考文档、架构取舍、资源身份，不复制/执行/链接/移植其实现或脚本。

**水杉资料与本次固定资源**：
- 用户给的评测页：https://msime.app/model/
- https://github.com/metasequoiaime/chinese-ime-lm
- https://github.com/metasequoiaime/chinese-ime-lm/blob/main/docs/measurements.md
- https://github.com/metasequoiaime/chinese-ime-lm/releases/tag/rerank-v2
- https://huggingface.co/msime/pinyin-ime-keystroke-reranker-25M
- https://huggingface.co/msime/pinyin-ime-keystroke-reranker-8M
- 模型图/metadata/vocab精确URL和hash由仓库manifest统一管理，不另造下载入口。

**官方runtime**：
- https://download.onnxruntime.ai/pod-archive-onnxruntime-c-1.24.2.zip
- https://onnxruntime.ai/docs/api/c/
- https://raw.githubusercontent.com/microsoft/onnxruntime/v1.24.2/ThirdPartyNotices.txt

**仅历史选型对照，不重开本轮选型**：
- https://huggingface.co/DabbleCove/shunshou-zhizi-30m （约29M参数，CoreML fp16约58.5MB，ONNX fp32约133MB，CC-BY-SA4；不是生产fallback）
- https://huggingface.co/uer/roberta-tiny-word-chinese-cluecorpussmall
- https://huggingface.co/uer/gpt2-distil-chinese-cluecorpussmall
- https://huggingface.co/BAAI/bge-small-zh-v1.5

持久memory `reference-lingxi-ime-reranker-models.md` 是初查来源索引，其中“未下载运行”等历史边界若仍存在，不覆盖本功能已完成的真实25M原生运行和冻结验收事实。不要用研究时旧状态推翻代码/清单/当前handoff。

## 11. 收尾要求

按配套plan执行可不安装的任务，保留证据。报告哪些真正通过、哪些skip/环境阻塞/预算不达，明确其测量边界。需要新设计先修改spec并逐节确认；不能用当前prompt授权改变冻结策略。实机输入法安装/替换前再获得明确批准。

结束必须列出未做：不得把新开发包通过说成live IMK/内存/所有用户例已解决，也不得把旧final重跑得到的新成绩当成同一验收。
