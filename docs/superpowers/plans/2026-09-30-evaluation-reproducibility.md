# 评测数据与实验复现 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** 保留人工读音，补齐长句与多音字测量，用版本化离线工具复现双方案评测和 K/μ、拼写实验。

**Architecture:** Rust 负责规范读音校验、编码、教学和结构化评分；Python 标准库负责清单、构建身份、隔离运行与矩阵汇总。数据角色与哈希沿派生链传递，扫参与验收入口分开。

**Tech Stack:** 现有 Rust workspace、serde/serde_json（仅 CLI/tools）、Python 3.12 标准库与 unittest、Cargo 离线构建；沿用 corpus pytest 和 iOS/llvm-cov 门禁。

**Spec:** docs/superpowers/specs/2026-09-30-evaluation-reproducibility-design.md（用户已确认，提交 5062e79）。同时读取主引擎设计 §5.2、§9.2、§11.2、§13 与两级 CLAUDE.md。

## Global Constraints

- hand-200.tsv 的文件内容不随标注生成改写；已有报告和两个历史扰动 TSV 保留。
- 多音字子集是数据行 181–200，共 20 行，数据行号 1 起，不含注释/空行。
- 长句 11–15 字 30 句、16–20 字 30 句，原创无标点中文；默认 max_keys=48 与 max_keys=96 诊断并列。
- 默认种子 20260930；固定输入、版本、种子生成逐字节一致的扰动 TSV 和记录。
- JSON schema_version=1；learner 实验只接 personal_k（有限且 >0）、personal_mu_cap（有限且 0–1），不加入 --tune。
- 五个 penalty 调参入口有限且 ≤0，0 可诊断；一般 score 字段仅要求有限。
- 工具离线，库层不新增系统 API、网络、线程、时钟；不复制拼音表或小鹤/模糊音算法。
- 外部数据、词库、运行学习表和实验产物不入库；固定件只用原创/合成内容。
- 生产改动先回写主规范日期，再做 RED→GREEN；文件上限 800 行，非测试 Rust 禁 unwrap/expect，沿用依赖白名单。
- D 交付工具及数据验收；最终选择、完整扫描、六份基线、跨域和 140 条分类归 E，产物清理归 F。
- 独立 worktree 执行，沿用 Native：主代理串行实现，末尾一次独立整分支审查；本地快进合入，不 push/PR。

## Review Focus

1. 前插注释/空行，子集和读音不能错位：Task 3/4/6 验证数据行身份。
2. 多种切分/重复同音槽，教学不能按哈希顺序选择：Task 5 验证唯一读音路径与确定性平局。
3. 中文空格路径/输出覆盖输入，工具不得误覆盖：Task 7/8 验证路径解析和输出冲突。
4. 运行中输入或二进制改变，报告不能被当作成功：Task 8 验证后置哈希和缺失 success。
5. 无适用扰动/零有效样本/失败重试，不能虚增收益或复用旧学习：Task 3/6/8/9 验证空值与隔离。

## File Structure

| 文件 | 职责 |
|---|---|
| crates/lingxi-engine/src/config.rs | 非正惩罚校验 |
| crates/lingxi-pinyin/src/fuzzy/tests.rs | 独立规则参考算法与全规则测试 |
| tools/lx-build/tests/{imports,build,keys}.rs、tests/common/mod.rs | 按职责拆分原 CLI 测试 |
| tools/lx-build/src/commands/keys/{readings,records}.rs | 严格标注校验、生成记录 |
| tools/lx-build/src/commands/{keys,perturb}.rs | 规范读音入口与方案专属邻键 |
| assets/eval/manifest.json、*.readings.json、hand-long-60.tsv、spelling-dev.tsv | 数据身份、完整读音、标签、角色 |
| crates/lingxi-cli/src/commands/eval/{readings,teaching,learner_config,json_report}.rs | CLI 契约、对齐、配置、逐句输出 |
| crates/lingxi-cli/src/commands/eval/{mod,set,learn,report,metrics}.rs | 接线、行身份与两遍指标 |
| tools/experiments/lingxi_experiments/{cli,manifest,provenance,runner,grid,summary}.py | Python 标准库实验工具 |
| tools/experiments/{tests,README.md,configs}、Makefile | unittest、可复用入口、冻结配方 |
| 主引擎设计、D 批公开报告、私有欠账账本 | 契约回写与证据闭环 |

Rust CLI 与 lx-build 分别解析同一标注协议，用共享 JSON 固定件验证字段一致；不新增热路径 crate。标注 schema 和实验 schema 用独立模块，避免 keys.rs 或 eval/mod.rs 继续增长。

---

### Task 1: 主规范、惩罚边界与 fuzzy 全规则行为

**Files:** Modify 主引擎设计、crates/lingxi-engine/src/config.rs、crates/lingxi-pinyin/src/fuzzy.rs；create src/fuzzy/tests.rs；modify CLI 调参测试。

**Interfaces:** EngineConfig::set 签名不变；parse_score(name, value) 的 backoff/abbrev/partial/fuzzy/correction penalty 增加 ≤0 校验。pinyin 生产接口不变，测试参考算法只使用音节文本及手写规则对，不读取生成关系表。

- [ ] **Step 1: 回写规范。** 标 2026-09-30 修订（D 批），把设计 §3–10 的数据、CLI、教学和工具契约同步主设计 §9.2、§11.2、§13 与配置说明；保留历史值和报告，不提前标实施完成。
- [ ] **Step 2: 写失败测试。** penalty_tuning_rejects_positive_without_mutation：遍历五字段，+0.1/NaN/inf 错误且配置相等，0/-0/-1 成功；score_tuning_still_accepts_positive_finite：两个 score 字段 +0.1 成功。CLI 正惩罚非零退出。all_fuzzy_masks_match_independent_reference：全部有效音节×2048 掩码结果一致，无重复/自身/非法音节；each_rule_has_bidirectional_edges_in_both_schemes：11 条规则原创样例在两方案边可达，关闭不出现。组合要求两个位同时启用，n/l+r/l 不连锁到 n/r。

  核心断言（在五字段循环中）：
  ~~~rust
  let before = config;
  assert!(config.set(name, "0.1").is_err());
  assert_eq!(config, before);
  assert!(config.set(name, "0").is_ok());
  ~~~
- [ ] **Step 3: 红灯。** cargo test -p lingxi-engine penalty_tuning_rejects_positive_without_mutation；预期当前接受正值。fuzzy 测试如直接通过，记为覆盖补齐，不伪造红灯。
- [ ] **Step 4: 实现与绿灯。** 最小修改调参校验；cargo test -p lingxi-engine config::、cargo test -p lingxi-pinyin fuzzy、CLI 新具名测试全部通过。fuzzy 若暴露缺陷先定位再补具名回归。
- [ ] **Step 5: 提交。** git commit -m "fix: 校验非正惩罚并验证全部模糊音规则"。

### Task 2: 拆分 lx-build CLI 测试

**Files:** Replace tools/lx-build/tests/cli.rs with imports.rs、build.rs、keys.rs；create tests/common/mod.rs。

**Interfaces:** common 保留原 helpers 名字和签名：root/lx_build/stdout/fixture/tiny_vocab/tiny_corpus/pack_tiny/keys_with；跨文件用 pub，测试-only lint 标记保持。

- [ ] **Step 1: 记录清单。** cargo test -p lx-build --test cli -- --list，保存具名列表，检查原 test/helper 函数。
- [ ] **Step 2: 移动。** 导入/primary 到 imports，count/pack 到 build，keys/perturb 到 keys；不改原名字、断言和固定件；移除原 cli.rs 防重复。
- [ ] **Step 3: 验证。** cargo test -p lx-build -- --list 与旧列表逐一比对，无缺失/重复；cargo test -p lx-build 全通过、各文件 <800 行。保真搬移不新增镜像实现测试。
- [ ] **Step 4: 提交。** git commit -m "test: 按职责拆分词库工具CLI测试"。

### Task 3: 严格读音生成与双方案扰动

**Files:** Modify keys.rs/perturb.rs、lx-build Cargo.toml；create keys/readings.rs、keys/records.rs；modify keys 集成测试。serde/serde_json 和用于 SHA-256 的 sha2 只进工具依赖，锁文件同步；Python 用 hashlib。

**Interfaces:** keys --readings <json> --generation-record <json>；--neighbor-scheme quanpin|xiaohe 仅配 neighbor（默认 quanpin）。readings::load(path: &Path) -> Result<ReadingFile>；ReadingFile::validate_rows(&self, rows: &[InputRow]) -> Result<Vec<Vec<u16>>>。InputRow 保存 data_row/sentence；ReadingFile 含 schema_version/rows，Row 字段按设计 §3。perturb::neighbor_keys(keys: &str, rng: &mut SplitMix64) -> Option<(String, usize)> 在编码字符可替换位置抽一次；新配方 recipe_version=1，旧音节加权配方保留历史说明。

- [ ] **Step 1: 写失败测试。** annotated_keys_preserve_low_prior_reading：高先验 zhang、标注 chang，两方案采用 chang，插注释/空行不变。invalid_annotation_never_replaces_output：重复/缺行/未知音节/错位/编码不符/未知 schema 都失败，原 sentinel 输出不变。neighbor_xiaohe_changes_only_its_encoded_column：一字符同排邻键、小鹤变化、全拼 canonical；fuzzy 无适用规则 changed=false。同种子两次 TSV 与记录字节相等。

  邻键固定件的关键断言：
  ~~~rust
  assert_eq!(quanpin, "chang");
  assert_ne!(xiaohe, "ih");
  assert_eq!(changed_offsets.len(), 1);
  assert_eq!(first_record_bytes, second_record_bytes);
  ~~~
- [ ] **Step 2: 红灯。** cargo test -p lx-build --test keys annotated_keys_preserve_low_prior_reading；预期新 flag 未定义。
- [ ] **Step 3: 实现。** 严格模式先校验全文件再编码，复用 Rust pinyin/XIAOHE；records 写 schema/recipe/输入哈希及每行 before/after/offset/rule/changed，无时间/绝对临时路径。输出和输入/标注路径冲突提前拒绝，临时文件完成后再替换。记录的工具身份由驱动 provenance 附加。
- [ ] **Step 4: 绿灯。** cargo test -p lx-build 全通过，包括旧未标注模式；输出写失败不得碰输入，不能留下成功标记。
- [ ] **Step 5: 提交。** git commit -m "feat: 按规范读音生成双方案扰动与记录"。

### Task 4: 原创数据、完整标注与清单

**Files:** Create assets/eval/manifest.json、hand-200.readings.json、hand-long-60.tsv/.readings.json、spelling-dev.tsv/.readings.json、README.md；create tools/experiments/tests/test_data.py。历史三个 TSV 保留。

**Interfaces:** manifest 顶层 schema_version/datasets；Dataset 字段 id/path/sha256/readings/readings_sha256/role/input_kind/subsets；Subset 按 data_rows（1 起）或 tags。标注完整字段按设计，data tests 读实际版本化文件。

- [ ] **Step 1: 写验收测试。** historical_rows_and_manual_readings_are_preserved：200行、181/190键逐字相同、190音节 tou fa zhang chang le、子集181–200正好20。long_buckets_are_original_and_complete：各30、无标点/重复、新旧不重句、两方案≤96。spelling_dev_has_real_path_targets：至少24、四类各6、typed/canonical区分，Partial 不以小鹤声母单键充数。

  对实际文件解析后的断言：
  ~~~python
  self.assertEqual(len(hand_rows), 200)
  self.assertEqual(readings[189]["syllables"], ["tou", "fa", "zhang", "chang", "le"])
  self.assertEqual(len([r for r in long_rows if 11 <= len(r.sentence) <= 15]), 30)
  self.assertEqual(len([r for r in long_rows if 16 <= len(r.sentence) <= 20]), 30)
  ~~~
- [ ] **Step 2: 红灯。** python3 -m unittest discover -s tools/experiments/tests -p test_data.py -v；预期新数据缺失。
- [ ] **Step 3: 写数据。** 用临时离线 Rust harness 调既有 syllable/XIAOHE，对hand双键枚举合法切分；唯一解 legacy-keys、多/无解人工复核 manual，200行经Task3复编码完全一致。长句/开发句逐句原创与复核；合成词库 query explain 验证路径类型。canonical键由Rust编码，实际算清单哈希，harness留忽略data作为证据。
- [ ] **Step 4: 绿灯。** data unittest、严格 keys生成通过，hand原件SHA不变、全部读音覆盖、多音20条、长句60可编码；README说明来源与角色。
- [ ] **Step 5: 提交。** git commit -m "test: 标注历史读音并补齐原创长句与开发集"。

### Task 5: 输入对齐教学与 learner 实验配置

**Files:** Create eval/readings.rs、teaching.rs、learner_config.rs；modify eval/{mod,set,learn}.rs、CLI Cargo.toml、tests/learning.rs。serde/serde_json 只进CLI；编码通过已有 engine 重导出，缺重导出时 CLI 直接依赖现有 pinyin。

**Interfaces:** --readings、--learner-config。learner_config::load(path: Option<&Path>) -> Result<LearnerConfig, Box<dyn Error>>；TeachingOutcome { segments: Vec<CommittedSegment>, category: TeachingCategory, details: Vec<SegmentTeaching> }，类别 Aligned/Raw/Unmatched/Ambiguous。teaching::resolve(sentence: &str, typed_keys: &str, canonical: Option<&CanonicalReading>, scheme: InputScheme, dict: &Dictionary) -> TeachingOutcome。prepare先返回标注格式/错位错误，resolve收到已验证数据；Mount与三步run消费setup同一LearnerConfig。

- [ ] **Step 1: 写失败测试。** input_reading_beats_unigram_for_both_schemes：“行”hang低分/xing高分，输入hang/小鹤hh，落盘教hang；重复同音槽算单路径。ambiguous_and_unmatched_fallback_are_deterministic：多合法读音→ambiguous、无匹配→unmatched、Raw优先，插入/哈希顺序不改结果。annotations_teach_canonical_reading_for_typed_keys：扰动/简拼用规范读音，字音长度不等回退、标注错位直接失败、撇号约束。learner_config_is_used_in_teach_and_reopen：K512/μ.2贯穿，未知/重复/NaN/负K/μ>1拒绝、默认保持、无learner时拒绝flag。

  resolve 结果关键断言：
  ~~~rust
  assert_eq!(outcome.category, TeachingCategory::Aligned);
  assert_eq!(outcome.segments[0].syllables, vec![syllable_id("hang").unwrap()]);
  assert_eq!(config.personal_k, 512.0);
  assert_eq!(config.personal_mu_cap, 0.2);
  ~~~
- [ ] **Step 2: 红灯。** cargo test -p lingxi-cli --test learning input_reading_beats_unigram_for_both_schemes；预期旧最高一元读音与要求冲突。
- [ ] **Step 3: 实现。** 保留最长文本切分，键偏移DP读音路径数封顶2，同音槽一元降序/ID升序；有标注按规范音节跨度选槽，不等长按设计回退。分类与段明细返回Task6；不改learner算法。
- [ ] **Step 4: 绿灯。** cargo test -p lingxi-cli；真实FileLearner两方案保存重开通过，旧safety/learning测试通过。
- [ ] **Step 5: 提交。** git commit -m "fix: 对齐教学读音并注入评测学习配置"。

### Task 6: 全量逐句 JSON 与子集指标

**Files:** Create eval/json_report.rs、tests/eval_json.rs；modify eval/{mod,set,learn,report,metrics}.rs。

**Interfaces:** --report-json <path>；Case增加data_row、line保留物理行号。EvaluationReport { schema_version, scheme, engine_config, learner_config, passes }；PassReport含kind(cold/learned/eval)/totals/cases；CaseResult含data_row/physical_line/status/reason/reference/hypothesis/typed_keys/canonical_keys/matched/ref_chars/exact/teaching。教学明细由Task5来，无教学null、键长跳过不评分。

- [ ] **Step 1: 写失败测试。** json_matches_markdown_integer_totals_and_all_errors：25错例JSON保留25、Markdown20、总分子分母一致；json_keeps_both_learning_passes_and_teaching_details：冷/学习后均有、四类之和=教学数。comments_do_not_change_data_row_identity：插注释ID不变；empty_or_all_skipped_reports_have_null_rates：48键排除、96诊断可评、空率null，排除行与字数可核对；输入错误不覆盖旧报告。

  serde_json::Value 结果关键断言：
  ~~~rust
  assert_eq!(report["schema_version"], 1);
  assert_eq!(report["passes"].as_array().unwrap().len(), 2);
  assert!(all_skipped["passes"][0]["totals"]["char_accuracy"].is_null());
  ~~~
- [ ] **Step 2: 红灯。** cargo test -p lingxi-cli --test eval_json；预期flag缺失。
- [ ] **Step 3: 实现。** 仍调用char_matches，全配置序列化（fuzzy为bits）；所有计数/开关/分数都出现。逐句可流式暂存，全部成功才替换输出。检查输出与输入路径冲突，不把JSON引入engine。
- [ ] **Step 4: 绿灯。** cargo test -p lingxi-cli；核对无错例截断、无只保留第二遍。
- [ ] **Step 5: 提交。** git commit -m "feat: 输出可核对的逐句评测JSON"。

### Task 7: 实验清单、分区与输入验证

**Files:** Create Python package __init__.py/__main__.py/cli.py/manifest.py、tests/test_manifest.py、README.md与configs示例。tests/__init__.py 提供可导入测试包，公用帮助放 tests/common.py。

**Interfaces:** PYTHONPATH=tools/experiments python3 -m lingxi_experiments；load_manifest(path: Path) -> Manifest；validate_inputs(manifest: Manifest, config_path: Path) -> ValidatedInputs；partition_rows(rows: list[Row]) -> Partition。dataclass只存路径/角色/hash/ID，不做拼音推断。

- [ ] **Step 1: 写失败测试。** manifest_rejects_hash_mismatch_and_unknown_fields、derived_acceptance_cannot_be_scanned、partition_groups_duplicate_texts_with_exact_seed_recipe：断言首8字节大端mod5、同文本同分区；paths_with_spaces_and_unicode_resolve_from_config：中文空格目录解析正确，输出覆盖输入/标注冲突拒绝。

  分区参考断言：
  ~~~python
  expected_dev = int.from_bytes(hashlib.sha256(("20260930\n" + sentence).encode()).digest()[:8], "big") % 5 == 0
  self.assertEqual(sentence in development_sentences, expected_dev)
  self.assertFalse(development_sentences & acceptance_sentences)
  ~~~
- [ ] **Step 2: 红灯。** python3 -m unittest discover -s tools/experiments/tests -p test_manifest.py -v；预期模块缺失。
- [ ] **Step 3: 实现。** json object_pairs_hook拒重复键、parse_constant拒非有限；Path相对配置文件解析、schema与未知字段严格校验。派生继承role；固定外部分区是唯一设计许可的角色变更，记录parent/partition_recipe与不交叉ID。全量历史对照不得称封存验收。
- [ ] **Step 4: 绿灯。** manifest/data unittest通过，Task4清单全部校验，源hash不变。
- [ ] **Step 5: 提交。** git commit -m "feat: 验证实验数据身份与固定开发分区"。

### Task 8: 构建身份与隔离运行

**Files:** Create provenance.py/runner.py、tests/test_provenance.py/test_runner.py；extend cli.py。

**Interfaces:** build(repo: Path, build_dir: Path) -> BuildRecord；verify_build(record: BuildRecord, repo: Path) -> None；run(config: RunConfig, inputs: ValidatedInputs, build_record: BuildRecord, output: Path) -> RunRecord。build目录须空、专用target；record含HEAD/lock/toolchain/argv/两exe哈希。run只接受本工具生成build记录，不允许任意binary。subprocess.run(argv)，禁止shell拼接。

- [ ] **Step 1: 写失败测试。** 临时最小git仓库及可注入执行器验证dirty_or_changed_source_cannot_build、stale_or_modified_binary_cannot_run；run_output_conflict_and_nonempty_learning_are_rejected、learner_source_hashes_are_preserved、changed_input_after_process_has_no_success_marker、failed_retry_requires_fresh_subrun、argv_handles_spaces_without_shell。mock只测故障控制，Task10真实Cargo/CLI补证。

  故障注入后的关键断言：
  ~~~python
  with self.assertRaises(ValueError):
      run(config, inputs, record, output)
  self.assertFalse((output / "success.json").exists())
  self.assertEqual(source_learner_hashes_before, source_learner_hashes_after)
  ~~~
- [ ] **Step 2: 红灯。** 分别unittest discover test_provenance.py/test_runner.py，预期模块不存在。
- [ ] **Step 3: 实现。** cargo build --release --locked --offline -p lingxi-cli -p lx-build，加专用--target-dir；记录有效RUSTFLAGS/CARGO_ENCODED_RUSTFLAGS、前后源码检查。tracked及未跟踪源码脏拒绝，忽略data/target允许。前后双重hash，每点独立教学目录或源learner副本，argv/cwd/退出码/日志完整。success最后写、失败保留，resume仅匹配完整成功身份。
- [ ] **Step 4: 绿灯。** provenance/runner unittest通过；build单元测试另覆盖缺离线依赖的Cargo非零退出，没有成功构建记录。实施依赖解析若需下载按沙箱权限处理，正式证据构建仍 --locked --offline。后续docs提交可引用旧source_commit证据；新run仍要求当前HEAD匹配，不用文档HEAD冒充exe来源。
- [ ] **Step 5: 提交。** git commit -m "feat: 校验离线构建并隔离每次实验运行"。

### Task 9: 网格、汇总与 Makefile 替代入口

**Files:** Create grid.py/summary.py、tests/test_grid.py/test_summary.py、configs/{spelling-scan,learning-scan,data-validation}.json；modify cli.py/README.md/Makefile。

**Interfaces:** expand_grid(config: ScanConfig) -> list[RunConfig]；choose_candidate(results: list[ScanResult], defaults: dict[str, float]) -> Selection；summarize(report: EvaluationReport, subsets: list[Subset]) -> Summary。scan只接受development。K×μ默认距离按先|μ-default μ|、再|K-default K|；仍同分按(K,μ)升序，单轴绝对距离。

- [ ] **Step 1: 写失败测试。** grid_preserves_all_historical_points_and_stops_after_two_extensions精确断言设计六组网格、-9.2/-11.5、K1024/2048、近零补0；selection_requires_clean_input_and_cross_domain_constraints断言不降/.4pp边界、无合格/全同保留default、组合失败保留default；summary_uses_integer_totals_and_changed_subset断言20多音数据行、30+30长桶、unchanged排除、零有效null。

  网格与空桶关键断言：
  ~~~python
  self.assertEqual(abbrev_values, [-0.69, -1.4, -2.5, -3.5, -4.6, -6.9])
  self.assertEqual(fuzzy_values, [-0.35, -0.69, -1.0, -1.4, -2.0, -3.0, -4.6])
  self.assertIsNone(empty_bucket["char_accuracy"])
  ~~~
- [ ] **Step 2: 红灯。** grid/summary unittest，预期模块不存在。
- [ ] **Step 3: 实现。** scan串行调Task8，以整数先过滤再按目标匹配/整句/默认距离选择，禁止读取验收结果选参；summary交叉核对总计，产CSV/Markdown。Makefile hand-keys临时编码后cmp，相同不改源；新扰动到忽略data运行目录、历史文件不覆盖。README列出旧run1/t13a-sweep/t13-rerun替代命令。
- [ ] **Step 4: 绿灯。** 全部Python unittest和keys测试通过；Makefile dry-run显示输入只读/历史产物保留；不跑大扫描或回写默认常数。
- [ ] **Step 5: 提交。** git commit -m "feat: 版本化参数矩阵与子集汇总入口"。

### Task 10: 当前构建数据验收、门禁与合入

**Files:** Create docs/eval/2026-09-30-evaluation-reproducibility.md；update public README/CLAUDE命令与主规范状态、private欠账账本。实际产物在忽略data/experiments和data/d-batch-evidence。

**Interfaces:** 只用Task8真实新构建和实际base；报告source_commit、CLI/lxbuild/dict/dataset/config哈希，不将最终docs提交当exe源。Native末尾独立整分支审查是已选工作流的agent步骤。

- [ ] **Step 1: 冻结与真实构建。** 提交全部代码/数据/配置，源码干净后build；记录Cargo.lock/toolchain/base SHA。用原创小固定件真实build/run/scan矩阵走控制链，独立学习目录，不以mock代替。
- [ ] **Step 2: 数据测量。** 默认参数，两方案各跑hand200、long60默认48及96诊断；summary单列20多音与两长桶，全部逐句分子分母/回退/排除。hand严格生成与旧两列完全一致；两次邻键/模糊生成字节相同、Xiaohe真实changed可追溯。另对hand200做两方案各一次严格标注 --learn，核对教学分类/实际段读音/落盘重开，并记录输入对齐相对旧最高一元策略变化；学习收益门槛留E。报告已观察身份，D不选真实参数。
- [ ] **Step 3: 门禁。** cargo fmt --all --check；cargo clippy --all-targets --all-features -- -D warnings；cargo test --workspace；cargo llvm-cov --workspace --fail-under-lines 80；cargo audit；cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios；uv run --directory tools/corpus pytest -q；python3 -m unittest discover -s tools/experiments/tests -v；git diff --check。保存退出码，环境故障记录并按权限重试，门禁不并行计时。
- [ ] **Step 4: 报告与审查。** 逐项映射设计验收到具名测试/真实结果；按Native请求独立整分支审查，修复后重跑受影响检查。生产/数据修复必须新build并重测受影响结果。
- [ ] **Step 5: 账本与合入。** H02/H03/H20/H30/H32/H33/H34/H37有证据才关闭；H21/H26/H28写准备完成、E扫描开放；H35清理仍F。两仓分别提交，公开ff-only合main、主检出workspace tests；归档原始证据核对hash后清理worktree，不删主data历史输入，不push/PR。

## 完成标准与计划自审

依赖为1/2→3→4、3/4→5→6、4→7→8、6/8→9→10，执行逐项串行。Task2保真搬移、Task4数据验证，其余新增行为须有可解释红灯。

设计覆盖：§1–2对应全局边界/结构，§3对应3/4/5，§4对应4/6/10，§5对应3/9/10，§6对应5，§7对应5/6，§8对应7/8，§9对应7/9，§10对应1/2，§11对应10。五条Review Focus均有具名测试；接口消费来自前置任务，JSON字段与设计一致，无占位项。

实施计划已获用户确认，Native 十任务实施/数据测量和独立终审修补已完成；原始执行账本已归档，验收见 `docs/eval/2026-09-30-evaluation-reproducibility.md`。本地快进合入与工作树清理由控制流程执行；完整大扫描与参数回写留E，产物清理留F。
