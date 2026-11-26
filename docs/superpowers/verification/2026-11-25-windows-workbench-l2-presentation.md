# Windows Workbench L2 候选呈现验收

范围：灵犀自有输入预览，不是 Windows 系统输入法。这里验证显示与选择，不评价模型质量，也不改变 AI 授权。

- `nsh check nsh/desktop` 及完整 `nsh test nsh/desktop`：通过（191/191）。原生键盘用例在 headless 下只检查运行能力，不执行 Win32 键盘步骤；修改后的原生版本另外在 Windows 前台连续通过三次。
- 布局与组件测试：0–2 个带星标补充在纯 L1 之后排版；宽度不够时只移动补充。展开和竖排的补充在独立行。迟到的补充不改变 L1 首行计数、编号或点击索引；后页和旧代次不接受旧按钮。
- Windows 原生 NSH 前台后端：独立候选面板验证缩窄后的补充行、展开后八个 L1 可达、两个 AI 按钮分别选择自己的 token；挂载 Workbench 验证点击补充后只提交一次。另在真实 Workbench 预览窗口，用 Tab 从末个可见 L1 进入两个补充，左方向键依次回到第一补充及 L1，并核对高亮；再次进入后，Space 提交第二个补充。键盘用的是自有窗口原生捕获，候选数据和选择返回由 fixture 提供，不是模型输出。
- Windows Rust 宿主 `host_l2`：22/22。覆盖真实 Core 注册 token 在 L1 高亮移动后更新代次、原代次和翻页后拒绝、Space 拒绝旧代次与重复输入、当前 token 只提交一次。点击和键盘都复用当前 token 校验，L2 输出不成为可信 L1 产物。

NSH 驱动的组合键未在 Windows 测试中复现真实 Shift 修饰状态，因此实机键盘收据只计左方向键返回，不计 Shift+Tab；也未验证 Narrator 实际播报。没有签名安装、系统 TSF 测试或发布。

## DeepSeek 云端接入

- 在「AI 与云服务」启用 AI 和候选增强，选择「云端 API」，保存 DeepSeek API key、官方 endpoint `https://api.deepseek.com` 和模型 `deepseek-flash`，再为该目的域确认 L2 云端授权。不能只填 key：保存凭据不会授权发送。这里不需要额外安装 `.lx` AI 模型；L1 仍需要原有词库。
- 官方 endpoint 上旧的 `deepseek-chat` 配置解析为 `deepseek-flash`；第三方兼容 endpoint 和显式选择的模型保持不变。官方请求显式启用 JSON 输出，按快／均衡／深度发送 `none`／`low`／`high`。
- 当前模型默认与迁移 1/1、请求编码 1/1、云端 L2 投递与本地风险校验 3/3。网络测试用本机受控回包。本机没有配置有效 API key，未向真实 DeepSeek 账户发起请求；这些结果没有证明实际在线候选质量。
- 从 `1f81e245` 构建的 Windows 便携版不包含词库或 TSF DLL。用单独的 `APPDATA` 目录及已有 L1 词库启动，Windows UI Automation 确认打开原生偏好设置，并能进入云服务页看到 L2 开关、云端模式和 API key 控件；没有保存云配置或改动已安装的输入法。
