# 2026-10-31 macOS 图标与标准安装包修复

用户确认的交付要求：App / Dock 改用更具象的犀牛形象；DMG 内含标准 `.pkg`，双击安装或升级；应用显示中文名“灵犀”。旧 Desktop DMG 已被用户排除，不作为设计或安装参考。

## 根因与决定

- `cc39cfa` 只更新菜单栏 SVG/TIFF，未更新 `design/logo-app-icon.svg`。旧 ICNS 与旧 SVG 一致，问题不在 plist 图标映射。
- App SVG 复用现有菜单栏的完整犀牛头轮廓，保留原 App 青蓝紫配色和深色底板。重新生成 ICNS 的 10 个表示；菜单栏 TIFF 不变。
- 正常构建先用 `make-app-icon.sh --check` 临时渲染并比较入库资源，防止只改 SVG 而漏导出。
- 默认发布产物为标准 Installer product pkg；`.app` 为中间产物。产品只启用 `CurrentUserHomeDirectory`，组件根路径中的 `Library/Input Methods/Lingxi.app` 映射到用户主目录。该历史决定已由 `docs/decisions/2026-11-01-macos-system-installer.md` superseded，正式发布包现只启用 `localSystem`。
- 2026-11-01 起，正式交付只生成一个 DMG；pkg 仅作为 DMG 内部中间内容，不单独留在 dist 或单独分发。DMG 卷使用 AppIcon.icns 作为灵犀 Logo，具体流程见 `docs/decisions/2026-11-01-macos-dmg-delivery.md`。
- 固定 package ID `com.lingxi.inputmethod.TrackA.pkg`；禁止 bundle 重定位；整包 upgrade 覆盖且允许同版本重装。没有安装脚本，不触碰 `Application Support/Lingxi`；注销登录后加载新进程与图标。
- `--app-only` 保留现有开发调试与直接安装能力；`--no-sign` 不产出 pkg/DMG。发布产物继承现有干净源码、签名与 manifest 校验要求。
- 用户随后要求 pkg 本身使用灵犀 Logo，并参考 `/Volumes/Lingxi 2` 的分发结构。构建使用 `NSWorkspace.setIcon` 给 pkg 写入自定义图标；默认再生成 HFS+ 压缩 DMG，包含 pkg、`README-安装说明.txt` 和“许可与来源”。使用保留资源叉/扩展属性的 `ditto` 暂存 pkg，确保挂载后仍有自定义图标。
- README 从本次 bundle/manifest 读取版本、最低系统、架构、词库类型与提交；许可目录复制本次 bundle 的全部 NOTICE。参考盘的旧系统目录/管理员授权说明不沿用。构建不依赖挂载参考盘，不需要打包后手动补文件。
- 基础和本地化 `CFBundleName` / `CFBundleDisplayName` 均为“灵犀”。bundle ID、内部可执行文件与安装目录不改，保持既有升级识别。

## 验证

隔离 shell 集成测试使用真实 pkgbuild/productbuild/pkgutil/codesign，展开包并逐字节比较已签名 bundle；检查中文名称、安装域、禁止重定位、整包覆盖、无用户配置与历史载荷，并覆盖 SVG 与资源失配的提前失败。使用真实 hdiutil 生成并只读挂载 DMG，检查 pkg 数据与图标资源叉均保持一致、Finder 自定义图标标记存在、README 元数据及 NOTICE 来自当前 bundle。原有安装失败/信号回滚测试保留。

包结构与签名验证不能代替真实用户的 Installer 安装、注销登录和 IMK 输入验收。当前使用 ad-hoc 应用签名，未引入 Developer ID Installer 签名或公证。
