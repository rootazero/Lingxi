# 系统输入法打字检查：安装、回退与清单

用于在 macOS 和 Windows 上，把灵犀安装为系统输入法后检查辅助码。自动测试不能代替这项检查。

**安装会替换正在使用的输入法，须先得到机器所有者同意。** 截至 2026-12-25，这份清单还没有执行过，下面的安装命令也没有运行过。

## macOS

### 安装

现有版本装在 `/Library/Input Methods/Lingxi.app`。用同一位置覆盖，不要用脚本的 `--install`：它默认装到 `~/Library/Input Methods`，会让系统里同时有两个标识相同的灵犀。

1. 备份 App 和用户数据：

   ```sh
   B=~/lingxi-backup-$(date +%Y%m%d-%H%M%S); mkdir -p "$B"
   ditto "/Library/Input Methods/Lingxi.app" "$B/Lingxi.app"
   ditto "$HOME/Library/Application Support/Lingxi" "$B/Lingxi-data"
   echo "$B"
   ```

2. 在仓库根目录构建不含下载渠道的本地版本：

   ```sh
   bash apple/macos/Scripts/build-input-method.sh --app-only --manual-dictionaries
   ```

3. 切换到系统自带输入法，再替换 App：

   ```sh
   sudo rm -rf "/Library/Input Methods/Lingxi.app"
   sudo ditto apple/macos/dist/Lingxi.app "/Library/Input Methods/Lingxi.app"
   sudo chown -R root:wheel "/Library/Input Methods/Lingxi.app"
   ```

4. 注销并重新登录，选回灵犀。
5. 这个版本不能下载词库，沿用已有的基础词库。码表用“导入辅助码表…”导入：笔画选 `core/data/out/aux-strokes.tsv`，规则选“笔画”；另导入万象 `core/data/out/auxiliary/wanxiang.tsv`，规则选“首尾字母”，用于检查切换。

### 回退

`B` 换成第 1 步输出的目录：

```sh
sudo rm -rf "/Library/Input Methods/Lingxi.app"
sudo ditto "$B/Lingxi.app" "/Library/Input Methods/Lingxi.app"
sudo chown -R root:wheel "/Library/Input Methods/Lingxi.app"
```

然后注销并重新登录。只有设置或词库不正常时，才用 `$B/Lingxi-data` 恢复 `~/Library/Application Support/Lingxi`；恢复会丢掉备份之后的学习记录和设置。

## Windows

先记录本机安装范围、版本、已注册的系统键盘 DLL、当前输入法和证书信任状态。自签名包须经机器所有者批准具体指纹。按 [Windows 安装说明](../../platform-only/windows/README.md#3-install)校验签名，安装结束后只撤销本次新增的信任。安装包不含词库，先从[正式渠道](../reviews/2026-12-25-dictionary-release-checklist.md)下载并启用基础词库和笔画表。

跨版本测试按[运行中升级步骤](../../platform-only/windows/README.md#2-try-the-upgrade-on-the-test-machine)执行。在已连接、未锁屏的桌面新开记事本，确认它在前台，切换到灵犀，核对进程加载的 DLL 路径和摘要与新注册文件一致。先做下表第 1–3 项，分别选词并读回“你好”“是”“事”。再做第 9 项，从无匹配状态退格至候选恢复。记录按键、候选和文档实际文本。若桌面断开、焦点丢失或无法读回文本，标为待验。设置窗口的输入预览单独记录。

结束后恢复原输入法，关闭测试文档。仅对原先未安装灵犀的测试机卸载本次安装，复查注册、临时任务和证书，删除本次创建的测试数据。已有安装和用户数据须事先备份，升级沿用原范围和目录。

## 清单

在一个普通文本框里逐项检查；macOS 建议用“文本编辑”，Windows 建议用“记事本”。除非另有说明，方案为全拼，码表为笔画，触发键为 `;`，并已启用辅助码。

| # | 操作 | 应看到 | macOS | Windows |
| --- | --- | --- | --- | --- |
| 1 | 停用辅助码，输入 `nihao`，按空格 | 上屏“你好” | | |
| 2 | 启用后输入 `shi;szhhn` | 候选有“是”，没有“事” | | |
| 3 | 输入 `shi;hszhs` | 候选有“事”，没有“是” | | |
| 4 | 触发键改为 `-`，输入 `shi-szhhn`；再改为 `=` 重复 | 与第 2 项相同，不翻页 | | |
| 5 | 触发键仍为 `-`，没有输入拼音时按 `-` | 照常输入减号 | | |
| 6 | 触发键改回 `;`，方案选微软双拼，输入以 `;` 作第二键的音节（如 `x;` 对应 `xing`） | `;` 当作拼音，不进入辅助段 | | |
| 7 | 接着第 6 项，在完整音节后再按 `;` | 进入辅助段 | | |
| 8 | 方案改回全拼，在设置里换成万象，输入 `shi;or` | 能筛出“是” | | |
| 9 | 换回笔画，输入 `shi;zzzz` | 显示已输入的码和“无匹配候选” | | |
| 10 | 接着第 9 项，依次按空格、数字、翻页键 | 不上屏，不漏给应用 | | |
| 11 | 接着第 9 项，按逗号 | 先退出辅助段，再像平时输入拼音后按逗号那样处理一次；逗号不丢失、不重复 | | |
| 12 | 输入 `shi;sz`，连按退格 | 先删辅助码，再退出辅助段，拼音 `shi` 还在 | | |
| 13 | 输入 `shi;sz`，按 Esc | 只退出辅助段，拼音还在；再按一次取消输入 | | |
| 14 | 输入 `shi;sz`，按回车 | 上屏 `shi`，不含 `;` 和辅助码 | | |
| 15 | 在设置里删除正在使用的码表 | 不能删除，并说明要先切换或停用 | | |
| 16 | 打开“显示辅助码注释”，输入 `shi` 并选词 | 候选旁显示码，上屏文字不含码 | | |
| 17 | 在密码框里输入 | 不出现候选窗 | | |
| 18 | 打开旁白（Windows 用讲述人），重复第 2、9 项 | 能读出候选；没有匹配时能读出“无匹配候选” | | |
| 19 | 在浏览器和一个终端里重复第 2、12、13 项 | 结果相同 | | |

每项填“通过”或实际看到的结果，并记下提交号、系统版本和应用名称。任何一项丢字、误上屏或让应用失去响应，就停止检查并回退。
