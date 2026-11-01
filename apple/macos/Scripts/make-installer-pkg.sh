#!/usr/bin/env bash
# 将已验证、已签名的 bundle 包装成安装到系统级输入法目录的标准 Installer 产品包。
set -euo pipefail

[[ $# -eq 2 ]] || { echo "用法: make-installer-pkg.sh Lingxi.app OUTPUT.pkg" >&2; exit 2; }
APP_DIR="$(cd "$1" && pwd)"
OUTPUT_DIR="$(cd "$(dirname "$2")" && pwd)"
OUTPUT="${OUTPUT_DIR}/$(basename "$2")"
PLIST="${APP_DIR}/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${PLIST}")"
IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${PLIST}").pkg"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "${PLIST}")"
ARCHS="$(lipo -archs "${APP_DIR}/Contents/MacOS/LingxiHost")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lingxi-pkg.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

codesign --verify --deep --strict "${APP_DIR}"
mkdir -p "${WORK}/root/Library/Input Methods" "${WORK}/resources"
ditto --noextattr --norsrc "${APP_DIR}" "${WORK}/root/Library/Input Methods/Lingxi.app"
pkgbuild --analyze --root "${WORK}/root" "${WORK}/components.plist"
python3 - "${WORK}/components.plist" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, 'rb') as source:
    components = plistlib.load(source)
for component in components:
    # 固定覆盖输入法路径；禁止按 bundle ID 重定位到工作树或其他旧副本。
    component.update(BundleIsRelocatable=False, BundleHasStrictIdentifier=True,
                     BundleIsVersionChecked=False, BundleOverwriteAction='upgrade')
with open(path, 'wb') as target:
    plistlib.dump(components, target)
PY
pkgbuild --root "${WORK}/root" --component-plist "${WORK}/components.plist" \
  --identifier "${IDENTIFIER}" --version "${VERSION}" --install-location / \
  --ownership recommended "${WORK}/Lingxi-component.pkg"
cat > "${WORK}/resources/welcome.html" <<'HTML'
<html lang="zh-Hans"><meta charset="utf-8"><body>
<h1>安装灵犀</h1>
<p>安装或升级本机所有用户可用的灵犀输入法，覆盖 /Library/Input Methods/Lingxi.app。</p>
<p>安装器会请求管理员授权；已有的设置、API key、个人词库和学习记录会保留。</p>
<p>首次安装后，请在“系统设置 → 键盘 → 文字输入 → 编辑”中添加灵犀。</p>
</body></html>
HTML
cat > "${WORK}/resources/conclusion.html" <<'HTML'
<html lang="zh-Hans"><meta charset="utf-8"><body>
<h1>灵犀已安装</h1>
<p>请注销并重新登录，让 macOS 加载新版本输入法和图标。</p>
<p>如尚未启用，请在“系统设置 → 键盘 → 文字输入 → 编辑”中添加灵犀。</p>
</body></html>
HTML
# 使用 XML 库转义来自 bundle 的版本/标识；Installer 把相对 payload 根映射到系统根目录。
python3 - "${WORK}/Distribution.xml" "${IDENTIFIER}" "${VERSION}" "${MIN_OS}" "${ARCHS}" <<'PY'
import sys
from xml.etree.ElementTree import Element, SubElement, ElementTree
path, identifier, version, minimum, archs = sys.argv[1:]
root = Element('installer-gui-script', {'minSpecVersion': '2'})
SubElement(root, 'title').text = '灵犀'
SubElement(root, 'welcome', {'file': 'welcome.html', 'mime-type': 'text/html'})
SubElement(root, 'conclusion', {'file': 'conclusion.html', 'mime-type': 'text/html'})
SubElement(root, 'options', {'customize': 'never', 'require-scripts': 'false',
                           'hostArchitectures': ','.join(archs.split())})
SubElement(root, 'domains', {'enable_anywhere': 'false', 'enable_currentUserHome': 'false',
                           'enable_localSystem': 'true'})
SubElement(SubElement(root, 'allowed-os-versions'), 'os-version', {'min': minimum})
SubElement(SubElement(root, 'choices-outline'), 'line', {'choice': 'lingxi'})
choice = SubElement(root, 'choice', {'id': 'lingxi', 'visible': 'false', 'title': '灵犀'})
SubElement(choice, 'pkg-ref', {'id': identifier})
SubElement(root, 'pkg-ref', {'id': identifier, 'version': version,
                           'onConclusion': 'None'}).text = 'Lingxi-component.pkg'
ElementTree(root).write(path, encoding='utf-8', xml_declaration=True)
PY
productbuild --distribution "${WORK}/Distribution.xml" --package-path "${WORK}" \
  --resources "${WORK}/resources" "${WORK}/Lingxi.pkg"
pkgutil --payload-files "${WORK}/Lingxi.pkg" | grep -Fx './Library/Input Methods/Lingxi.app/Contents/Resources/AppIcon.icns' >/dev/null
# Finder 的 pkg 文件图标存于资源叉；DMG 与后续复制必须保留这些元数据。
/usr/bin/swift - "${WORK}/Lingxi.pkg" "${APP_DIR}/Contents/Resources/AppIcon.icns" <<'SWIFT'
import AppKit

guard let icon = NSImage(contentsOfFile: CommandLine.arguments[2]),
      NSWorkspace.shared.setIcon(icon, forFile: CommandLine.arguments[1], options: []) else {
    fputs("error: 无法给 pkg 设置灵犀图标\n", stderr)
    exit(1)
}
SWIFT
mv "${WORK}/Lingxi.pkg" "${OUTPUT}"
echo "installer: ${OUTPUT}"
echo "双击 pkg 安装/升级系统级灵犀；安装器会请求管理员授权，安装后注销并重新登录。"
