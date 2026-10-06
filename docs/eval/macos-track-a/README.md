# macOS Track A 真实验收记录

本目录只保存真实 macOS 图形会话采集的证据，不使用 mock 截图。

## 词库资源选择与 TextEdit 实测

- 采集时间：2026-10-06 15:14:57 UTC（macOS 本地时间约 11:14）
- 系统：macOS 27.0.1（Build 26A434）
- 机器：Apple M3 Max；内置 Color LCD，3024×1964 Retina
- 应用：TextEdit；安装 bundle：`~/Library/Input Methods/Lingxi.app`
- 当前输入源探针：`com.lingxi.inputmethod.TrackA.Hans`
- 输入：`zhongguo`
- 词库：`~/Library/Application Support/Lingxi/dict/base.lx`
- base.lx SHA-256：`e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`
- 运行时证据：`lsof` 显示 `LingxiHost` 打开了上述 `base.lx`，大小 54,856,656 bytes
- 观察：候选窗真实显示在 TextEdit 编辑区附近，首选候选为“就是中国”，候选窗包含数字快捷键和多条候选；输入法宿主进程正常运行。

证据图：

![TextEdit 中的 Track A 候选窗](textedit-base-candidates.png)

`base.lx` 是本地由雾凇拼音来源构建的 GPL 词库，当前只作为用户下载到 Application Support 的本地开发验收文件；它没有进入 `Lingxi.app`。安装 bundle 的 Resources 只包含离线回退用的 `seed.lx` 和 `NOTICE-seed.txt`。

## 未通过或未完成的目标应用

- Terminal：在真实 `com.lingxi.inputmethod.TrackA.Hans` 选择状态下发送 `zhongguo`，终端收到原始组合文本，但本次截图没有观察到 Lingxi 候选窗，因此不计为通过。
- Safari：Carbon 选择输入源后 System Settings 抢回前台，后续截图无法证明 Safari 使用 Lingxi；该截图不计为证据。
- Xcode：应用存在，但本轮尚未完成真实输入验证。
- 由于 per-app 自动切换设置的 UI 脚本不稳定，本轮没有继续修改用户输入源偏好，也没有用上述失败尝试生成 mock 结果。


已验证：

- bundle 安装、签名、InputMethodKit endpoint 启动；
- TIS 已安装输入源登记与当前会话选择；
- `base.lx` 优先于 bundle `seed.lx`，且真实宿主打开的是 `base.lx`；
- TextEdit 中真实输入与候选窗显示；
- Swift 测试 86 个通过，Rust ffi release 构建通过，打包脚本检查通过。

仍待完成：

- Space、Enter、数字、Backspace、Escape 的完整交互矩阵；
- Terminal、Xcode、浏览器中的真实输入；
- 全屏、多 Space、多显示器/缩放、深色/浅色和安全输入截图；
- 完整截图元数据与 Task 5/视觉基准报告收口。

在这些真实证据完成前，Task 5 保持 in_progress。
