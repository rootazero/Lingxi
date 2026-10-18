# Cloud L2 直接 BYOK 接入修订

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：本文全部 `rank` 响应与 L2「异步重排 / 独立续写」字段按 1018 spec §8 新 schema 失效（L2 只产出尾槽候选与联想）；BYOK 的 L2 用途改为尾槽；L3 自动化入口不再属于本文范围，需另过 1018 spec §11–§13 的 macOS probe/readback、自产句 gate 与独立 `l3_auto_consent`；iOS 键盘扩展 v1 不启用 L3。
> - **继续有效**：官方 Cloud 与 BYOK 分离、本机 Keychain 长期 key、第三方账户关联风险披露、精确 `fieldScope = "byok-l2-v1:composition.keys,composition.candidates,context"`、save-before-publish、物理取消在途、最终发送门、密钥不进 Rust/FFI/日志/正文，以及旧 `cloud-l2-v1` 授权不迁移为 BYOK 授权。
> - 本文历史身份与修订记录保留；L3 整句外发必须遵守根 `CLAUDE.md` §5 新窄例外与独立 scope。

日期：2026-10-17。状态：**完整设计与实施计划已确认（见 `docs/superpowers/plans/2026-10-17-cloud-l2-direct-byok.md`）**。

## 1. 目标、依据与边界

用户已选择「直接 BYOK」：使用本机已有 Keychain 长期 API Key，直连 OpenAI 兼容接口，而非等待尚未接通、无就绪证据的 `/v1/l2/rank`、`/v1/l2/continuation` 专用服务。

现状：生产 `InputController.installTrackB` 的 router 为 `cloud: nil`；既有专用 Cloud L2 adapter 的短 token 和服务端证据没有生产来源。安装成功不能代表 Cloud L2 可用。

本修订只新增 Swift BYOK adapter、生产接线与必要的授权/状态显示。L1、Rust Scheduler、FFI wire、候选发布/选择/学习、Track C 和本地 FM 的业务语义不变。禁止伪造短 token、服务证据或标定身份来让旧 gate 放行。

取舍：直接 BYOK 消除专用后端依赖，但第三方服务可能按其自己的政策保留请求。客户端不能验证或声称第三方「不落日志」；服务政策由用户在授权前知晓并决定是否使用。API 兼容性和真实延迟必须实测，不能由 HTTP 探活或 mock 推断。

## 2. 官方 Cloud 与 BYOK 分离（2026-10-17 修订）

- 官方托管 Cloud：继续要求短生命周期 session token、服务端不落日志/释放证据；没有证据继续默认拒绝。既有专用 transport 的 gate 不放宽，不把 BYOK 凭据包装成假短 token。
- 直接 BYOK：新增独立、具名的 adapter；长期 Key 只在 Swift 从现有 `CloudAIKeychain` 读取，用于已批准 HTTPS endpoint 的 Authorization header。不进 Rust、正文、URL、环境变量、仓库、日志和测试输出。
- 用户必须主动启用 AI、选择 Cloud 并授予 **BYOK L2 专属授权**。Track C 授权、旧 L2 授权、Keychain 条目存在均不自动视为 BYOK 上行许可。不替用户自动开启设置。
- 现有根宪法 §5 的短 token/服务端保证，以及旧 Cloud L2 spec 的正式发布门禁，确认后按上述两种服务类型修订；其它隐私红线不变。

## 3. 配置与上行授权

复用现有 CloudAI Endpoint/Model 设置和 Keychain service/account，不复制一套密钥存储。初版继续只接受既有允许的 `api.wokey.ai` HTTPS origin；拒绝非默认端口、userinfo、query、fragment 和 redirect。Endpoint 的合法 API base path 保留，实际请求为 `<base>/chat/completions`，不得任意回退其它主机。

新 BYOK 授权沿用独立 L2 consent 文件：`origin` 为规范化的实际 HTTPS origin（含非默认端口的 origin 不获首版许可），`fieldScope` 为精确、版本化范围 `byok-l2-v1:composition.keys,composition.candidates,context`，`policyRevision` 仍是独立单调修订。授权界面明确显示目的主机、会发送的字段、用途及第三方数据保留风险。

旧 `origin=com.lingxi.inputmethod.preferences` 或旧字段范围不能迁移成新授权，必须重新点击同意。改变 origin、扩大字段范围、撤回许可立即取消旧请求并要求重新授权；改变模型/endpoint/密钥配置也使在途冻结配置失效。拒绝或配置失败保持 L1。落盘失败不得发布新的运行配置。

运行时不另设文件监视器：设置 UI 通过 active `InputController` 的统一入口刷新。L2 设置/授权继续走已有 `applyL2Settings`；Cloud Endpoint/Model/Key 保存入口显式通知同一控制器。涉及 Keychain 和偏好两种持久层的保存，在开始更改前先关闭 BYOK admission 并取消旧任务，全部成功后才递增配置/能力 revision 并重建运行快照；部分写入失败保持 gate 关闭与 L1，提示失败，不假称跨存储原子回滚成功。首版不支持其它进程绕过设置入口直接修改偏好/Keychain 后即时热更新。

设置页区分：AI 关闭、本地模式、缺 BYOK 专属授权、缺 Keychain 凭据、endpoint 不允许、可请求（不保证成功）。不能把「已授权」显示成模型/服务已就绪。Keychain 错误只报告类别，不输出凭据或系统错误中可能包含的敏感内容。

## 4. 请求与模型输出合同

### 4.1 请求

使用标准非流式 `POST <base>/chat/completions`，包含当前配置的 model、固定且带版本的 system prompt、由 JSON 编码的必要输入。优先采用标准 JSON 输出约束；不为不兼容的服务静默切模型、切端点或重试。

- Rank：只发 witness 的真实剩余 ASCII keys、输入方案、必要的有界选定前缀、脱敏后的有界 ContextBuffer、候选文字及请求内 0 基序号。禁止用展示用 phonetic 代替实际 witness keys。
- Continuation：独立请求，只发本次冻结的锚点文字与必要的脱敏上下文；结果仍只进独立 suffix 区域。
- 不发送 stable ID、request/session/handle/generation 等生命周期戳、用户画像、整份历史、全文、词典或账号标识。模型身份来自本地配置，不由网络回显证明。
- 复用既有长度限制、脱敏规则和临时序号 registry。键串/候选若被脱敏改写而不能维持证据一致则不发；上下文使用脱敏后的版本。完整 HTTP body 仍不超过 64 KiB。

### 4.2 响应

标准响应只提取非流式 `choices[0].message.content` 的 JSON 字符串；拒绝空结果、拒绝/截断/工具调用与不支持的包装。HTTP 包装也有总量、深度、字段数与字符串边界，允许标准提供方元数据，但不靠无界 `JSONSerialization` 提前读入。

2026-10-17 修订（静态审查后的包装澄清）：标准包装中的 `refusal:null`、`tool_calls:null` 表示无拒绝/调用，可与字段缺席等价处理；非 null 值仍拒绝。§4.1 的请求 user JSON 承载 witness/候选/context，§4.2 的响应 envelope 才适用 rank/continuation 输出字段白名单；两者不是同一个对象。

内层协议沿用 rank/continuation 的严格有界 JSON：无重复/未知字段、非法 UTF-8、尾随内容；operation/schema 必须匹配本请求。对于 MiniMax 这类已知兼容层，adapter 只剥离完整的前置 `<think>...</think>` 或整段 ```json 围栏，剥离后仍执行同一套严格校验，夹杂/截断输出仍拒绝。

- Rank：`rank` 缺省保持冻结 L1 原序；提供时必须为完整、唯一且范围内的 0 基序号排列；显式空数组拒绝。网络不能提供 `frozen_rank` 或本地 stable ID。本地映射后才构成现有 `RankWithCorrections`。
- Correction：最多两条候选，模型返回 original_keys、corrected_keys、text、规范无调拼音 `syllables: [String]`、原始 ASCII 字节坐标的编辑（from/to 为单个小写 ASCII 字符或 null）、confidence_bps。使用与 Rust `pinyin::SYLLABLES` 一致的本地静态表将规范拼音映射为内部编号；不让模型猜内部 syllable ID。该表必须有自动一致性测试，运行时不读 Rust 源文件。
- 单条纠错若读音/编辑/范围无法转换，只丢该条，保留合法 rank；结构损坏仍整包拒绝。不得猜读音、修正文案或在 Swift 签发 token。最终原键、编辑密度、方案、Exact 解码与真实词典读音仍全部由现有 Rust Engine 校验。
- 全拼与小鹤双拼都发送原始 witness 与明确 scheme；双拼编辑始终使用原始双拼字节坐标。禁止在 Swift 将双拼转全拼再把全拼坐标伪装回原坐标；模型不能给出可信原坐标提案时返回空 corrections，仍可排序与独立续写。无效模型提案由现有引擎拒绝，不因此整条禁用双拼 L2。
- 初版 BYOK 没有可核验的模型权重版本与独立标定，保持模型标定身份为 nil，只能按现有 tail 策略展示纠错，禁止抢首；配置中的模型名称不能冒充绑定版本证据。模型建议的 confidence 不是标定证据。
- Continuation：返回有界的 suffix 字符串，不得混进 rank/候选或用空格接受。

## 5. 生命周期、发送 gate 与资源

独立 BYOK transport 使用 ephemeral URLSession，无 cookies/cache、拒绝 redirect、无自动重试；以流式累计字节限额接收非流式 HTTP 响应，总量不超过 64 KiB。不能复用 Track C 的无 B 身份 gate，也不能只检查 Rust 结果阶段。

2026-10-17 修订（复审问题修复）：transport 不设自定义 timer；物理时限 `timeoutInterval = min(登记剩余窗口, 750ms)`，只是物理上界（≤ 750ms，剩余窗口在 resume 前按注入时钟读取，可能略长于真实剩余）。正确性由 Gatekeeper `resume` / `complete` 对逻辑 deadline 的再校验保证：越过 deadline 的结果一律撤销，不交付。

保留现有 `AIProviderDispatcher` 与 `L2ProviderRouter` 的冻结 mode 路由；新增的 BYOK provider 实现既有 `L2LanguageModelProvider`，不绕过 dispatcher，也不塞进本地 FM slot。异步 adapter 可 hop 到 MainActor，但必须在 hop **之后**的同一个无 await 闭包内部重检并 resume，不能先 check 再 await。

Swift 新增 MainActor gatekeeper，维护最小门禁事实/请求登记；不是第二个 Scheduler。`TrackBProviderPort` 的生产调用与宿主事实/撤销入口明确为 MainActor 同步边界：先使旧登记失效并取消其 URLSession task，再将必要的取消送 dispatcher 清账。gatekeeper 的 host 事实来源为 coordinator/控制器的同步镜像，最终 gate 禁止跨线程直接读取 hostQueue 私有状态。在 `task.resume()` 同一 MainActor 同步段内最终核对：请求 stamp 和当前 handle/session/activation/client/generation/config/capability、AI 开关与 Cloud 模式、安全输入、实际目标仍可用、origin/授权范围及独立 consentRevision、配置/Keychain 读取有效。任何 await 之后重检；不以 consentRevision == configRevision 代替授权。

Keychain 读取、脱敏与 JSON 编解码位于异步准备阶段；最终同步 gate 只检查小型事实/epoch、请求登记与已读取凭据的有效性，不在按键入口或该临界段执行 Keychain I/O、JSON 或大规模扫描。

输入/删除/导航/上屏/reset/secure/deactivate/config/撤权导致的取消仍由原 Scheduler 与宿主状态驱动；物理 URLSession task 真正 cancel，迟到回调不交付旧 publication。每请求只终结一次，取消也清账；不能只打 revoked 标记却让网络继续。

初版曾保持既有预算：debounce 100ms、rank 750ms、continuation 750ms、cohort 1600ms。**2026-10-18 修订**：真实冒烟测得云端 LLM 往返约 3s，750ms 下 100% 结果被 `StaleDropped`，功能从未可见。预算改为按 `L2ProviderMode` 区分（`core/crates/ai/src/constants.rs`）：Local 保持 100 / 750 / 750 / 1600ms；Cloud 为 debounce 300ms（参考 qingjian，降低每键一请求的 token 成本）、rank 8000ms、continuation 8000ms、cohort 16000ms，与 Swift transport 10s 物理上界对齐。这是基于实测的显式修订，不是为通过测试加大 deadline；generation 门禁与「过期即弃」不变，网络结果赶不上 deadline 仍保持 L1。真实冒烟单独报告 HTTP/解析成功与是否在预算内；两者不能混称产品可用。

**2026-10-18 响应速度设置修订**：统一配置新增 `aiResponseSpeed`，默认 `fast`（极速）。极速将 L2 输出预算限制在短 JSON 范围，并仅对已知模型发送兼容的低思考参数；`balanced` / `deep` 逐步提高输出预算。未知 OpenAI 兼容供应商不发送未经确认的参数，MiniMax M2.x 即使收到关闭思考参数也可能忽略，设置页必须提示实际能力限制。
只在 Swift 的异步 Provider/最终发送边界做必要工作，不把 JSON、Keychain、网络或大规模上下文扫描加入 Track A；引擎 p99 ≤5ms 与 host AI 增量 p99 ≤1ms 分开验收。owned AI Rust/Swift 各 ≤8 MiB，不能用响应限长代替总 owned 峰值证明。

## 6. 验证、发布与不做的事

先离线 TDD：OpenAI 包装与内层协议、秘密/身份不在 body、origin 绑定与旧授权拒绝、PII/安全输入/配置与授权变化、取消物理任务、乱序/重复/超时、无自动重试/切 Local、规范拼音表与 Engine 真校验。

再用生产 adapter + Keychain，仅发送合成样例，分别测 rank/continuation 和真实 FM 调用；测试输出只保留状态、耗时、计数和错误类别。不上传用户正在输入的内容、不读取用户文档或历史、不记录 Authorization。不以 availability 探针替代真实生成。

最后运行相关回归、独立审查，更新原 Task11 风险账本；在 feature 分支提交并重新构建/安装。旧安装已有持久备份，安装后需重新加载 LingxiHost 才运行新代码。

不做：官方 Cloud 服务、token exchange、第三方无日志保证、质量标定/抢首、默默放宽延迟、merge/push、自动开启用户 AI 设置或扩大主机白名单。上述未完成项分别报告，不能因 BYOK 冒烟通过宣称整个 Cloud L2 项目验收完成。
