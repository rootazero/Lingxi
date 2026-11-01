# 2026-11-01 macOS 系统级输入法安装包

## 背景

用户反馈标准 `.pkg` 的 Installer 界面中“为所有用户安装”不可选。输入法属于系统输入源，正式分发包必须安装到 `/Library/Input Methods/Lingxi.app`，让本机所有用户都能使用。

## 根因

`apple/macos/Scripts/make-installer-pkg.sh` 生成的 `Distribution` 将 `enable_currentUserHome` 设为 `true`，并将 `enable_localSystem` 设为 `false`。这会把组件根目录中的 `Library/Input Methods/Lingxi.app` 映射到当前用户主目录，并且明确禁用系统安装域。

## 决定

正式 `.pkg` 只启用 `localSystem` 安装域：

- `enable_anywhere=false`
- `enable_currentUserHome=false`
- `enable_localSystem=true`

组件仍使用 `--install-location /` 和 `Library/Input Methods/Lingxi.app` 相对 payload 路径，因此实际目标为 `/Library/Input Methods/Lingxi.app`。Installer 会请求管理员授权。

开发用 `build-input-method.sh --install` 继续使用 `LINGXI_INSTALL_ROOT` / `~/Library/Input Methods` 的隔离安装事务，不与正式分发包的目标混用。

## 验证

发布门禁展开真实 `.pkg` 并检查 `Distribution` 的安装域、组件路径、包内 bundle 内容与 README。回归断言必须确认系统级路径和管理员授权说明，防止安装域再次退回当前用户主目录。
