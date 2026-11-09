# 2026-11-09 泛化短表达验收

## 本地验收 checkpoint 的边界

本地 checkpoint 仅为可复现测量冻结源码，不表示发布、合并或全部验收通过。用户已同意在必要修复后建立本地 checkpoint；未授权 merge/push。正式的测量产物及原始日志置于 `/tmp/lingxi-acceptance-20261109T0840/`，不得覆盖主工作目录词库产物。

## 复核发现与修复

- 七项独立专项审查已全部返回：testing、maintainability、security、performance、simplification、state-machine、Rust/native adversarial。不是上一轮未结束的 fork 审查。simplification 无发现；其余正确性发现均列入本轮修复，分配开销仍须实测。
- 66 条 L1 fixture 的小鹤编码原来不符合项目编码器。改为由 `DoublePinyinScheme::builtin(Xiaohe).encode` 核验 canonical reading 与两种键串，不改目标答案、split 或 family。旧小鹤测量作废。
- 真实回放的数据集入口原来固定为 legacy。入口及计数断言现在遵循 dataset selector；嵌套 fixture 的 prompt identity 仍以 repository root 读取。
- productive-short 的发布判定必须具备 proposal/published 人工语义标签、L1 snapshot、六阶段三重复完整记录、模型 sidecar、参数一致性及正常 L1 控制证据。记录 identity 必须与 sidecar 对应；synthetic 结果不能成为模型质量结论。
- L1 可见目标经合法去重而没有 L2 候选时，不算失败。保留 L2-only 原始统计，productive-short 的保留质量门使用实际 visible target；legacy 的 85%/70% 门槛不变。
- 冻结词表只对被部分裁剪的读音组按剩余比例归一；完整保留的组不改原始行。成员、读音、weight、flags 不变。
- report/NOTICE 与冻结 TSV 的别名，包括不存在父目录内的 `..`，必须拒绝；原子写入与既有 hard-link/symlink 防护保留。

## checkpoint 前实跑

- Python evaluator：32 tests、67 subtests 通过。
- Rust retained vocabulary：9 tests 通过；L1 fixture 合同及编码校验通过，正式资源用例仍是显式 opt-in。
- Swift productive-short 入口及整个 `GeneralExpressionQualityTests` 离线执行通过；真实 Provider 用例无 live 授权配置时必须 skip，不计入真实模型质量。
- 本轮完整 Rust workspace、clippy、release 构建在最后路径别名回归前通过；最后回归已单独通过，后续仍需按 checkpoint 重建测量二进制。
- `/verify` 声明的 build、lint 通过；pregate 对 11 个 Swift/Make/L2 JSON 路径报告 **UNMAPPED**。已有对应显式 Rust/Python/Swift测试，但不得把 UNMAPPED 写成工具通过，也不为取得绿色改动 checker 配置。

## 现有正式资源的初测

资源实际上存在于主工作目录 `core/data/out/base.lx` 与 `domain.lx`，不是全局缺失。隔离 worktree 必须显式引用绝对路径。首个真实 FFI 用例 `yishuru` 失败，前五项为 `以输入 / 艺术如 / 艺术入 / 以书入画 / 艺术`。这不是修复后的正式准确率通过；完整对照、冻结成员重计数、两种输入方案和上屏验收仍需继续。

## 尚未完成的验收

1. checkpoint 下现有资源与冻结重计数资源的完整准确率及对照。
2. 同机串行延迟 P50/P95/P99、内存峰值和分配测量。
3. 通过原 Preferences UI 准备隔离模型配置后，明确 origin/model/请求上限/成本再请求；不读取或复制个人 key、不发送个人输入历史。
4. 已安装 IME 的备份、临时替换、隔离配置、测试与 SHA-256 恢复；不得改个人学习目录。
5. 最终审查记录与 PASS/FAIL/BLOCKED/NOT MEASURED 的逐项结论。
