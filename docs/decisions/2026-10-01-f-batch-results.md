# F 批证据、整理与交付状态

日期：2026-10-01。用户已确认 F 书面设计与九任务计划，沿用 Native：根代理串行实施，任务循环后一次独立整分支终审。F1–F6完成，主检出已经快进合入；按用户具体确认推送交付分支并创建PR，尚未远端合并。

## 已完成的索引与追溯

- D556组：八组最终测量、六次生成、12/150控制链、三个准备步骤、九个工程门禁及36行汇总；full6539/public537引用通过。D终审公开逐组配置、命令与SHA的Minor关闭。
- E633组：214/152/14扫描子运行、68/40质量与更新补测、当前/历史各140错例、12归档二进制、8性能命令、18内存进程、9高水位及9最终门禁；full6439/public494引用通过。
- 公开索引生成源6e492a58b2e1dca2486b8092268f5fe381e91fd0，索引提交f30d442，最终主检出/交付分支daa7c138866bfc518b6662b9cf386f01eac8c84f。测量源仍是原收据中的59dc426、78b14e9、e944b2d等，不以索引或文档源替代。
- 公开路径转换后另算SHA，保留原字节身份；实际子运行参数覆盖共享配置，规范化清单保留相对目录语义。干净源码91c55c8独立构建、materialize新配置与清单后的全拼/小鹤真实复跑均通过。
- 89项实验工具测试、Rust616项/1忽略通过；公开包无本机绝对路径，文件≤800行，新增函数≤50行。最终选中配置641份在新目录物化并通过真实加载器（D178/E463，失败0）。
- 公开技术追溯：lingxi-core/docs/eval/indexes/2026-10-01-backlog-trace.md。私有H编号留本仓库，不复制到公开索引。

## 历史追溯结果

H05/H06：检索两仓库留存.superpowers文档、私有决策文档及公开Git全分支docs/CLAUDE历史，仅找到编号与后续描述，原审查正文和两处原措辞未恢复，继续开放。当前TableSizes等已修项不能代替缺失正文。

H07：核对4fb2699574c48c9bde02cfd4623895c99f1244be修改metrics.rs注释与report.rs统计分母。分类偏差已登记，按批准设计保留历史。

H11/H40保持质量失败；两批索引完成不扩大旧门槛容差，不调参数。iOS真机、SpanCache和后续AI/FFI/宿主/语音/iOS规范继续独立规划。哈希信任边界无签名保证。

## 终审、整理及验收

唯一独立终审发现2Critical、5Important，根代理保留评级并完成一次RED→GREEN修补；完整89项测试通过，没有重派审查。修补涵盖输出覆盖保护、原子拒绝覆盖的恢复与回滚、冷态字段和相对路径、明确typed/canonical入口、原始矩阵/索引选择及发布前全量校验。真实二进制typed使用hade、canonical使用haode。Minor与拒绝判断均为空。

98项56,201,429B可逆隔离；2项111,568,464B唯一词库原位保留；释放0B。原有脚本与结果先保留副本并校验，D/E原始归档不变。

完整工程门禁fmt、clippy、Rust、Python、corpus13、llvm-cov96.9296%、iOS目标check、cargo audit通过；cov/iOS/audit/corpus门禁源08a6b92，F最终只改实验工具与文档，Rust/Cargo实现未改。交付源码再次fmt/clippy、Rust616/1忽略及Python89通过；主检出合入后Rust/Python和D/E public/full再次通过。

原F审计分支evidence-index-delivery停于555c97b，保留本地。它曾提交271,892,873B中间索引对象，不能直接正常推送；另从安全祖先fbc6f7e构建delivery/engine-backlog-a-f，证明实验工具树与终审修补版一致。新分支保留既有main/A–E/4fb2699历史；全部新增可达对象低于100MiB，最大9,872,338B。无强推、无旧历史重写。

主检出与交付分支当前同为daa7c13。本批审查、门禁、根映射、配置验证、独立探针源码及二进制保存在lingxi-core/data/f-sdd，归档清单逐文件校验。原始工作树根映射另存，不改原收据；主检出使用独立操作根映射。

## 远端状态

发布前实时只读核对公开远端main为dac05ba45be08f050c74d998a061d868532b35fe，开放PR0；私有远端main为64d987ba563dd46c5da0f5fb441486f828c965be。用户随后确认具体发布，成功推送delivery/engine-backlog-a-f并创建目标main的PR：https://github.com/rootazero/lingxi-core/pull/1，范围包含此前未推送A–F。

git ls-remote及gh pr view核验远端head为daa7c138866bfc518b6662b9cf386f01eac8c84f，main仍为dac05ba，PR为OPEN非draft。准确提交、文件、终点、正文及发布收据位于lingxi-core/data/f-sdd/remote。2026-10-01 06:49:42 UTC时GitGuardian通过，CI仍运行。F6远端交付完成；未合并PR，未推送私有仓库。归档后的发布收据另存ledger/task-9-publication.md，既有归档不改写。

三个用户未跟踪Markdown、有效base、唯一历史对照和D/E原始归档保持原样。
