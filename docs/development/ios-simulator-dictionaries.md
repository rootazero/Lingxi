# iOS 模拟器手动安装词库

App 安装包不包含基础、扩展、英文和 emoji 词库。当前没有可公开访问的发布渠道，私有 GitHub 仓库也不能作为无凭据的首次下载地址。因此新建/抹掉模拟器并只安装 App 后，共享目录为空，键盘会显示“引擎停用”，日志报 `dictionaryUnavailable`。

开发阶段需手动复制一份已由宿主 App 原生校验、且实际可用的**已安装词库目录**。仅复制 `base.lx` / `domain.lx` 不够；必须同时保留版本清单、资源分类目录和 `active.json`。原始 `core/data/out` 不是本工具接受的安装格式。

## 安装到一个新模拟器

先启动模拟器，安装已有的签名 App，再复制词库。以下命令从仓库根执行：

```bash
xcrun simctl list devices booted

# 将 <UDID> 替换为上一步列出的指定设备；不要在多设备环境依赖 booted 别名。
xcrun simctl install <UDID> apple/ios/.build/ios-simulator-derived/Build/Products/Release-iphonesimulator/Lingxi.app

python3 apple/ios/Scripts/copy-simulator-dictionaries.py \
  --destination <UDID> \
  --source /absolute/path/to/known-good/dict
```

本次修复留下的本机独立源快照位于 `/Volumes/TBU/Workspace/Lingxi/.build/simulator-dictionaries`（Git 忽略的开发资源，不随仓库提交，也不依赖旧模拟器是否还存在）。在这台开发机上，上述 `--source` 可直接指向该目录；换电脑时需要另行复制这份资源。

工具通过 `simctl` 查找 `group.com.lingxi.shared`，验证每个资源的大小与 SHA-256，暂存并再次校验复制结果，最后写入目标 `dict/active.json`。只恢复当前活动版本；不复制源设备的配置、API key、学习记录、更新策略或失败重试时间。同版本可重复执行；目标已有不同活动版本时会拒绝覆盖。

复制完成后收起再打开灵犀键盘，输入 `nihao` 验证能看到“你好”等中文候选。还需在系统设置里添加灵犀键盘，复制词库本身不会修改系统键盘列表。无需为词库复制启用“完全访问”。

## 如何找到已有词库源

在已经能够正常显示中文候选的模拟器上查询：

```bash
xcrun simctl get_app_container <SOURCE_UDID> com.lingxi.app group.com.lingxi.shared
```

将输出目录下的 `dict` 作为源。可将这份目录整体复制保存到模拟器之外的开发资源目录，再用上面的工具安装到后续设备。不要复制整个 App Group，以免连带用户配置与学习数据。

## 失败判断

- `get_app_container` 失败：确认指定模拟器已启动，且安装的是携带 App Group entitlement 的签名版本；交互测试使用 `build-ios.sh --simulator-signed` 构建。
- 找不到源 `active.json`：指向了原始词库产物或未完成安装的目录，需要换成已启用的完整安装目录。
- size/SHA-256 mismatch：源文件损坏或与清单不一致；使用可信的完整词库副本，不要手改校验值。
- `different active release`：目标已有独立安装，工具保留它。应通过宿主 App 的更新/回退流程处理，或选择一个新的空白模拟器验证。
- 复制后仍停用：重新打开键盘，核对刚使用的 UDID 与当前设备一致，并检查 `LingxiKeyboard` 的 `Activation failed` 日志；不要只根据 UI 文案推断为同一原因。

这是模拟器开发的手动资源恢复流程。生产首次安装仍需配置可访问的 GitHub/正式发布渠道，由前台宿主 App 下载、原生校验并安装；本工具不改变产品下载逻辑，也不将词库打回 App 包内。
