#!/usr/bin/env bash
#
# make-app-icon.sh — 从 design/ 的用户原创 SVG 生成 bundle 图标资源（离线、可复现）。
#
# 产物（入库；构建期用 --check 临时渲染比对，再复制已提交资源）：
#   Sources/MacInputMethodApp/Resources/AppIcon.icns
#       彩色 App 图标（Dock / Finder / 安装列表），源 design/logo-app-icon.svg，
#       10 个标准 iconset 表示（16…512 + 对应 @2x，最高 1024）。
#   Sources/MacInputMethodApp/Resources/MenuBarIcon.tiff
#       输入法菜单栏图标，源 design/logo-menubar.svg，
#       16×16@72dpi + 32×32@144dpi 两个表示（与 Apple 自带 AinuIM/TamilIM 同一形态）。
#
# 菜单栏图标为什么是「纯黑 + 透明背景」：
#   macOS 输入法图标走模板图（template image）通道——Info.plist 里
#   `tsInputMethodIconFileKey` 指向资源，`TISIconIsTemplate=true` 让系统按当前外观
#   （浅色菜单栏→黑、深色菜单栏→白）在绘制时着色。因此源图必须是黑色不透明字形 +
#   透明背景，而不是预先烘焙的黑/白两套：TIS 没有「按外观选文件」的公开 key
#   （`tsInputMethodAlternateIconFileKey` 是选中/高亮态，不是深浅外观），
#   模板标志是唯一受支持的机制。键名与文档依据：Carbon HIToolbox `TextServices.h` 的
#   kTSInputMethodIconFileKey，以及本机 Apple 自带 AinuIM/TamilIM/PluginIM 的 Info.plist；
#   同一依据也记在 Sources/MacInputMethodApp/Info.plist 的图标键注释里。
#
# 为什么用 sips 渲染，而不是 qlmanage / magick：
#   * sips 走 ImageIO 的 SVG 解析，实测渐变、径向氛围光、晶体辉光滤镜、星芒与浏览器渲染一致
#     （与 qlmanage 的输出逐像素接近，肉眼无差）；
#   * qlmanage 依赖 QuickLook agent：无窗口/CI 环境下会挂住不退出，输出落盘时机不确定
#     （实测 `qlmanage -t -s 32` 卡死）；
#   * magick 本机缺 rsvg delegate，会静默丢渐变与 filter，只能出错误结果。
#
# 用法：
#   Scripts/make-app-icon.sh              # 重新生成并写入 Resources/
#   Scripts/make-app-icon.sh --check      # 只校验磁盘产物与 design/ 源是否一致，不写文件
#   Scripts/make-app-icon.sh --out-dir D  # 写到指定目录（供检查/试验）
#
# 退出码：0 成功；1 生成或校验失败；2 用法错误。
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"              # apple/macos
REPO_ROOT="$(cd "${PACKAGE_DIR}/../.." && pwd)"            # 仓库根
DESIGN_DIR="${REPO_ROOT}/design"
RESOURCES_DIR="${PACKAGE_DIR}/Sources/MacInputMethodApp/Resources"

APP_ICON_SVG="${DESIGN_DIR}/logo-app-icon.svg"
MENUBAR_SVG="${DESIGN_DIR}/logo-menubar.svg"
APP_ICON_NAME="AppIcon.icns"
MENUBAR_ICON_NAME="MenuBarIcon.tiff"

# iconset 文件名 → 像素尺寸（iconutil 只认文件名，不看 DPI）。
ICONSET_ENTRIES=(
  "16 icon_16x16.png"
  "32 icon_16x16@2x.png"
  "32 icon_32x32.png"
  "64 icon_32x32@2x.png"
  "128 icon_128x128.png"
  "256 icon_128x128@2x.png"
  "256 icon_256x256.png"
  "512 icon_256x256@2x.png"
  "512 icon_512x512.png"
  "1024 icon_512x512@2x.png"
)
UNIQUE_SIZES=(16 32 64 128 256 512 1024)
MENUBAR_SIZES=(16 32)

OUT_DIR="${RESOURCES_DIR}"
MODE="write"

usage() {
  sed -n '2,/^set -euo pipefail/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)   MODE="check"; shift ;;
    --out-dir) [[ $# -ge 2 ]] || { echo "用法错误: --out-dir 需要参数" >&2; exit 2; }
               OUT_DIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "用法错误: 未知参数 $1" >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
note() { echo "    $*"; }

for tool in sips iconutil tiffutil python3; do
  command -v "${tool}" >/dev/null 2>&1 || fail "缺少必需工具: ${tool}"
done
[[ -f "${APP_ICON_SVG}" ]] || fail "缺少设计源: ${APP_ICON_SVG}"
[[ -f "${MENUBAR_SVG}" ]] || fail "缺少设计源: ${MENUBAR_SVG}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lingxi-icons.XXXXXX")" || fail "无法创建临时目录"
trap 'rm -rf "${TMP_DIR}"' EXIT

# 渲染成 PNG 并断言实际像素尺寸（sips 的 -Z 对非正方形会保持比例，静默产出错尺寸）。
render_png() { # <svg> <px> <out>
  local svg="$1" px="$2" out="$3" actual
  sips -s format png -Z "${px}" "${svg}" --out "${out}" >/dev/null 2>&1 || return 1
  [[ -s "${out}" ]] || return 1
  actual="$(sips -g pixelWidth "${out}" 2>/dev/null | awk '/pixelWidth/{print $2}')"
  [[ "${actual}" == "${px}" ]] || return 1
}

# 菜单栏模板图：design/logo-menubar.svg 用 currentColor，导出前在临时副本里固定为黑色。
# 不改动 design/ 里的用户原稿。
make_menubar_svg() { # <out>
  python3 - "${MENUBAR_SVG}" "$1" <<'PY'
import sys

src_path, out_path = sys.argv[1], sys.argv[2]
src = open(src_path, encoding='utf-8').read()
if 'currentColor' not in src:
    sys.exit('logo-menubar.svg 未使用 currentColor，需人工确认模板图着色约定')
open(out_path, 'w', encoding='utf-8').write(src.replace('currentColor', '#000000'))
PY
}

echo "==> 渲染 App 图标（${APP_ICON_SVG##*/}）"
mkdir -p "${TMP_DIR}/AppIcon.iconset"
# bash 3.2（macOS 自带 /bin/bash）没有关联数组：尺寸即文件名，直接拼路径，不建映射。
for px in "${UNIQUE_SIZES[@]}"; do
  render_png "${APP_ICON_SVG}" "${px}" "${TMP_DIR}/png-${px}.png" || fail "渲染失败: ${APP_ICON_SVG} @${px}px"
  note "${px}×${px}"
done
for entry in "${ICONSET_ENTRIES[@]}"; do
  set -- ${entry}
  cp "${TMP_DIR}/png-$1.png" "${TMP_DIR}/AppIcon.iconset/$2"
done
[[ "$(find "${TMP_DIR}/AppIcon.iconset" -type f -name '*.png' | wc -l | tr -d ' ')" == "${#ICONSET_ENTRIES[@]}" ]] \
  || fail "iconset 条目数不符"
iconutil -c icns -o "${TMP_DIR}/${APP_ICON_NAME}" "${TMP_DIR}/AppIcon.iconset" >/dev/null 2>&1 \
  || fail "iconutil 打包 icns 失败"
[[ -s "${TMP_DIR}/${APP_ICON_NAME}" ]] || fail "生成的 icns 为空"

echo "==> 渲染菜单栏模板图标（${MENUBAR_SVG##*/}，黑色 + 透明背景）"
make_menubar_svg "${TMP_DIR}/menubar-black.svg" || fail "派生黑色模板 SVG 失败"
for px in "${MENUBAR_SIZES[@]}"; do
  out="${TMP_DIR}/menubar-${px}.png"
  render_png "${TMP_DIR}/menubar-black.svg" "${px}" "${out}" || fail "渲染失败: menubar @${px}px"
  dpi=$(( px * 72 / 16 ))
  sips -s dpiWidth "${dpi}" -s dpiHeight "${dpi}" "${out}" >/dev/null 2>&1 \
    || fail "写入 DPI 失败: ${out}"
  [[ "$(sips -g hasAlpha "${out}" 2>/dev/null | awk '/hasAlpha/{print $2}')" == "yes" ]] \
    || fail "菜单栏图标必须保留透明背景（hasAlpha != yes）@${px}px"
  note "${px}×${px} @${dpi}dpi"
done
# -cat 而不是 -cathidpicheck：后者会把两个表示的 DPI 归一成 72，导致 @2x 表示被当成 32pt。
tiffutil -cat "${TMP_DIR}/menubar-16.png" "${TMP_DIR}/menubar-32.png" \
  -out "${TMP_DIR}/${MENUBAR_ICON_NAME}" >/dev/null 2>&1 \
  || fail "tiffutil 合并菜单栏图标失败"
[[ -s "${TMP_DIR}/${MENUBAR_ICON_NAME}" ]] || fail "生成的菜单栏 tiff 为空"

# 自检：生成的资源必须能被系统工具反解，且表示集合符合契约。
echo "==> 自检生成物"
iconutil -c iconset -o "${TMP_DIR}/roundtrip.iconset" "${TMP_DIR}/${APP_ICON_NAME}" >/dev/null 2>&1 \
  || fail "生成的 icns 无法解包"
[[ "$(find "${TMP_DIR}/roundtrip.iconset" -type f -name '*.png' | wc -l | tr -d ' ')" == "${#ICONSET_ENTRIES[@]}" ]] \
  || fail "icns 解包后的表示数量不符"
biggest="${TMP_DIR}/roundtrip.iconset/icon_512x512@2x.png"
[[ "$(sips -g pixelWidth "${biggest}" 2>/dev/null | awk '/pixelWidth/{print $2}')" == "1024" ]] \
  || fail "icns 最大表示不是 1024×1024"
tiff_widths="$(tiffutil -info "${TMP_DIR}/${MENUBAR_ICON_NAME}" 2>/dev/null \
  | sed -n 's/.*Image Width: \([0-9][0-9]*\).*/\1/p' | tr '\n' ' ')"
[[ "${tiff_widths}" == "16 32 " ]] \
  || fail "菜单栏 tiff 期望两个表示 16/32，实际 '${tiff_widths}'"
note "icns: ${#ICONSET_ENTRIES[@]} 个表示，最大 1024×1024"
note "tiff: ${tiff_widths}"

if [[ "${MODE}" == "check" ]]; then
  echo "==> 校验磁盘产物与 design/ 一致（不写文件）"
  rc=0
  for name in "${APP_ICON_NAME}" "${MENUBAR_ICON_NAME}"; do
    committed="${RESOURCES_DIR}/${name}"
    if [[ ! -f "${committed}" ]]; then
      echo "error: 缺少入库资源 ${committed#"${REPO_ROOT}"/}（运行 Scripts/make-app-icon.sh 生成）" >&2
      rc=1
      continue
    fi
    if cmp -s "${TMP_DIR}/${name}" "${committed}"; then
      note "${name}: 与当前 design/ 一致"
    else
      echo "error: ${committed#"${REPO_ROOT}"/} 与 design/ 源不一致（重新运行 Scripts/make-app-icon.sh）" >&2
      rc=1
    fi
  done
  exit "${rc}"
fi

mkdir -p "${OUT_DIR}"
for name in "${APP_ICON_NAME}" "${MENUBAR_ICON_NAME}"; do
  tmp_out="${OUT_DIR}/.${name}.tmp"
  cp "${TMP_DIR}/${name}" "${tmp_out}"
  mv "${tmp_out}" "${OUT_DIR}/${name}"
  note "写入 ${OUT_DIR#"${REPO_ROOT}"/}/${name}"
done
echo "完成。构建期会用 --check 核对 SVG 与这两个资源一致，再复制到 bundle。"
