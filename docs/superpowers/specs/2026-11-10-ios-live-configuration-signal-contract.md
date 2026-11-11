# iOS Cloud 配置实时失效信号契约

**2026-11-10 修订。** 落实已批准 Task8 F10：移除按键/渲染/准入路径上重复完整读取并解析 config.json 的成本，不改变 Cloud 授权、配置所有权或下次激活语义。沿用 `2026-11-09-ios-l2-privacy-revision-contract.md`、`2026-11-10-ios-configuration-mutation-contract.md` 和键盘 v2 行为规范。

## 权威与最小设计

- 唯一配置权威仍是有效 AppGroupStore 的 config.json；不新增 sidecar revision、凭据存储、内存配置副本、文件 watcher、轮询任务或 Swift scheduler。
- 激活时读取/验证配置并捕获同一次读取所对应的文件版本信号。信号只证明“这份已验证快照尚未变更”，不是新配置/授权的替代权威。
- 后续 Cloud live gate 做廉价的可读性/文件元数据核验，文件版本与激活版本完全一致时才返回该快照的 behaviorRevision；任何替换、原位编辑、缺失、不可读、元数据/读取错误或不确定状态均返回 nil，撤销 Cloud 上下文。不得在热路径重新解码完整 JSON，也不得用 debounce/TTL 暂时接受旧信号。
- 版本标识至少覆盖设备、inode、文件长度和高分辨率修改/状态变更信息；不可只比较墙钟时间、mtime、尺寸或 behaviorRevision。配置即使损坏或版本号未变，变更也必须失效。
- 激活读取与版本捕获必须一致：不能先读取旧配置，再给旧配置绑定稍后新文件的 token。使用同一文件描述符的前后元数据与当前路径绑定核验，或等价的局部原子读取方案；不为此引入通用文件系统抽象。检测到并发变更宁可拒绝 Cloud，不假定读取成功就一致。
- 信号须绑定 loadForActivation 成功返回的 effective store（包含本地回退），而不是失败的原共享 store。纯内存/不存在的文件不能生成有效 Cloud 信号。Local 和完整 L1 不依赖此信号、Full Access 或 Cloud consent。

## 必须保留的运行边界

- 所有现有 live gate 仍执行：延迟任务进入、实际发送、结果接纳及候选接受前，不得因更换 reader 跳过任一位置。安全输入/隐私/Full Access/provider/origin/exact scope/generation/截止时间的条件不变。
- 文件变更只使旧 Cloud 快照失效；不自动载入并准入新授权，不给旧请求重盖 stamp，也不宣称激活中的所有设置已热更新。
- F4 原生候选撤销先恢复 canonical L1，再移除 Swift AI 身份；失败时接受关闭，新的原生编辑帧可恢复 L1。不得用元数据优化重新引入旧 ordinal 映射。
- 读取/保存失败的 UI 诊断与 F3 原子字段事务保持，不改变跨进程锁和持久化格式。

## 验收

1. 真实 controller/session 路径上，激活之后的普通输入、渲染、测量、Space/Select 不再完整读取/解码 config.json。用窄 I/O 测试接缝计数，不靠源文本断言或只有测试替身的 reader。
2. Cloud+AI 关闭、活动 Cloud、Local/无 Full Access 分别验证；Local 不调用 Cloud 凭据/传输。
3. 文件替换、同尺寸原位修改、损坏、丢失、不可读/失败，以及读取与指纹之间替换，均不能把旧快照当最新授权。
4. 真实原生 promotion 导航后撤销、受控 queued/in-flight 传输取消、held Touch/VoiceOver 与新 Space/候选接受继续通过。
5. 以受控旧完整 reader 与新 metadata reader 报告 P50/P95/P99、输入和主机/模拟器环境，不设受负载影响的时间断言，不将主机微基准称为真机键盘延迟。

## 取舍

元数据/可读性核验仍有少量同步文件系统调用，不是零 I/O。目标是移除重复文件内容读取和 JSON 解析，保留逐次实时撤销；不声称解决恶意内核、伪造文件系统元数据或检查之后发生任意修改的普遍 TOCTOU 问题。未来若要热更新或跨平台更换存储，须重新定义快照与信号的一致性，不把此信号升级为第二套配置权威。
