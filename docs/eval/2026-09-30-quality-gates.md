# E 批冻结配置的双方案质量验收

执行于2026-10-01。全部参数保留默认，冻结原因是开发组合跨域约束失败；此后未用验收结果选参。
实测产品源码`e944b2d1206f88fdba4fbfd994ee92fd178a5997`；词库SHA256 `e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`。
数据与选参细节见[参数报告](2026-09-30-parameter-scan.md)。表中全量历史数据含开发分区，不是新封存验收集。

## 固定验收与历史对照

| 集合/方案 | 评测 | 排除 | 字匹配 | 整句 |
|---|---:|---:|---|---:|
| heldout-wiki-acceptance-quanpin | 13237 | 2776 | 97427/113522 (85.8221%) | 6910 |
| heldout-wiki-acceptance-xiaohe | 15496 | 517 | 137125/156641 (87.5409%) | 7777 |
| heldout-lccc-acceptance-quanpin | 15165 | 828 | 104953/117982 (88.9568%) | 8932 |
| heldout-lccc-acceptance-xiaohe | 15814 | 179 | 117322/130605 (89.8296%) | 9202 |
| hand-200-quanpin | 200 | 0 | 1176/1277 (92.0908%) | 149 |
| hand-200-xiaohe | 200 | 0 | 1176/1277 (92.0908%) | 149 |
| heldout-wiki-quanpin | 16461 | 3464 | 121238/141328 (85.7848%) | 8553 |
| heldout-wiki-xiaohe | 19287 | 638 | 170907/195194 (87.5575%) | 9650 |
| heldout-lccc-quanpin | 18955 | 1031 | 131026/147233 (88.9923%) | 11173 |
| heldout-lccc-xiaohe | 19768 | 218 | 146444/163032 (89.8253%) | 11506 |

## 门槛1：逐句重建对照

旧引擎3cd1293重建后六组整数与分期3.5公开报告完全一致。复用了旧CLI的输入解析和转换语义，逐行校验数据行/物理行/原句/按键/排除身份；完整预测保存在本地JSONL。

| 集合/方案 | 旧匹配 | 新匹配 | 假设变化句数 |
|---|---:|---:|---:|
| heldout-wiki-quanpin | 121238 | 121238 | 5 |
| heldout-wiki-xiaohe | 170907 | 170907 | 0 |
| heldout-lccc-quanpin | 131027 | 131026 | 8 |
| heldout-lccc-xiaohe | 146444 | 146444 | 0 |
| hand-200-quanpin | 1176 | 1176 | 0 |
| hand-200-xiaohe | 1176 | 1176 | 0 |

字面“不降”仍失败：LCCC全拼净少1字。完整比较发现13条首选文本变化，均保留相同前3集合；只有既有五句改变命中字数，另8句换序但命中数不变。已知R1例外不引入一般容差；完整变化明细如下。

| 行/按键 | 旧命中 | 新命中 | 前3集合相同 |
|---|---:|---:|---|
| heldout-wiki-quanpin:2425 `yonglaitishuidejiegaohelulu` | 3 | 3 | True |
| heldout-wiki-quanpin:4554 `yujiazhuzhan` | 0 | 0 | True |
| heldout-wiki-quanpin:4602 `jindengchaodejiusu` | 2 | 2 | True |
| heldout-wiki-quanpin:7623 `shuzhaiyekaiyouzhuangongmaochurudexiaomen` | 3 | 3 | True |
| heldout-wiki-quanpin:13015 `jiewangxingzhizhuheyouliexingzhizhu` | 0 | 0 | True |
| heldout-lccc-quanpin:408 `yisishineichanghoumianjipaihaiburuzaikantaiyo` | 13 | 14 | True |
| heldout-lccc-quanpin:1335 `heidameizinitingshagene` | 6 | 4 | True |
| heldout-lccc-quanpin:7701 `zhenshitaiyouxuannianla` | 6 | 3 | True |
| heldout-lccc-quanpin:14898 `erqiewoshangciwudianduoleyicanjican` | 10 | 11 | True |
| heldout-lccc-quanpin:15375 `fanzhengshaokanba` | 2 | 4 | True |
| heldout-lccc-quanpin:15666 `haiburuwozaigongdibanzhuannahuine` | 9 | 9 | True |
| heldout-lccc-quanpin:15780 `annindefenfuzhengzaiban` | 0 | 0 | True |
| heldout-lccc-quanpin:16521 `womingtianwenwenlaoshiha` | 7 | 7 | True |

## 门槛2与3：原样回忆及跨域

| 方案 | hand冷态 | hand教学重开 | 提升/百分点 | wiki冷态 | 挂载hand表 | 损失/百分点 |
|---|---|---|---:|---|---|---:|
| quanpin | 1176/1277 (92.0908%) | 1276/1277 (99.9217%) | 7.8309 | 121238/141328 (85.7848%) | 120758/141328 (85.4452%) | 0.3396 |
| xiaohe | 1176/1277 (92.0908%) | 1276/1277 (99.9217%) | 7.8309 | 170907/195194 (87.5575%) | 170432/195194 (87.3142%) | 0.2433 |

两方案教学各200句，199 aligned/1 unmatched；第190行仍按既定最长词/一元读音回退，未改人工“长”读音。高回忆率证明学过句子的再现，不证明泛化。开发集LCCC教学跨域失败与上述hand教学结果是独立实验。

## 门槛5：旧配方兼容与真实扰动

| 旧配方/方案 | 关 | 开 | 提升/百分点 |
|---|---|---|---:|
| typo/quanpin | 543/1277 (42.5215%) | 1084/1277 (84.8865%) | 42.3649 |
| typo/xiaohe | 1176/1277 (92.0908%) | 1147/1277 (89.8199%) | -2.2709 |
| fuzzy/quanpin | 750/1277 (58.7314%) | 1117/1277 (87.4706%) | 28.7392 |
| fuzzy/xiaohe | 769/1277 (60.2193%) | 1164/1277 (91.1511%) | 30.9319 |

旧全拼阈值为fuzzy≥22.79、typo≥40.25个百分点。旧typo小鹤列未扰动，不能据此证明双拼纠错收益。旧扰动曾按原句重新选读音，181/190人工读音不完整；只作历史兼容。新扰动保留人工读音和生成收据，不能与旧配方收益混称同一实验。

### 新配方与个人词库的完整矩阵

cold不挂表；learner挂各方案独立hand教学表、关闭更新。fuzzy-subset仅z_zh/in_ing/n_l，fuzzy-all为11规则。每个模式含canonical干净对照。

| 运行 | 字匹配 | 整句 | 评测/排除 |
|---|---|---:|---|
| clean-quanpin-cold-off | 1176/1277 (92.0908%) | 149 | 200/0 |
| clean-quanpin-cold-correction | 1165/1277 (91.2294%) | 145 | 200/0 |
| clean-quanpin-cold-fuzzy-subset | 1173/1277 (91.8559%) | 148 | 200/0 |
| clean-quanpin-cold-fuzzy-all | 1168/1277 (91.4644%) | 145 | 200/0 |
| clean-quanpin-cold-all | 1156/1277 (90.5247%) | 141 | 200/0 |
| neighbor-quanpin-cold-off | 508/1277 (39.7807%) | 0 | 200/0 |
| neighbor-quanpin-cold-on | 1089/1277 (85.2780%) | 109 | 200/0 |
| fuzzy-quanpin-cold-off | 748/1277 (58.5748%) | 34 | 200/0 |
| fuzzy-quanpin-cold-subset | 1116/1277 (87.3923%) | 120 | 200/0 |
| fuzzy-quanpin-cold-all | 1085/1277 (84.9648%) | 109 | 200/0 |
| clean-quanpin-learner-off | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-quanpin-learner-correction | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-quanpin-learner-fuzzy-subset | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-quanpin-learner-fuzzy-all | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-quanpin-learner-all | 1276/1277 (99.9217%) | 199 | 200/0 |
| neighbor-quanpin-learner-off | 583/1277 (45.6539%) | 0 | 200/0 |
| neighbor-quanpin-learner-on | 1196/1277 (93.6570%) | 150 | 200/0 |
| fuzzy-quanpin-learner-off | 801/1277 (62.7251%) | 46 | 200/0 |
| fuzzy-quanpin-learner-subset | 1221/1277 (95.6147%) | 169 | 200/0 |
| fuzzy-quanpin-learner-all | 1200/1277 (93.9702%) | 159 | 200/0 |
| clean-xiaohe-cold-off | 1176/1277 (92.0908%) | 149 | 200/0 |
| clean-xiaohe-cold-correction | 1146/1277 (89.7416%) | 137 | 200/0 |
| clean-xiaohe-cold-fuzzy-subset | 1173/1277 (91.8559%) | 148 | 200/0 |
| clean-xiaohe-cold-fuzzy-all | 1165/1277 (91.2294%) | 143 | 200/0 |
| clean-xiaohe-cold-all | 1131/1277 (88.5670%) | 132 | 200/0 |
| neighbor-xiaohe-cold-off | 669/1277 (52.3884%) | 0 | 200/0 |
| neighbor-xiaohe-cold-on | 1119/1277 (87.6273%) | 128 | 200/0 |
| fuzzy-xiaohe-cold-off | 767/1277 (60.0626%) | 34 | 200/0 |
| fuzzy-xiaohe-cold-subset | 1164/1277 (91.1511%) | 144 | 200/0 |
| fuzzy-xiaohe-cold-all | 1144/1277 (89.5850%) | 137 | 200/0 |
| clean-xiaohe-learner-off | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-xiaohe-learner-correction | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-xiaohe-learner-fuzzy-subset | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-xiaohe-learner-fuzzy-all | 1276/1277 (99.9217%) | 199 | 200/0 |
| clean-xiaohe-learner-all | 1276/1277 (99.9217%) | 199 | 200/0 |
| neighbor-xiaohe-learner-off | 728/1277 (57.0086%) | 1 | 200/0 |
| neighbor-xiaohe-learner-on | 1273/1277 (99.6868%) | 197 | 200/0 |
| fuzzy-xiaohe-learner-off | 826/1277 (64.6829%) | 46 | 200/0 |
| fuzzy-xiaohe-learner-subset | 1275/1277 (99.8434%) | 198 | 200/0 |
| fuzzy-xiaohe-learner-all | 1275/1277 (99.8434%) | 198 | 200/0 |

### CLI更新开关补测

挂表后的`learning off`仍用个人表排序，`on`还在每句Space上屏时继续更新内存。40项补测每项从同一教学表的独立副本开始，未persist，前后三个文件哈希不变。

| 运行 | 字匹配 | 整句 |
|---|---|---:|
| clean-quanpin-off-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-off-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-correction-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-correction-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-subset-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-subset-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-all-fuzzy-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-all-fuzzy-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-all-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-quanpin-all-updates-on | 1276/1277 (99.9217%) | 199 |
| neighbor-quanpin-off-updates-off | 583/1277 (45.6539%) | 0 |
| neighbor-quanpin-off-updates-on | 580/1277 (45.4190%) | 0 |
| neighbor-quanpin-on-updates-off | 1196/1277 (93.6570%) | 150 |
| neighbor-quanpin-on-updates-on | 1197/1277 (93.7353%) | 150 |
| fuzzy-quanpin-off-updates-off | 801/1277 (62.7251%) | 46 |
| fuzzy-quanpin-off-updates-on | 823/1277 (64.4479%) | 46 |
| fuzzy-quanpin-subset-updates-off | 1221/1277 (95.6147%) | 169 |
| fuzzy-quanpin-subset-updates-on | 1218/1277 (95.3798%) | 167 |
| fuzzy-quanpin-all-updates-off | 1200/1277 (93.9702%) | 159 |
| fuzzy-quanpin-all-updates-on | 1197/1277 (93.7353%) | 157 |
| clean-xiaohe-off-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-off-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-correction-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-correction-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-subset-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-subset-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-all-fuzzy-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-all-fuzzy-updates-on | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-all-updates-off | 1276/1277 (99.9217%) | 199 |
| clean-xiaohe-all-updates-on | 1276/1277 (99.9217%) | 199 |
| neighbor-xiaohe-off-updates-off | 728/1277 (57.0086%) | 1 |
| neighbor-xiaohe-off-updates-on | 726/1277 (56.8520%) | 1 |
| neighbor-xiaohe-on-updates-off | 1273/1277 (99.6868%) | 197 |
| neighbor-xiaohe-on-updates-on | 1273/1277 (99.6868%) | 197 |
| fuzzy-xiaohe-off-updates-off | 826/1277 (64.6829%) | 46 |
| fuzzy-xiaohe-off-updates-on | 841/1277 (65.8575%) | 46 |
| fuzzy-xiaohe-subset-updates-off | 1275/1277 (99.8434%) | 198 |
| fuzzy-xiaohe-subset-updates-on | 1275/1277 (99.8434%) | 198 |
| fuzzy-xiaohe-all-updates-off | 1275/1277 (99.8434%) | 198 |
| fuzzy-xiaohe-all-updates-on | 1275/1277 (99.8434%) | 198 |

## 证据边界

质量主矩阵68项、更新补测40项均有完整逐例JSON/Markdown、输入与教学表哈希、精确命令和退出证据。原始目录data/e-batch/quality、update-switches、compatibility已归档到data/e-sdd；失败描述符及成功恢复日志在quality/rejected。[E 公开索引](indexes/2026-09-30-e-evidence.md)与[JSON 明细](indexes/2026-09-30-e-evidence.json)提供逐组参数、调用及SHA，保留失败和最终状态。质量报告中的延迟不用于最终性能门槛，性能另行串行隔离测量。
