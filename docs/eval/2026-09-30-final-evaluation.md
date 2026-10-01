# E 批最终验收与性能报告

E 的真实扫描、双方案验收与错例复测已完成。质量仍有两项未达标：历史LCCC全拼净少1字；开发集教学的跨域损失超过0.4个百分点。按冻结协议保留默认参数，未依据验收结果调参。

实测产品提交为`e944b2d1206f88fdba4fbfd994ee92fd178a5997`，专用CLI SHA256 `dfe3c30eefbbe83cabe9ee5e442ad5c24a269cfbe6176c88124b7360e953dba2`。后续提交只包含报告及集成测试的clippy豁免，产品代码、依赖和默认值不变；新提交不是旧收据的构建提交。
词库SHA256 `e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`。所有测量串行；计时期间未运行构建、测试或扫描。

## 门槛结论

| 项目 | 结果 | 依据 |
|---|---|---|
| 1：历史字符不降 | 失败 | LCCC全拼131027→131026；13条文本换序，前3集合相同，仅既有五句改变命中数 |
| 2：hand教学≥3pp | 通过 | 两方案1176→1276/1277，+7.8309pp |
| 3：hand表跨域≤0.4pp | 通过 | 全拼0.3396pp、小鹤0.2433pp损失 |
| 开发LCCC教学跨域≤0.4pp | 失败 | 全拼1.5069pp、小鹤1.3151pp；K×μ无可行点 |
| 4：普通同步路径p99≤5ms | 通过 | 四夹具×两方案×六场景×三轮×30起点；维护单列 |
| 5：历史fuzzy/typo收益 | 全拼通过 | +28.7392/+42.3649pp；小鹤旧邻键列未扰动，收益门槛不适用，新扰动完整另报 |
| 内存：堆增量≤20MiB/物理峰值≤40MiB | macOS通过 | 18进程；高水位9轮；其他平台未实测 |
| 真实词库补全与句首用户词 | 通过所测用例 | 中华人民共和国第4位；〇〇两方案内存/重开用户身份第1位 |
| 工程门禁 | 通过 | 修正测试lint、权限恢复后全部命令退出0；覆盖率96.9296% |

详细输入、排除、模式和整数分母见[参数扫描](2026-09-30-parameter-scan.md)、[质量门槛](2026-09-30-quality-gates.md)、[错例与长度桶](2026-09-30-error-analysis.md)。

## 容量场景延迟

C原夹具为纯二元和60k二元/40k三元混合，各20k用户词、50k计数、100k转移。另加计数满/转移99990和计数49990/转移满两个控制夹具，分别删原混合表末10转移/计数；哈希和容量清单保留。

每行各三轮30个独立起点，共4320次。每格为`p50/p99/max`微秒，三格对应三轮；nearest-rank，30样本p99等于max。普通Space的首次计数/转移清理在准备阶段；首次越限另测。

| 夹具/方案 | 场景 | 轮1 | 轮2 | 轮3 |
|---|---|---|---|---|
| count-full-quanpin | first_overflow | 935/989/989 | 939/972/972 | 927/970/970 |
| count-full-quanpin | hidden_revive | 173/193/193 | 172/183/183 | 171/187/187 |
| count-full-quanpin | maintain | 9657/9780/9780 | 9637/9754/9754 | 9654/9733/9733 |
| count-full-quanpin | new_word | 453/479/479 | 449/472/472 | 450/489/489 |
| count-full-quanpin | ordinary_key | 285/341/341 | 282/313/313 | 291/314/314 |
| count-full-quanpin | ordinary_space | 173/194/194 | 173/190/190 | 174/189/189 |
| count-full-xiaohe | first_overflow | 786/817/817 | 786/853/853 | 786/836/836 |
| count-full-xiaohe | hidden_revive | 15/18/18 | 14/19/19 | 15/16/16 |
| count-full-xiaohe | maintain | 9661/10146/10146 | 9651/10446/10446 | 9642/9810/9810 |
| count-full-xiaohe | new_word | 11/15/15 | 11/12/12 | 11/14/14 |
| count-full-xiaohe | ordinary_key | 293/315/315 | 287/314/314 | 287/315/315 |
| count-full-xiaohe | ordinary_space | 11/11/11 | 10/11/11 | 11/13/13 |
| mixed-quanpin | first_overflow | 928/1229/1229 | 932/1006/1006 | 944/1015/1015 |
| mixed-quanpin | hidden_revive | 172/186/186 | 171/185/185 | 173/186/186 |
| mixed-quanpin | maintain | 9663/10691/10691 | 9692/10873/10873 | 10085/12071/12071 |
| mixed-quanpin | new_word | 455/529/529 | 459/480/480 | 461/477/477 |
| mixed-quanpin | ordinary_key | 297/351/351 | 289/334/334 | 288/401/401 |
| mixed-quanpin | ordinary_space | 175/188/188 | 174/188/188 | 174/204/204 |
| mixed-xiaohe | first_overflow | 782/936/936 | 803/949/949 | 789/889/889 |
| mixed-xiaohe | hidden_revive | 16/20/20 | 15/19/19 | 15/18/18 |
| mixed-xiaohe | maintain | 9644/9712/9712 | 9626/9767/9767 | 9640/9716/9716 |
| mixed-xiaohe | new_word | 11/13/13 | 11/12/12 | 11/12/12 |
| mixed-xiaohe | ordinary_key | 303/329/329 | 299/666/666 | 288/343/343 |
| mixed-xiaohe | ordinary_space | 11/14/14 | 11/12/12 | 11/14/14 |
| pure-quanpin | first_overflow | 1252/1321/1321 | 1258/1305/1305 | 1301/4432/4432 |
| pure-quanpin | hidden_revive | 175/208/208 | 175/200/200 | 176/200/200 |
| pure-quanpin | maintain | 9651/12534/12534 | 9661/10965/10965 | 9661/10755/10755 |
| pure-quanpin | new_word | 454/473/473 | 460/478/478 | 459/527/527 |
| pure-quanpin | ordinary_key | 297/327/327 | 290/323/323 | 289/345/345 |
| pure-quanpin | ordinary_space | 168/189/189 | 168/182/182 | 169/195/195 |
| pure-xiaohe | first_overflow | 1111/1232/1232 | 1107/1172/1172 | 1107/1278/1278 |
| pure-xiaohe | hidden_revive | 15/50/50 | 15/22/22 | 15/19/19 |
| pure-xiaohe | maintain | 9593/9661/9661 | 9589/9802/9802 | 9588/9698/9698 |
| pure-xiaohe | new_word | 11/15/15 | 11/16/16 | 11/15/15 |
| pure-xiaohe | ordinary_key | 286/324/324 | 290/309/309 | 281/300/300 |
| pure-xiaohe | ordinary_space | 10/14/14 | 11/14/14 | 10/11/11 |
| transition-full-quanpin | first_overflow | 613/666/666 | 613/662/662 | 618/684/684 |
| transition-full-quanpin | hidden_revive | 174/186/186 | 176/188/188 | 174/185/185 |
| transition-full-quanpin | maintain | 9727/9808/9808 | 9704/9791/9791 | 9704/9799/9799 |
| transition-full-quanpin | new_word | 448/471/471 | 451/477/477 | 452/486/486 |
| transition-full-quanpin | ordinary_key | 284/311/311 | 284/313/313 | 284/320/320 |
| transition-full-quanpin | ordinary_space | 170/191/191 | 169/184/184 | 170/182/182 |
| transition-full-xiaohe | first_overflow | 463/503/503 | 466/512/512 | 465/501/501 |
| transition-full-xiaohe | hidden_revive | 14/15/15 | 14/18/18 | 14/15/15 |
| transition-full-xiaohe | maintain | 9743/9834/9834 | 9669/9840/9840 | 9667/9771/9771 |
| transition-full-xiaohe | new_word | 11/14/14 | 11/14/14 | 11/15/15 |
| transition-full-xiaohe | ordinary_key | 289/319/319 | 282/314/314 | 285/317/317 |
| transition-full-xiaohe | ordinary_space | 11/12/12 | 11/12/12 | 11/13/13 |

非维护最大单轮p99=4432μs；maintain最大12534μs，按协议单列而不计入同步键门槛。纯满表两方案各40000次真实Engine逐段选择建词；每1000次核对容量上限与最新用户词Static身份可见，共80个检查点。可见性检查遍历候选，并不意味着这些40000个词全部进入前三。

## 内存与高水位

与C相同的macOS独立harness，源码SHA256 `8d5956fa96c1b83f70815efd74ff83e5ca02e614d38744f01e2e12ce9f553510`。long模式用FileLearner直接40000次commit，每1000次阶段采样且记录每次commit后的堆高水位；它与上述Engine长跑是不同实验。learner模式记录打开与落盘/维护阶段。增量基准为只打开base后的heap/physical footprint。堆与物理峰值分别统计，不混用。

| 独立进程 | 最大live heap增量/MiB | 物理峰值增量/MiB |
|---|---:|---:|
| mixed-0-learner | 13.3210 | 24.3125 |
| mixed-0-long | 19.8125 | 32.5782 |
| mixed-1-learner | 13.3209 | 24.3125 |
| mixed-1-long | 19.8214 | 31.3594 |
| mixed-2-learner | 13.3366 | 24.3282 |
| mixed-2-long | 19.7693 | 31.4063 |
| mixed-3-learner | 13.3241 | 24.3282 |
| mixed-3-long | 19.6882 | 30.6250 |
| mixed-4-learner | 13.3241 | 24.3282 |
| mixed-4-long | 19.7928 | 30.6250 |
| mixed-5-learner | 13.3364 | 24.3594 |
| mixed-5-long | 19.7336 | 30.6407 |
| mixed-6-learner | 13.3208 | 24.3438 |
| mixed-6-long | 19.6919 | 30.6407 |
| mixed-7-learner | 13.3364 | 24.3594 |
| mixed-7-long | 19.7537 | 31.4063 |
| pure-0-learner | 12.2308 | 23.4844 |
| pure-0-long | 17.7020 | 29.2969 |

最大堆增量19.8214MiB，距20MiB上限约0.179MiB；物理峰值32.5782MiB。此结果仅是当前macOS/harness与夹具下的测量，不能保证iOS扩展预算。混合seed0–7和纯seed0共9轮具名full_capacity_churn_records_index_and_resident_high_water均通过，记录delta/slots/tombstones/resident与三表高水位。

## 满表实际输入、补全和句首

| 方案 | wiki评测/排除 | typing p99/μs | Space p99/μs |
|---|---|---:|---:|
| quanpin | 16461/3464 | 1376 | 656 |
| xiaohe | 19287/638 | 215 | 598 |

满表wiki使用纯二元夹具，`--learner`与`--learning on`，每条Space继续更新内存但不persist；不用于质量冷评或调参。真实补全query输入全拼zhonghuarenmin、小鹤vshxrfmb，中华人民共和国两方案均第4位。

句首单独实词库探针：用默认Engine与FileLearner，reset后显式拼选〇+〇十次；〇〇在内存和persist/reopen后均第1位且是Static用户身份，Space回调仍记用户id。仅覆盖这一个人工建词用例。另11项engine_roundtrip在合成Base上通过，覆盖首词选择、建词、重开及隐藏词复活等。

## 工程与证据核验

初次clippy失败来自新增syllable_table集成测试的unwrap；按仓库规定加测试豁免后通过，生产代码不变。初次audit与corpus因沙箱缓存权限失败，原日志保留；获准重跑均退出0，corpus13通过。

fmt、clippy全target/feature、workspace616通过/1忽略、iOS engine+learning target check、audit、corpus13及实验Python44通过。llvm-cov行覆盖13859/14298=96.9296%；lcov原始文件已保留。git diff --check通过。新Rust/Python文件和函数按800行/50行检查，未新增生产依赖/系统API。

独立校验21951项artifact/input哈希；68主质量运行、40更新补测逐例整数汇总一致，140错例切分与首选一致，4320起点和18/9进程记录完整。校验脚本与原始脚本/日志同归档，原路径与原收据不重写。

## 保留的欠账

历史门槛1及开发跨域失败保持开放。本轮四个拼写轴均为measured_grid；半音节目标匹配随参数变化，默认43380、−0.69时44220，但后者违反干净约束。简拼、半音节、fuzzy在干净约束下保留默认，纠错单轴候选为−4.6；组合跨域失败后最终全部回退默认，有限外扩过程见参数报告。11规则全开与纠错开启在干净输入上可降分，不能从扰动收益推导默认启用安全。原140修复22条，当前140分类为观察证据，不是总体错误率或唯一因果。

F已补入[E 公开索引](indexes/2026-09-30-e-evidence.md)与[JSON 明细](indexes/2026-09-30-e-evidence.json)：633组记录覆盖214/152/14个扫描子运行、68/40项质量测量、两套140条错例、12个归档二进制、8组性能命令、18个内存进程、9轮高水位及9个最终工程门禁。4320起点的完整样本由各性能命令及其日志引用追溯。原始失败门禁、替代尝试和缺少独立argv的脚本步骤分开标记。

完整本地核验6439个路径/期望SHA引用通过，公开配置及清单核验494个引用通过；索引公开文件不含本机绝对路径。扫描源码、产品测量源码及索引生成源码分别记录。F继续负责历史产物整理和远端交付；本轮不push/PR。E原始证据与ledger迁移到主检出data/e-sdd/，迁移清单保存原路径及SHA验证；公开报告文件名沿计划日期2026-09-30，实际运行2026-10-01。索引补齐不改变两项质量失败。
