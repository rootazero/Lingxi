# iOS 配置多 owner 写入修订

2026-11-10 修订。关闭 Task8 F3，保留原 schema2、未知字段、私有原子写入、错误不发布、Cloud 发送前实时撤销门的合同。

## 写入所有权

生产 UI 不提交 owner 启动时整份快照。AppGroupStore 提供受进程间排他锁协调的 read→validate→field mutation→revision→atomic write 操作；锁覆盖同一 config.json 的整个事务，使用固定不替换的私有锁文件。读取仍信任原子文件，不因 UI 刷新保存。

每次 mutation 的输入必须是事务内刚解码的当前配置，而不是 SettingsModel、voice coordinator 或 keyboard 持有的历史值。回调只描述用户当前动作：改 scheme、改 privacy、清 nil consent 等。包括旧 UI 看似 nil 的授权撤销，也必须在最新配置上执行，不能根据旧新快照的差异判定为无变化而跳过。普通输入参数以 UI 最新动作值为准，未触及字段来自当前配置。

保留未知 JSON 字段；显式 nil 删除 cloudApiKey/l2Consent/voiceCloudConsent。保留 schema1 迁移与拒绝 corrupt/newer schema。成功事务 behaviorRevision 严格大于磁盘当前值，不接受旧 owner 自带 revision；耗尽 UInt64 时拒绝保存，不回绕。仅成功写入后返回/发布新的有效配置。

原整份 save 可以保留为明确的初始化/导入边界供现有协议和测试使用，必须串行写入；所有生产设置动作都使用字段 mutation。不得通过 load→unlock→save 来伪装事务。

## 运行时及准入

SettingsModel 与 MainAppVoiceCoordinator 将用户动作交给同一 store mutation 边界。voice 在尝试写入前先关闭 admission、撤销输出许可、取消在途；失败保持关闭，不发布请求快照；成功用 store 返回值重建 host。

keyboard scheme 保存仅改变最新 scheme；不能改写 privacy/provider/key/consents 或恢复旧 revision。成功返回的最新持久配置不等于活跃 keyboard 已热应用全部字段；现有 native owner 仍受激活时配置和实时撤销门限制，其他设置下次激活生效。

授予授权必须针对事务内实际当前 origin/scope/策略，不能用 UI 缓存 origin 偷换许可。origin 变化仍撤销旧 L2 和 voice grants；保存 key/model 不自动授予。

## 验收

- 两独立 store，旧键盘 owner scheme 写入前已有新 privacy/撤销授权，保存 scheme 后新值不丢失，revision 继续递增。
- voice coordinator 先建立，后另一 owner 改 scheme，再改 voice 设置/授予/撤销；不得回退 scheme 或其他设置。
- SettingsModel 先建立，外部改独立字段，再改另一字段；两者均保留。nil→nil 的旧 UI revoke 仍能撤销磁盘新 grant。
- 并发进程/独立 store mutation 不丢互不相关字段；固定锁 inode/错误释放受测试覆盖。
- malformed/newer schema、写失败、revision 耗尽均保留旧磁盘/内存并保持 voice closed；未知字段和私有权限不退化。
- 不读取真实凭据或调用网络；临时 config 与受控 transport 足够验证。

## 成本与边界

协调锁仅用于低频设置写入，不进入同步按键/候选热路径。它不提供活跃键盘热重载，不通过简单缓存削弱 Cloud 撤销检查，不建立第二套配置文件或凭据服务。
