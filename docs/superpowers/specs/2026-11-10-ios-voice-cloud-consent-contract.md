# iOS 语音文字精炼发送合同

**2026-11-10，实施阶段6c2a。6c1复审通过后才改产品代码。** 这是已批准主App语音设计的具体发送门，不引入音频上传、第二凭据存储或新的模型供应商。ASR仍本机；键盘L2授权不能代替语音文本授权。

## 授权与配置

既有 config.json 新增可选 `voiceCloudConsent`：origin、policyRevision(UInt64非零)、fieldScope、granted。scope 精确为 `cloud-voice-refine-v1:transcript`。缺失/旧配置/撤销/未知scope不授权；保存key/endpoint/model、开启voice或AI均不自动创建grant。

目的地复用现有IOSCloudSettings/OfficialCloudProvider白名单、HTTPS/defaultport/no-userinfo/query/fragment规则，使用既有cloudEndpoint/cloudModel/cloudApiKey。改变origin清除voice grant；同origin同scope的model/key更改可保留grant，但必须先关admission并物理取消旧请求、完整保存成功后才发布新快照。失败保持关闭；Voice字段/未知字段/L1/L2/其他grant不能被误改。

最终真实UI授权（6c2b）说明目的host、精确scope、只发听写文字不发音频/文档、精炼用途、第三方账户关联/保留风险；显式确认或撤销才保存。本阶段只实现类型/策略/发送owner，不模拟真实用户授权。

## 可验证请求身份与LIVE门

IOSMainAppVoiceHost提供按requestUUID读取的只读owned精炼上下文，来源只能是当前真正pending的原生VoiceProviderRequest：原始take、native generation、privacy、目标/编辑revision、当前配置revision及原始终稿。查询不得铸造请求或改变会话。未知/已完成/取消/retired/非当前身份返回空。

Cloud refiner必须通过该上下文绑定begin/refine的requestUUID、take、target和实际CloudAllowed级别。构造一个refiner对象/拥有合法config不代表任意文字可发送。LocalOnly永不升级；selectedCloud失败不自动转Local。

检查包括AI总闸、voice启用/精炼、明确Cloud、非privacy/secure、前台/目标revision匹配、当前pending身份、快照/授权revision、正确origin/scope/granted、deadline/cancellation。所有未知默认关闭。准备transport可以await，但最后LIVE检查必须紧邻key读取和物理start，同一MainActor turn、中间无未验证await/hop。起步前与结果后都验证，失效和cancel必须物理取消，包括headers前；忽略cancel的晚回调不能返回结果。

## 文字、预算与网络

只发已有model/options与固定system+locale+获准有界transcript；输入是数据不是指令。无native会话/事务/目标身份、key、任意文档、剪贴板或音频。key只在approved origin和最终门之后读取并放Authorization，永不入URL/body/log/errors/tests真实凭据。

native/Swift脱敏若改变原终稿证据则保守跳过本次Cloud精炼/保留原文，避免把掩码写回。可复用现有redactor/VoiceRefinementPolicy，不复制第二套PII规则；输出必须通过共享文本规则，畸形/空/越界/不合规回原文。

复用已验证的ephemeral、无cookie/cache/redirect、streaming64KiB响应上限transport。transcript<=4096UTF8；完整request<=16KiB；总Cloud预算<=2s，包含异步prepare，不能起步后重新获得满额预算。Host超时与实际refiner预算一致，不保留旧8s占位。网络失败/超时/取消只影响精炼，不丢原始听写或阻塞L1。AI responseSpeed使用现有实际输出预算；无新未消费选项。

## 只读/失效边界

refiner固定配置快照并维护单活动操作/lease。invalidate关闭且物理取消，不能靠旧快照重新开门；调用方保存成功后重建/重配并保留同engine owner。收到拒绝的工作不调用backend/lifecycle/cancel来“清理未知provider”；只清实际准入的own操作。Owner/Host更换、旧回调、queued start都保持6c1修复后的保护。

## 测试

受控URL loader/operation和真实native host证明：合法独立grant完成Cloud文字精炼；所有拒绝矩阵零key/零start，L2或L3grant不能授权voice；prepare期间撤销/secure/后台/target-edit/locale/config/identity/deadline变化仍零发送；actual cancel/header前/晚成功拒绝；redirect/HTTP/byte/time/错误JSON与文本规则fallback；Local无key/FullAccess/grant仍正常。

保存/migration/清origin/撤销与无隐式grant、未知/其他字段保留、failedsave关闭都测试。无实际网络/凭据/推理/权限/下载/录音。完整UIKit/Info.plist/主App输出/scene集成为6c2b，真实设备/模型/服务/签名与资源仍为最终验收，不以此合同声称完成。
