# macOS Track B/C 完整设计批准

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 本批准记录保留其历史批准事实；其中 Apple FM 本地重排、独立 Continuation 和旧 Track C 手动语义已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` §16 覆盖。当前实现必须遵守新 spec；不冲突的 Scheduler、隐私、权限和事务约束继续有效。


记录日期：2026-10-12（宿主本地日期；设计稿原文件日期 2026-10-13 沿用）。

用户在完整设计审阅请求后明确回复「批准，继续」。批准对象为 `docs/superpowers/specs/2026-10-13-macos-track-bc-ai-design.md` 的完整产品设计，包含按 `docs/research/AI定位.md` 对齐的三层三轨、唯一 Scheduler、Apple FM 本地重排与独立 Continuation、显式 Track C 双预览和受限自产范围写回。默认首选策略及 §12.1 的首版范围一并确认。

设计记录已更新状态行，SHA-256：`0bbbe92b283de3488ebdc4403bba2f507fc971ada0d6fb33201d8f10d2de4fef`；代码基线：`7d4db06fc8d477d77fb950bb960614c5e1488357`。首选/续写语义经独立审查 APPROVE；该结论不等于代码或真实模型验收。

下一阶段按 writing-plans 制定可审阅实施计划，冻结 G0 的具体接口、容量和验收参数。不得触碰根工作树 `/Volumes/TBU4/Workspace/Lingxi`；不改变已有导航预算、封存实验或 main/install/native checkpoint。Wokey 正式启用仍须满足设计 §9.2 的凭据与供应商隐私要求，当前只可推进受控 mock 接缝，不能将长期 BYOK 原型视为已满足根宪法。
