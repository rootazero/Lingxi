# 设置对齐最终复审修复契约

**2026-11-11 修订**：最终181路径候选独立复审确认三项，限定在原owner修复，不新增引擎/状态机/设置存储。原报告和92.10%覆盖率保留为修复前证据，改后刷新受影响的最终测试和覆盖率。

## 语音验证有界

共享 `VoiceRefinementPolicy` 在 LCS 前拒绝超出既有相对长度限制的候选；最长公共子序列只计算最多262144个DP单元。优先剥离共同前后缀，若已证明的保留字符数满足既有50%保留门槛则无需DP，否则剩余矩阵超过预算时拒绝并走现有原文fallback。普通短文本沿用精确LCS，长文本的相同字母数字/标点修饰不因预算被拒绝；大幅重排的长文本允许保守回退，不以堵塞MainActor为代价追求接受。脚本/locale/不相关续写检查继续有效，不改发送、脱敏、generation或实时准入门禁。测试长重排工作拒绝、原文/小编辑接受、64KiB内巨型inner content拒绝及正常错误回退，不用不稳定的墙钟断言冒充真机延迟。

## 统计日滚动

Rust继续不读时钟。Swift实际键盘host创建时注入日读取闭包，保留显式固定日期fixture语义；在同handle的统计记账/读取操作前刷新日期（变化时才调用原有ABI setter），所有C调用保持borrow深拷贝顺序。测试同一活动host从一天切到次日的提交和today/weekly统计，重复读取不得改变合计或学习门禁。Settings transient host沿用自己的当前日期读取，不开timer、后台任务或新Rust ABI。

## 本机提供方状态

Cloud/AI设置展示真实 `IOSSystemFoundationModelBackend.availability`，区分设备不支持、Apple Intelligence未启用、模型未就绪、未知原因和可用；文案明确能力不等于AI已启用/推理成功，无隐式Cloud回退。状态在页面重新出现/刷新时读取，测试通过既有依赖注入风格给出能力状态，不运行模型或权限交互。保留“本机/云端”真实选择和L1退化，不能把未实现功能写为平台禁止。

## 验证

三项集中一个修复波次，各行为RED→最小GREEN。新Swift测试用Swift Testing；真实native rollover、实际UIKit状态刷新、共享policy和真实受控voice-refiner边界验证。之后运行shared/ordinary/native/full Xcode与变更macOS消费者、静态和生产包校验，并重算最终源码哈希绑定覆盖率。Rust源码/脚本未变时不得为Swift修复无谓重建Rust；当前receipt仍须实际验证。真机仍是独立必需验收，不由模拟器或注入结果代替。
