# iOS 语音 take 身份接纳合同

**2026-11-09 修订。** 修复新 Swift 语音 bridge 的两个实际原生复现缺陷：原生 session_busy 的 start 在调用前就淘汰活动映射；缓存淘汰后旧 VoiceTake 被重新铸成新 numeric session。仅澄清 iOS 宿主接纳/缓存语义，不改 Rust ABI、隐私授权、macOS 旧桥接行为或请求 generation。

## 接纳后登记

为新 `.start` 准备临时 numeric session 候选，不先写入有界映射/驱逐旧项。原生响应明确接受该新会话后，才提交映射和相关接纳状态。session_busy、拒绝、可确认未接纳的编码/请求失败不能改写/淘汰活动 take；正在捕获的原 take 的后续输入仍有效。无法确认原生状态的损坏响应须按已有边界错误策略关闭，不得猜测新会话已接受。

Numeric session 分配器可以消耗编号留下空洞，但不能重用已发出的 numeric identity；请求序列/借用与取消规则不变。

## 有界且防重放

`VoiceTake.generation` 是宿主 take 世代，不是 Rust 当前 generation。新、未缓存的 take start 必须携带**严格大于该 bridge 已接受过的最高宿主 take generation**的正数。bridge 只保存一个 accepted high-watermark（加现有有界映射），不使用无限 UUID 集合、概率过滤器或伪造原生 generation。

只有原生确认新 start 被接受时推进该标记；拒绝的高 generation 不得毒化接纳门槛。已接受的、被淘汰的旧 take 不能因 cache miss 变成新 session。仍缓存的旧 start 可维持原生既有拒绝/陈旧状态响应，但不得再次被接受。普通非 start 输入的现有会话/请求身份校验不变。

这要求 6c 的宿主在同一 bridge 生命周期内为每个新 take 单调递增世代；若重建宿主却保留 bridge，须保留该世代源。不能用会因隐私更新而变化的 `IOSVoiceEngine.generation` 代替 take counter。关闭并重建 bridge 是新的生命周期；旧回调仍须由宿主 epoch/take 校验隔离。

## 验收

- A 正在捕获时，多个不同 take 的 start 被原生 session_busy 拒绝，即使超过缓存容量，A 映射/后续 hypothesis/final 仍有效。
- 多个已完成 take 导致旧缓存淘汰后，重放其完整旧 VoiceTake 不能返回 accepted/preparing；仍缓存的旧 take 也拒绝，不产生新工作。
- 被拒绝的高世代不推进 accepted high-watermark；A 完成后，下一个合法的新宿主世代仍可接受。
- 原生当前 generation 与宿主世代不同也工作；保留默认关闭隐私、取消/迟到结果拒绝、映射有界和其他已通过的回归。
