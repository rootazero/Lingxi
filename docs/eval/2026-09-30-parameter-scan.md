# E 批真实开发集扫参与冻结结果

执行完成于北京时间2026-10-01 03:16:19。扫描源码78b14e919c190d44ade9e381f7ea2f3c5cdea452，词库SHA256 e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b。协议见[设计补充](../superpowers/specs/2026-09-30-final-evaluation-design.md)。冻结后禁止根据验收结果再调参。

## 输入与执行

完整固定开发分区：wiki3912、LCCC3993。开发用LCCC3986行，显式排除与既有hand验收文本重叠的7行；完整3993分区保留。全量历史数据已被观察，不能称为新封存样本。超48键行按方案正常排除，未缩短真实句子。所有外部读音来自全拼与小鹤键对唯一恢复并经Rust编码往返核验。

拼写214个子运行、学习152个、组合14个均成功。学习初始25个K×μ点完整；简拼、半音节、fuzzy各补0诊断，没有触发负端或K外扩。所有拼写边界标measured_grid；学习μ标constraint_boundary。冻结收据及三个矩阵共3878项产物哈希复核一致。

## 单轴选择

拼写扫描固定correction和z_zh/in_ing/n_l开启，干净约束相对相同开关下的默认惩罚，且全拼与小鹤分别要求不降。产品默认开关保持关闭。

| 轴 | 开发候选 | 选择理由 |
|---|---:|---|
| abbrev | -3.5 | default_best |
| partial | -3 | default_best |
| fuzzy | -1.4 | default_best |
| correction | -4.6 | development_candidate |

四轴组合干净匹配108811→110458/127981，目标匹配248136→253160，目标整句12496→12983。每个域与方案整数记录保留在矩阵summary.csv及逐点report.json中。上述匹配分母包含多个开发集合对照，不能当作单个数据集准确率。

## 学习与组合约束失败

学习K×μ扫描以无learner的冷态wiki开发结果约束跨域损失≤0.4个百分点；全部25点没有合格配置，返回no_eligible_configuration，并保留K8、μ0.5。不能将默认参数解释为满足跨域门槛。

随后在产品默认开关下比较全部默认与拼写候选加学习默认；两配置训练匹配均61047/61622，跨域结果相同：

| 方案 | wiki冷态匹配 | 挂载LCCC教学表匹配 | 分母 | 损失/百分点 |
|---|---:|---:|---:|---:|
| 全拼 | 23811 | 23392 | 27806 | 1.506869 |
| 小鹤 | 33782 | 33275 | 38553 | 1.315073 |

组合clean约束通过、cross约束失败。按既定协议回退全部默认：abbrev=-3.5、partial=-3、fuzzy=-1.4、correction=-3、K=8、μ=0.5，reason=combination_failed，selected_cross_passes=false。冻结只标记选参结束，不能标记质量门槛通过。

## 原始证据

本地原始目录data/e-batch/scans-v2：spelling-matrix、learning-matrix、interaction、candidate-config.json、frozen-config.json；隔离构建data/e-batch/build-scan-v2/build.json。构建收据SHA256 bee4e92911fc97ab52f31f22cf53156f5a5e9670c2ce44db9ef23897f0d0d014，清单SHA256 3bc949fb6c24666e44d679a078014e6154f9c4737c5956f8165e873345769609。原始执行脚本、配置、日志、教学表、收据与ledger已归档到data/e-sdd；[E 公开索引](indexes/2026-09-30-e-evidence.md)与[JSON 明细](indexes/2026-09-30-e-evidence.json)提供214/152/14个子运行的实际参数、完整调用及原/公开表示SHA。冻结回退与跨域失败保持原结论。
