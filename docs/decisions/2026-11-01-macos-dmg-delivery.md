# macOS DMG 单文件交付与卷图标

日期：2026-11-01

## 决策

正式 macOS 发布流程只在 `apple/macos/dist` 生成一个 DMG。标准 Installer pkg 仍然必须存在，但只作为构建过程中的临时中间文件，并嵌入 DMG 根目录；pkg 不单独留在 dist，也不单独复制到桌面作为正式交付物。

DMG 根目录包含：

- 带灵犀 Logo 的 `Lingxi-<版本>-<架构>.pkg`
- `README-安装说明.txt`
- `许可与来源/`

DMG 卷本身使用 App 的 `AppIcon.icns` 作为灵犀 Logo。构建流程先生成可写 HFS+ 镜像，将图标复制为 `.VolumeIcon.icns`，使用 `SetFile -a C` 设置卷的自定义图标，再转换为压缩的 UDZO DMG。这样 Finder 挂载 DMG 时显示灵犀 Logo，而不是默认磁盘占位符。

## 验收

`test-build-install-gates.sh` 必须确认：

- `dist` 中恰好有一个 DMG，且没有独立 pkg；
- DMG 内恰好有一个 pkg、安装说明和许可目录；
- DMG 卷存在自定义图标属性，`.VolumeIcon.icns` 与本次 bundle 的 `AppIcon.icns` 完全一致；
- DMG 内 pkg 仍通过系统安装域、系统级 `/Library/Input Methods/Lingxi.app`、签名 bundle、完整 NOTICE 和 README 检查。

开发用 `--app-only` 与 `--app-only --install` 的本机用户目录安装路径保持不变；本决策只改变正式发布物的组装和交付方式。
