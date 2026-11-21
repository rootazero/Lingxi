# 2026-11-17 iOS 模拟器词库手动恢复验证

## 结论与范围

新模拟器“引擎停用”的直接原因是 App Group 没有已安装词库，日志为 `Activation failed: dictionaryUnavailable`。当前 App 的渠道 URL 为空；用户确认没有公开下载渠道，私有 GitHub 仓库暂时不能承担首次下载。因此采用开发期手动复制，不修改引擎、不内置词库、不搭本地下载服务器。

工具与操作说明：[iOS 模拟器手动安装词库](../development/ios-simulator-dictionaries.md)。工具只接受已通过宿主原生校验的完整安装目录，验证传输完整性，不替代原生格式校验。

## 环境与资源

- 既有签名 Release 模拟器 App，未重新构建，Xcode 27.2 / iOS 27.2。
- 原故障 iPad mini (A20 Pro)：`F3ECEDBD-96D4-4089-BC81-BED6C649F564`。
- 本次全新 iPhone 18 Pro：`43C8A42A-DDD3-43A0-8CB0-60128FF14800`，名称 `Lingxi Dictionary Copy Check`。
- 从已可用的模拟器安装提取活动版本 `2026.11.17.1`，保存为独立、本机 Git 忽略资源 `/Volumes/TBU/Workspace/Lingxi/.build/simulator-dictionaries`。包含 base/domain/english/emoji 与 release 清单；不复制配置、凭据或学习记录。
- 词库字节不进入 Git。本机源快照不依赖旧模拟器的生命周期，但不是跨电脑随仓库自动提供的资源。

## 自动化验证

1. TDD 红灯：新增的 5 个行为测试在脚本缺失时失败，原因 `manual simulator dictionary copy tool is missing`。
2. 绿灯：5 个新增测试通过；完整 iOS Tooling suite 共 83 个测试通过。
3. 覆盖：资源分类路径、重复执行、不相关状态保留、大小错误、同大小 SHA 损坏、源缺失、目标不同版本拒绝覆盖、清单身份不一致。
4. 工具先校验源，再暂存并复验目标副本，最后发布 `active.json`。这不是整个目录事务，不提供跨进程锁；应在词库不更新、键盘收起时使用。

## 实机界面流程（均为模拟器，不是真机）

### 原 iPad

复制前：键盘显示“引擎停用”，23:15 日志 `dictionaryUnavailable`。复制后收起/重开，23:31:22 日志 `Session activated successfully, isActive=true`。随后通过系统地球菜单确认选中“灵犀键盘 — 灵犀”，输入 `nihao` 出现“你好”等候选；按空格后宿主 Files 搜索框变为“你好”，候选栏清空。

### 全新 iPhone

安装 App 后通过 `get_app_container` 检查 `dict` 和 `dict/active.json` 均不存在。运行同一复制命令，完整校验成功。系统设置添加灵犀键盘后，23:38:50 日志 `Session activated successfully, isActive=true`。最终再次按名称选择灵犀、输入 `nihao`，菜单确认灵犀选中，按空格后 Files 搜索框出现“你好”。

验证中 Device Hub 窗口移动/最小化导致早期固定坐标及键盘身份判断不可靠；这些尝试不计为成功证据。最终重新读取窗口/显示坐标，并以选中菜单、引擎日志、候选与上屏截图联合验收。灵犀外观接近系统键盘，不能只凭外观判断身份。

## 证据

目录：[assets/2026-11-17-simulator-dictionary-copy](assets/2026-11-17-simulator-dictionary-copy/)，`manifest.json` 保存逐文件 SHA-256。

- `ipad-inactive.png`：复制前。
- `ipad-selected-lingxi.png`、`ipad-candidates.png`、`ipad-committed.png`：原 iPad 身份、候选与上屏。
- `fresh-selected-lingxi.png`、`fresh-candidates.png`、`fresh-committed.png`：全新 iPhone 身份、候选与上屏。
- `activation.log`：仅筛选 Lingxi 自身的激活日志。
- `red.txt` / `tooling.txt`：测试摘要。

## 未做与限制

- 未修改生产下载流程、发布渠道、Swift/Rust 产品代码或 App bundle；生产首次下载仍需可访问渠道。
- 未验证真机、性能分位数、所有输入方案；此前启动空白延迟不是本次修复目标。
- 未测试断电/磁盘满与并发更新；工具不接受任意原始词库，不覆盖不同活动版本。
- 不自动配置系统键盘列表，不修改 Full Access 设置，不推送远端。
