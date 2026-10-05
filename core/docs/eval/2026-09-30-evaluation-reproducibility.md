# D 批：评测数据与实验复现验收

日期：2026-09-30。实施、测量与独立整分支审查修补已完成；本地合入按已批准流程执行。生产常数未修改，未 push、未创建 PR。

## 构建身份

- 源提交：`59dc426ef416762c156d1a5c210b1f91f8a49a6a`；在源码干净时由实验工具使用专用空 target 离线构建。
- Rust：`rustc 1.96.0 (ac68faa20 2026-05-25)`；Cargo：`cargo 1.96.0 (30a34c682 2026-05-25)`；Python 3.14.7。
- Cargo.lock SHA-256：`d7686cc2205b8f5b0c3a7b89744a4bb6c9ecfcc1ba860fd9ab5d15257f41776a`。
- 构建参数：`cargo build --release --locked --offline -p lingxi-cli -p lx-build --target-dir <独立目录>`；RUSTFLAGS/CARGO_ENCODED_RUSTFLAGS 未设置。
- CLI SHA-256：`5ea3444c980d570c80db23e0f25a18c3e400551678ae5c499f9c020a083461ae`。
- lx-build SHA-256：`b12388bb5562743ab146213c98ce74432f6a572454b4fba3a1150f9e6f652311`。
- 实际词库 SHA-256：`e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`，沿用 C/B 批验证的 base.lx。
- 原始记录：原工作树 `data/experiments/build-d-v3/`；逐句报告与成功收据：`data/experiments/*-v3/`；过程日志：`data/d-batch-evidence/final-review-*`。原始目录分别归档至主检出忽略目录 `data/d-sdd/experiments/` 与 `data/d-sdd/evidence/`，实测二进制另存 `data/d-sdd/binaries/build-d-v3/`。产物忽略，不包含于公开仓库。后续文档提交不冒充二进制源。

## 当前词库测量

字符匹配按参考位置比较，分子/分母均为整数；整句列为完全正确句数。默认 max_keys=48，96 是诊断配置。两方案按顺序测量，无构建或扫描并发。延迟摘要保留在原始 JSON，本批不据此替代 C 批性能报告。

|实验|方案|遍次|子集|有效/跳过|匹配/字数|字准确率|整句|
|---|---|---|---|---|---|---|---|
|hand-cold|quanpin|eval|all|200/0|1176/1277|92.0908%|149|
|hand-cold|quanpin|eval|polyphone-20|20/0|115/122|94.2623%|15|
|hand-cold|xiaohe|eval|all|200/0|1176/1277|92.0908%|149|
|hand-cold|xiaohe|eval|polyphone-20|20/0|115/122|94.2623%|15|
|hand-learn|quanpin|cold|all|200/0|1176/1277|92.0908%|149|
|hand-learn|quanpin|cold|polyphone-20|20/0|115/122|94.2623%|15|
|hand-learn|quanpin|learned|all|200/0|1276/1277|99.9217%|199|
|hand-learn|quanpin|learned|polyphone-20|20/0|122/122|100.0000%|20|
|hand-learn|xiaohe|cold|all|200/0|1176/1277|92.0908%|149|
|hand-learn|xiaohe|cold|polyphone-20|20/0|115/122|94.2623%|15|
|hand-learn|xiaohe|learned|all|200/0|1276/1277|99.9217%|199|
|hand-learn|xiaohe|learned|polyphone-20|20/0|122/122|100.0000%|20|
|long-48|quanpin|eval|all|32/28|349/390|89.4872%|13|
|long-48|quanpin|eval|long-11-15|30/0|320/354|90.3955%|13|
|long-48|quanpin|eval|long-16-20|2/28|29/36|80.5556%|0|
|long-48|xiaohe|eval|all|60/0|804/902|89.1353%|21|
|long-48|xiaohe|eval|long-11-15|30/0|320/354|90.3955%|13|
|long-48|xiaohe|eval|long-16-20|30/0|484/548|88.3212%|8|
|long-96|quanpin|eval|all|60/0|798/902|88.4701%|21|
|long-96|quanpin|eval|long-11-15|30/0|320/354|90.3955%|13|
|long-96|quanpin|eval|long-16-20|30/0|478/548|87.2263%|8|
|long-96|xiaohe|eval|all|60/0|804/902|89.1353%|21|
|long-96|xiaohe|eval|long-11-15|30/0|320/354|90.3955%|13|
|long-96|xiaohe|eval|long-16-20|30/0|484/548|88.3212%|8|

长句共 60 句、902 字，11–15 字桶 30 句/354 字，16–20 字桶 30 句/548 字。默认全拼排除 28 句/512 字，小鹤无排除；96 键全拼诊断覆盖全部 60 句。原 hand-200 仍无长句，未向历史 200 句添加样本。

## 教学与人工读音

- hand-200 两方案每次各在独立空目录教学并落盘重开。每方案 199 句 aligned、1 句 unmatched，ambiguous/raw 均 0；全部教学段读音保存在每遍 JSON。
- 回退是数据行 190“头发长长了”：最长文本段“头发长长”的静态槽仅匹配 `tou fa chang chang`，标注为 `tou fa zhang chang le`；依规范不强行改切段，明确回退。规范键与人工读音仍保留，教学回退不能冒称读音对齐成功。
- 用当前词库逐静态槽按 logp 降序、槽 ID 升序比较全部实际教学段：本集合相对旧最高一元后备策略改变读音的段数为 0。对齐算法的实际优势由低先验 hang/高先验 xing 原创固定件证明：两方案保存 `hang de`，而非仅比较输出文本。
- 第 181 行规范键 `changjiangdaqiaozhenchang` / `ihjldaqnvfih`；第 190 行 `toufazhangchangle` / `tzfavhihle`。完整 200 行经严格标注复编码与原两列完全一致；原 TSV 与两个历史扰动文件未改写。

## 扰动与来源

种子 20260930；邻键在指定方案编码后的位置独立抽样，fuzzy 不消费随机种子。每种配方真实生成两次，TSV 与 Rust 生成记录均逐字节相同。驱动 provenance 保留配置种子；确定性 Rust fuzzy 记录的 seed 为 null。

|配方|变化行/总行|小鹤实际变化|TSV SHA-256|生成记录 SHA-256|
|---|---|---|---|---|
|neighbor-q|200/200|0|`9eca0550f39fa6c3dc76cee4200ef39ec155430e8727c7cb0365b3968a879117`|`66e1b8b6d9cc1379609220141cce9c7c519eac2be662231bab545c6cd5bab5ac`|
|neighbor-x|200/200|200|`e86839905e20d132234a44cbb33e3817602ece7ea1781429c211c378d91482cf`|`86416e1d5d569f2912378994dcfc9bb9e843cf09cc959d69a9867739330fa795`|
|fuzzy|154/200|154|`57fbb790dd4c5373ee4019397bc2bde7a3918a64b262861838449c61ad05971e`|`c96357fba905cfa552424e46e178c44844b8dcd83cfa8fd3e7c52f56c495c355`|

fuzzy 的其余 46 行明确 unchanged。全部记录保留 canonical 与 typed 键、位置和规则位；不能把 unchanged 行称作纠错收益。新输出进忽略运行目录，集合角色沿 parent 继承。

## 工具控制链与冻结协议

- 真实小词库 import/count/pack 及两方案学习扫描执行成功：拼写单轴 12 子运行；25 个 K×μ 点、两方案、目标/干净/跨域各一遍，共 150 子运行。两扫描均 `no_difference`，保留默认；这些小固定件证明控制链，不用于产品选参。
- 清单校验拒绝验收集扫参、未知/重复字段、错误 SHA、中文空格路径冲突；固定外部分区按句子文本 SHA-256 首 8 字节大端 mod5，重复文本同区。分区结果重验来源行号与句子。
- run 前后复核输入和二进制；完整成功及产物哈希吻合才允许恢复。源学习表复制后只读评估，原文件哈希不变；失败子运行保留并换新目录重试。
- 冻结四轴拼写网格与 K×μ 网格，有限外扩、零边界诊断、干净输入不降及跨域 ≤0.4pp 约束；四轴组合仅在开发集复核。完整扫描、六份真实基线、最终选参和 140 条错例重分类仍归 E。
- `make hand-keys` 已真实通过临时生成后 cmp；make dry-run 证明原件只读。旧 run1/t13a-sweep/t13-rerun 的替代入口见 [工具说明](../../tools/experiments/README.md)。

## 验收映射与门禁

|设计验收|证据|
|---|---|
|§11.1 完整手工读音与多音 20 行|test_data、Rust readings 集成测试、真实 hand-key-check、上表|
|§11.2 两长桶各 30、排除与 96 诊断|test_data、empty_or_all_skipped_reports_have_null_rates、上表|
|§11.3 扰动确定性、changed、小鹤、canonical 教学|Rust readings 与 teaching_cli、真实两次生成、生成记录|
|§11.4 教学对齐/回退/重开配置|teaching 单测、teaching_cli 真实 TSV、hand-learn JSON|
|§11.5 全量 JSON、子集整数与空桶|eval_json、test_summary、真实 CLI summarize|
|§11.6 干净构建、前后哈希、失败无 success、独立目录|test_provenance/test_runner/test_scan/test_generation、真实 build/run/scan|
|§11.7–8 非正惩罚、fuzzy 全规则与测试拆分|EngineConfig 与 CLI 负例、2048 掩码独立参考、11 规则双方案、19 旧测试名保留|

- Rust workspace：613 passed、1 ignored；fmt、clippy 全 target/feature 均通过。
- llvm-cov：行覆盖率 96.94%（14,213 行，435 未覆盖），≥80% 门禁通过。
- iOS：lingxi-engine 与 lingxi-learning 在 aarch64-apple-ios check 通过。
- corpus：13 passed；实验工具：34 unittest passed；cargo audit 退出 0，无已知漏洞；git diff --check 通过。
- corpus 初跑因 uv 缓存权限失败、audit 初跑因公告库锁文件只读失败；按沙箱流程授权重跑通过，原始失败日志保留。
- 真实 fuzzy 接线发现仅适用 neighbor 的 --seed 被传入：具名测试观察失败，修复后全 Python 测试通过；新建 eb6bae5 来源记录并重跑受影响生成及全部真实控制链/数据测量。

## 留给 E/F 的事项

H02/H03/H20/H30/H32/H33/H34/H37 的 D 范围有上述证据；H21/H26/H28 仅完成工具与开发数据准备。学习收益、跨域真实扫描、双方案全部门槛、真实补全复核、最终常数与错例分类留 E；历史产物整理、远端交付与 PR 留 F。没有以本批控制链固定件关闭这些后续事项。

## 独立终审修补

整分支 `eda0e4c..198f5e5` 的 fresh-context 审查发现五项 Important，修复提交 `59dc426`。验收数据别名、复制文件或隐去 parent 的重叠文本不能改标开发角色；汇总比较完整输入身份并核对逐句 ID/文本/按键；子进程前冻结规范键与内部学习配置，进程后复核哈希；零有效 clean 对照拒绝选参；Markdown 暂存后原子替换，硬链接原输入保持原字节。五项均具名 RED→GREEN，Rust/Python 全套及所有工程门禁重新通过。遵循 Native 流程，不进行第二次审查。

随后以 `59dc426` 空 target 重新构建，串行重跑八组真实数据测量、12+150 次控制链扫描及三种各两次生成；36 行汇总的整数分子分母、排除数与先前 v2 完全一致，扰动 TSV/生成记录逐字节一致。hand-keys 与真实 CLI summarize 重新通过。旧来源记录与失败日志保留，未改写为新来源。

2026-10-01 F 修订：逐组配置相对路径、原/公开配置各自的 SHA、完整调用、输入、构建与结果定位已补入 [D 公开索引](indexes/2026-09-30-d-evidence.md) 和 [JSON 明细](indexes/2026-09-30-d-evidence.json)。该索引 Minor 已关闭。审查未裁决的敌意伪造信任边界继续保留，哈希核验不提供签名保证。

索引包含 556 组最终/历史/检查记录。最终八组测量、六次扰动生成、12/150 个控制链子运行、三个准备命令、九个工程门禁均可定位；36 行汇总逐行核对原 JSON 报告，含 hand 两个空长桶。完整本地核验 6,539 个不同路径/期望 SHA 引用通过；公开配置与清单核验 537 个引用通过。原始证据保持本地忽略，公开检出须取得指定证据与外部输入后才可作完整核验。

逐组公开配置包含实际子运行参数，保留原始共享配置的独立 SHA；清单另存路径规范化表示。相同原始清单在不同目录解析出的输入位置各自保留。materialize 将符号根展开并生成新的本地配置和清单，不覆盖归档；独立干净源码构建后的全拼与小鹤实际复跑探针均通过。

原始记录不改写；机器根在公开表示中改为符号根，公开配置另算 SHA。hand-keys 的调用来自 Make 原日志；CLI summarize 的原始驱动 argv 未保存，索引明确标为重建复跑调用并保留 missing_evidence 状态，不能把它当原命令字节证明。旧尝试与最终 v3 分开，后续文档提交不替代测量源码身份。E 的两项质量失败与 F 远端交付仍分别记状态。
