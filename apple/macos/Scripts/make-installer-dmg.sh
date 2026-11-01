#!/usr/bin/env bash
# 以本次已验证 bundle 为来源，分发带自定义图标的 pkg、安装说明和许可文件。
set -euo pipefail

[[ $# -eq 3 ]] || { echo "用法: make-installer-dmg.sh Lingxi.app INPUT.pkg OUTPUT.dmg" >&2; exit 2; }
APP_DIR="$(cd "$1" && pwd)"
PACKAGE="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
OUTPUT="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lingxi-dmg.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
[[ -f "${PACKAGE}" ]] || { echo "error: 缺少 pkg: ${PACKAGE}" >&2; exit 1; }
codesign --verify --deep --strict "${APP_DIR}"
mkdir -p "${WORK}/root/许可与来源"
# ditto 保留资源叉和 FinderInfo，自定义 pkg 图标随磁盘映像一起分发。
ditto --rsrc --extattr "${PACKAGE}" "${WORK}/root/$(basename "${PACKAGE}")"
for notice in "${APP_DIR}"/Contents/Resources/NOTICE-*.txt; do
  [[ -f "${notice}" ]] || { echo "error: bundle 中缺少 NOTICE" >&2; exit 1; }
  cp "${notice}" "${WORK}/root/许可与来源/"
done
python3 - "${APP_DIR}" "${PACKAGE}" "${WORK}/root/README-安装说明.txt" <<'PY'
import json, plistlib, subprocess, sys
from pathlib import Path
app, package, output = map(Path, sys.argv[1:])
with (app / 'Contents/Info.plist').open('rb') as source:
    info = plistlib.load(source)
resources = app / 'Contents/Resources'
manifest = json.loads((resources / 'navigation-build.json').read_text())
archs = subprocess.check_output(['lipo', '-archs', str(app / 'Contents/MacOS/LingxiHost')], text=True).strip()
full = (resources / 'base.lx').is_file() and (resources / 'domain.lx').is_file()
dictionaries = (
    '- 内含完整基础词库（base.lx）和领域扩展词库（domain.lx）。\n'
    '- 基础词库有且只能启用一个；领域扩展词库可在偏好设置的“词库”页启用或禁用。'
    if full else '- 内含轻量种子词库（seed.lx）；可在偏好设置中管理词库。'
)
output.write_text(f'''灵犀输入法 {info['CFBundleShortVersionString']}（{archs}，{'完整词库版' if full else '轻量词库版'}）
=========================================

系统要求
- macOS {info['LSMinimumSystemVersion']} 或更高版本
- 支持的处理器架构：{archs}

安装或升级
1. 双击 {package.name}，按安装器提示完成安装或覆盖升级。
2. 安装到系统级 `/Library/Input Methods/Lingxi.app`，供本机所有用户使用；安装器会请求管理员授权。
3. 安装后注销并重新登录 macOS，让系统加载新版输入法和图标。
4. 首次安装后，在“系统设置 → 键盘 → 文字输入 → 编辑”中添加“灵犀”。
5. 已有的设置、API key、个人词库与学习记录会保留。

词库与隐私
{dictionaries}
- 不包含任何个人学习数据、用户历史、个人配置或词库勾选状态。
- “许可与来源”文件夹包含本次 App 内的全部 NOTICE 文件，可直接查看。

图标
pkg 和 App 使用灵犀犀牛 Logo，应用显示名为“灵犀”。
pkg 的 Finder 图标由此 DMG 保留；单独转发 pkg 时也需要保留 macOS 文件元数据。

签名说明
当前为内部测试分发包，App 使用 ad-hoc 签名，pkg 未做 Developer ID Installer 签名或 Apple 公证。

构建提交
{manifest['committedTree']['commit']}
''', encoding='utf-8')
PY
hdiutil create -quiet -fs HFS+ -format UDZO -volname "灵犀" \
  -srcfolder "${WORK}/root" "${WORK}/Lingxi.dmg"
hdiutil verify -quiet "${WORK}/Lingxi.dmg"
mv "${WORK}/Lingxi.dmg" "${OUTPUT}"
echo "disk image: ${OUTPUT}"
