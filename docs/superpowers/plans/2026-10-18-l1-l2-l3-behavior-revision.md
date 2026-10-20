# L1/L2/L3 行为修订实施记录

> 状态：行为修订已落地；本文中的未完成清单保留为历史记录。当前配置和 Provider 事实以统一架构源码为准。

## 当前配置契约

- 持久化写入使用 `ai_master_enabled`、`l2_enabled`、`l2_association_enabled`、`l2_replacement_slots`、`ai_response_speed`、`provider` 和 cloud 配置字段。
- `provider` 只有 `local` 与 `cloud`；缺失或未知值按 Local fail-closed。
- 旧 `l2_provider`、`l3_provider`、`l2ProviderMode` 只作为 decode 迁移输入，不创建分层 Provider 状态、不自动授权，保存时统一写 `provider`。
- 旧 rank/reorder 和独立续写语义不恢复；L2 只按当前合同处理尾槽候选与联想，L3 使用独立的自动纠正合同。
- 配置保存遵循 save-before-publish；失败保持 L1，generation、隐私和 endpoint 门禁继续生效。

## 当前实现边界

Swift 实现使用职责命名的 Provider、coordinator、transport、codec 和 store 文件；冻结的 wire/boundary 合同可以保留 `AIL2`、`AIL3` 等协议标签。用户界面只展示 AI、Local/Cloud 等可理解的概念，不展示内部层次或轨道术语。

本文原有的按层 Provider 配置映射、旧凭据存储迁移、分层云端实现和旧文件路径已经废止；不要据此新增实现。
