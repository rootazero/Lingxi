# 2026-09-24 引擎分期 4 合入后的开放裁决项

来源：引擎分期 4（学习与落盘）实施收口——Task 25 门槛判定、终审整分支 review 与唯一修补波。2026-09-24 用户指示合并推送，`lingxi-core` 的 `phase-4-learning` 已 fast-forward 合入 main（cc26811，盖章 76540cb）。下列各项在合入时**未裁决**，代码按实施时的假设进入了 main；每一项都要先改引擎 spec（`../../lingxi-core/docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`，标「YYYY-MM-DD 修订」）再动代码，宪法 §10。裁决后在文末追加「裁决」行并注明 spec 节号。

引用的证据：`lingxi-core/docs/eval/2026-09-24-phase-4.md`（六份基线、门槛判定、满容量延迟与内存、终审补测）。

## 一、门槛与容量（Task 25）
1. **门槛 1**：六份基线五份逐行相同；lccc-quanpin 131027 → 131026（−1 字，88.99% 不变，分桶行变、首选率与前 20 错例不变）。二分到 5 句，两版 top-3 整句集合相同、只换序 → 纯 R1 效应。spec §4 写「不降」。选项：(a) 认可为「相同」并在 §4 加容差（如 ±0.01pp 或 ±5 字）；(b) 判不过，回退 R1（会失去 fuzzy +6.5pp / typo +2.1pp）。建议 (a)。
2. **§8.2 内存上限 10MB**：满容量合成表实测常驻堆 +13.7 MiB、峰值 footprint +34–36 MiB（脏内存，非文件映射）；计划估算约 9 MB。选项：(a) 改 spec 上限为 ≤ 16MB 常驻、峰值另记（§4 引擎匿名内存 ≤ 15MB 总门槛须同步复核）；(b) 分期 5 做加载峰值与哈希表余量压缩后再测；(c) 缩容量常数。建议 (a)+(b) 记分期 5。

## 二、终审发现（需改 spec 才能修）
3. **I2 句首学习无效**：`Context::Start` 无个人插值、整句 K 条恒在前缀层前、同文本去重 → reset 后每条消息的第一个词，反复选择 / 用户词都顶不上前 3 位。建议最小改法：句首作为保留上下文 `<s>`（改 §7.3/§8.2 两处 + 代码两处 + 端到端测试钉住）。
4. **I4 加载隔离过宽**：任何非 NotFound 读错误都改名 `.corrupt`（计划 Review Focus 第 3 条写入了权限错误）；iOS 首次解锁前的 `EPERM` 会永久「丢」学习数据。建议改 §8.3：只对内容错误（非 UTF-8、首行不合法）隔离，其他 I/O 错误该表只读、`persist` 报错不覆盖。
5. **I1 满容量建词上屏**：修补波已做增量判定（建词 p99 9.4 → 6.7 ms，no-op 4.6 → 0.3 ms），剩余成本是 `Dictionary::from_entries` 重建 2 万条，仍 > 5 ms（数字已回填 `docs/eval/2026-09-24-phase-4.md`）。选项：改 §8.2 重建时机（推迟到宿主 `persist` 空闲点）或允许增量小词典（碰 §13「不做第三本词典」）。
6. **M5** 三元计入 10 万转移上限、到上限时一次删光计数 1 的条目：spec 未写死，建议明确三元单独上限或按热度淘汰。
7. **M6** spec §8.3 `TableSizes { words, counts, transitions }` 与实现 `{ user_words, counts, ngrams }` 不一致：一行 spec 更正。

## 三、spec 澄清项（实施中裁决、待回写）
8. Raw 段打断个人 n-gram 链。
9. 隐藏（热度衰减）的拼接词再次拼选即时复活可见（Task 18 裁决）。
10. 教学（`--learn`）多音字取一元最高读音，参考句 key 列未用于消歧。
11. fuzzy 终值 −1.4 落在扫参网格最低格，是否外扩网格。

## 四、实施中的 25 条裁决（SDD 账本原文，已随代码进入 main，供复核）

- L37: Task 3: DONE_WITH_CONCERNS 82fb87f; Ruling: predictions 不含用户词符合 spec §13（联想不混个人数据），不改 — 若错代价：分期 5 补一行过滤 — 记录; 用户词一元分归 Task 5
- L44: Task 4+5: DONE_WITH_CONCERNS ac04659, f0d313d; Ruling: brief 测试 E0716 改绑变量、断言不变 — 编译必需 — 无代价; 补全个人权重归 Task 6（brief 已定 completions 用 prefix_score）; review dispatched (opus)
- L49: Task 6: DONE_WITH_CONCERNS 052f62b; Ruling: 同覆盖键数下非全 Exact 完整词排在全 Exact 补全之前 = spec R2 键序（完整匹配先于全 Exact）原定，不改 — 若错代价：改键序一行 + golden; merge 两次/lookup 冗余排序 → 分期 5 性能; review dispatched (opus)
- L50: Task 14: review Important (plan-mandated): rebuild_if_changed 在 from_entries 真失败时清空 dict 并递增 epoch — Ruling: 修（保留旧词典、不递增 epoch、返回 false）— 与 spec 落盘「绝不用空表覆盖」同一精神 — 若错代价：一处分支; fix round 1 (resume sonnet)
- L54: Task 14: fix round 1 commit 2db4918 (words.rs 417 行, Ruling: 超 400 典型带、低于 800 上限，接受); re-review dispatched (sonnet)
- L58: Task 14: fix round 2 commit 3045eb6 (test-only, words.rs 472 行); re-review dispatched (sonnet); Ruling: 15+16 与 14 文件不相交且修补仅测试，实施与复审并行
- L61: Task 14: complete (1d74818 + fix 2db4918 + test 3045eb6; re-review round 2 clean on load-bearing items; Ruling: 「is_pending 断言未先 mark_if_changed 置真」判为测试强度 Minor，停放 → final fix wave（避免与 15+16 同工作树并发提交）— 若错代价：一行测试)
- L65: Task 17: BASE e50c944 (line 2), dispatched (sonnet) — Ruling: 与 15+16 审查并行（审查只读；17 只建 tsv/read.rs，16 签名照 brief 逐字）— 若错代价：17 返工一处 use
- L66: Task 9: DONE d54d346; Ruling: 退格删空不触发推迟重建 = spec 清空时刻清单原定（下一次 Escape/上屏即重建），不改 — 若错代价：一处调用; find 先查 base 使同形用户词重解析为 base id = 可接受（base id 稳定且分数不劣）; review dispatched (opus)
- L67: Task 10: BASE d54d346 (line 1), dispatched (sonnet) — Ruling: 与 9 审查并行（只碰 CLI 评测文件）
- L70: Task 18: BASE 3e306e9 (line 2), dispatched (opus) — Ruling: 与 17 审查并行（只建 tables/）
- L73: Task 10: DONE_WITH_CONCERNS fdd5c1b; Ruling: brief 测试体触发 field_reassign_with_default，函数级 allow 接受（终审波可改为结构体字面量）; review dispatched (sonnet)
- L74: Task 18: DONE c219fe6; Ruling: from_rows 的 dropped 只计超限条目（brief 原定）; LearnerConfig 不校验有限性（v1 常数固定、不接 --tune）接受; Raw 段打断 n-gram 链 = brief 对 spec 沉默处的裁决，Task 26 盖章时向用户报告是否回写 spec; review dispatched (opus)
- L75: Task 19: BASE c219fe6 (line 2), dispatched (sonnet) — Ruling: 与 18 审查并行（只建 learner.rs/testkit.rs）
- L80: Task 18: review Important (plan-mandated): 隐藏后的用户词再拼选不立即重建 — Ruling: 修，learn_joined 在 exists==false 且合法时一律返回 true（触发重建）+ 补「衰减隐藏→再拼选→立即可见」测试 — spec §8.1 建词意图含复活，Task 26 报告用户是否回写 spec — 若错代价：每次拼选一次 O(用户词数) 可见集合; fix round 1 queued until Task 19 commits (same worktree); parked minors → final fix wave: 不合法拼接文本仍记 2 份热度; context 驻留可推迟; 测试缺口 含空格文本打断链/压缩含三元与 book_keys 保活/from_rows dropped 三项
- L84: Task 20: BASE 4d0f2c9 (line 2), dispatched (sonnet) — Ruling: 与 18 复审/19 审查并行（只建 tests/properties.rs）
- L87: Task 20: DONE 0cfc146; review dispatched (sonnet); Task 21 dispatched in parallel (opus, line 1 BASE fdd5c1b) — Ruling: 不等 Task 20 审查即合并，审查只读、Task 21 在线 1 工作树，无冲突 — 若 20 需修补则再做一次 --no-ff 合并 — 代价：多一次合并提交
- L90: Ruling: Task 22 与 23 顺序执行，不开第三条线 — 两者都改 crates/lingxi-cli/tests/learning.rs（追加用例）且 23 改 main.rs，并行必然合并冲突，违反「冲突即停」规则 — 代价：少省约一个任务的墙钟时间
- L91: Task 21: DONE_WITH_CONCERNS 754899f (merge, only lingxi-learning/** + Cargo.lock) + b9dd4bf; review dispatched (sonnet) on 754899f..b9dd4bf — Ruling: 挂载时损坏文件被隔离为 *.corrupt 不算「写」，是 Task 17 规定的加载行为且 brief 测试自己断言它，不改 spec — 若错代价：spec §11.2 措辞需补一句; parked minors → final fix wave: `--learning on` 无 `--learner` 时静默忽略（可报 usage error）; 缺 `--learner` 指向不存在目录/普通文件的 CLI 测试
- L94: Task 22: DONE_WITH_CONCERNS ea91e2c; review dispatched (sonnet) — Ruling: 样例集 delta +0.00pp 属预期（你好的/你好得同键各教一次抵消），brief 只断言第一遍，学习效果门槛在 Task 25 真数据 — Ruling: 多音字取一元最高读音（brief 裁决）v1 保留，参考句 key 列可用于消歧 → Task 26 报告用户列入 spec 澄清项 — 若错代价：教学时个别多音字用户词音节键错; parked minors → final fix wave: 测试缺口 --learn 与 --limit、教学跳过超 max_keys、目录已有数据继续学、persist 失败路径; Setup 为私有而非 pub(super)（无害）
- L97: Ruling (Task 24 pre-dispatch): brief 脚本 run1.sh/t24-sweep.sh 用相对路径 ../../../data 与 target/release/lingxi，要求 cwd=工作树，而沙箱拒绝 cd 串；裁定脚本顶部自行 cd 到绝对工作树路径 /Volumes/TBU/Workspace/Lingxi/lingxi-core/.claude/worktrees/phase-4-learning，D 用绝对路径 /Volumes/TBU/Workspace/Lingxi/lingxi-core/data，调用形式 bash /abs/t24-sweep.sh；脚本不入库，无公开影响 — 代价：与 brief 文本有字面偏差，报告注明即可
- L98: Task 23: DONE 1828390; review dispatched (sonnet); Task 24 dispatched in parallel (opus, BASE 1828390) — Ruling: 审查只读且文件不相交（synth.rs/main.rs/commands/mod.rs/tests/learning.rs vs constants.rs/config.rs/spec/docs），允许并行
- L99: Ruling (Task 25 pre-dispatch): t25-*.sh 顶部 cd 到绝对工作树路径，但 make 的 DATA=../../../data 与脚本内 D=../../../data 保持相对（Makefile 的 Python 步骤对绝对路径出错，见 env 记忆）；Step 4 延迟测量期间不得有别的 cargo/评测进程——Task 24 审查若与 Task 25 并行，审查者只做静态审查、不跑 cargo — 代价：审查少一次实跑验证，Task 26 门禁会补
- L102: Task 24: DONE_WITH_CONCERNS 2fc9c7d — fuzzy_penalty −0.69→−1.4（唯一满足 hand-200 降幅 ≤1pp；fuzzy 集 +28.74pp）、correction_penalty 保持 −3.0（typo +42.37pp）；全部约束成立 — Ruling: −1.4 在网格边缘、fuzzy 集分数反而最低（87.47%，低 0.55pp），是否外扩网格属 spec 决定 → Task 26 报告用户 — Ruling: spec §7.2「拼写惩罚」与 constants.rs 常数组注释仍写旧值，属 brief 遗漏的回写位置（一致性修补、非设计变更），fix round 1 现在做（resume 同一 agent）
- L106: Ruling (顺序): 终审整分支 review（opus）+ 唯一一波修补 + 范围复审 放在 Task 25 之后、Task 26 之前——Task 26 含 --ff-only 合入 main，修补必须先于合入 — 代价：Task 26 门禁多等一轮; 修补波输入文件 final-fix-wave-minors.md（19 条）

## 追加规则

裁决后在下方追加一行 `- 第 <n> 项裁决（YYYY-MM-DD）：<结论> — <spec 路径与节号>`。
- 第 3 项裁决（2026-09-24）：句首以保留前文 `<s>` 进个人 n-gram（引擎 `Context::Start` 查 `["<s>"]`，学习层把 `Commit.context == None` 记成 `<s>` 起链），与其他前词共用 K=8、μ 上限 0.5；实测门槛 3 −0.34pp，扫参显示 K 无效（`c(<s>)` 已饱和）、μ 上限 ≤ 0.2 才过但句首建的用户词永远翻不到首位，裁决保留 0.5、门槛 3 放宽为 0.4 个百分点 — `lingxi-core/docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` §4 分期 4 门槛 3、§7.2、§7.4、§8.1–8.3、§11.1、§11.2、§13（2026-09-24 修订（分期 4，句首上下文））；分支 `phase-4-sentence-start`，评测 `docs/eval/2026-09-24-phase-4-sentence-start.md`
