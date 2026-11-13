#!/usr/bin/env bash
#
# build-input-method.sh — 构建 macOS 输入法和带说明/许可的分发 DMG。
# DMG 内含标准 Installer pkg；正式 dist 只保留 DMG。
#
# 为什么需要这个脚本（SwiftPM 契约缺口）：
#   SwiftPM **没有** `.app` 产物类型——`Package.swift` 只能声明 executable / library。
#   而 macOS 输入法（InputMethodKit / TIS）必须是一个 `CFBundlePackageType=APPL`
#   的 `.app` bundle（见 Apple IMKFR 与 rime/squirrel、vChewing 的实际 `Info.plist`）。
#   所以「SwiftPM product + shell script」里，SwiftPM 负责编译/链接，本脚本负责
#   按固定布局组装 `.app`、写入 Info.plist、ad-hoc 签名。这是当前唯一可行的确定性做法。
#
# 本脚本做的事（全部离线、可重复）：
#   1) 经固定 dual-wrap/lock/guard 重建 release libffi.a，再 `swift build` 链接；
#   2) 按固定布局组装 `<dist>/Lingxi.app`：
#        Lingxi.app/Contents/MacOS/LingxiHost      ← 可执行文件
#        Lingxi.app/Contents/Info.plist            ← Sources/MacInputMethodApp/Info.plist（IMK 契约）
#        Lingxi.app/Contents/PkgInfo               ← "APPL????"
#        Lingxi.app/Contents/Resources/            ← seed.lx / NOTICE-seed.txt / english-words.tsv /
#                                                      AppIcon.icns / MenuBarIcon.tiff
#   3) `plutil -lint` 校验 plist，`codesign` 做 ad-hoc 签名（TIS 要求已签名 bundle）；
#   4) 默认只在 `<dist>` 打包 `<version>-<arch>.dmg`；pkg 作为中间文件嵌入 DMG，
#      DMG 使用灵犀 Logo 作为卷图标，带安装说明与许可，安装目标为系统级 `/Library/Input Methods`；
#      `--app-only` 留给开发调试，可选 `--install` 直接安装本机副本。
#
# 导航交付门禁（T10，全部在任何 `--install` 替换之前完成）：
#   a) libffi.a 必须含 `lingxi_track_a.h` 声明的全部 lx_* 符号（旧归档缺 lx_host_query_slice /
#      lx_host_set_view 会在此被拒绝）；
#   b) 可执行文件（含 `--no-build` 复用的）必须真的定义这些符号，不接受来源不明的二进制；
#   c) 组装后写 `Contents/Resources/navigation-build.json`（提交树 / 生成物 / producer 三类事实，
#      不含用户路径），签名后再用 `verify-navigation-bundle.sh` 整体核对；
#   d) 安装只在 dirty=false 的提交树上放行，且装完再核对一次已安装副本。
#   e) 图标资源必须入库且可反解（AppIcon.icns 10 个表示、MenuBarIcon.tiff 16/32 透明模板图），
#      构建期对照 SVG 验证后拷贝；图标键、文件名与资源三方由本脚本核对。
#   不使用 dlsym 兜底：符号缺失就是失败。
#
# 不修改 Rust；模型资源只显式离线准备（ORT 为固定 SwiftPM 构建依赖）。
#
# 用法：
#   Scripts/build-input-method.sh [--debug] [--dist DIR] [--install] [--no-sign] [--no-build]
#                                 [--app-only] [--bin-dir DIR] [--allow-dirty] [--full-dictionaries DIR]
#                                 [--local-context-model DIR]
#
# 环境变量：LINGXI_INSTALL_ROOT 覆盖安装根（默认 ~/Library/Input Methods；供测试隔离）。
#
set -euo pipefail

usage() {
  cat <<'USAGE'
用法: build-input-method.sh [选项]

选项:
  --debug        用 SwiftPM 的 debug 配置构建（默认 release）
  --dist DIR     产物目录（默认 apple/macos/dist）
  --install      额外复制到 ~/Library/Input Methods/（默认仅构建安装包，不安装）
  --app-only     仅构建开发用 .app，不生成 pkg/DMG
  --no-sign      跳过 codesign，同时不生成 pkg/DMG（默认 ad-hoc 签名）
  --no-build     跳过 Rust/Swift build，只复用本工作树 gate 已登记的 receipt 与匹配产物
  --bin-dir DIR  指定可执行文件所在目录（默认取 swift build --show-bin-path；供测试隔离）
  --manifest     --no-build 时提供先前正常 build 产出的 manifest（receipt），可核对 commit / tree /
                 header / archive / binary 全部真实匹配
  --full-dictionaries DIR
                 完整词库资源目录；必须含 base.lx、domain.lx、NOTICE-base.txt、NOTICE-domain.txt
  --local-context-model DIR
                 显式包含离线准备的固定本地模型与许可；无此选项仍可构建完整 L1
  --allow-dirty  仅允许 --app-only / --no-sign 调试构建使用 dirty 工作树；安装或 pkg 禁止
  -h, --help     显示本帮助

始终以 release 归档 core/target/release/libffi.a 链接（Package.swift 内固定路径）；
正常构建必须经 apple/Scripts/cargo-guarded.sh（双锁与 4 GiB guard），无旁路。
--install 不接受 --no-sign；--allow-dirty 只允许非安装调试。
USAGE
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"        # apple/macos
REPO_ROOT="$(cd "${PACKAGE_DIR}/../.." && pwd)"      # 仓库根
RUST_STATICLIB="${REPO_ROOT}/core/target/release/libffi.a"
FFI_HEADER="${REPO_ROOT}/core/crates/ffi/include/lingxi_track_a.h"
VERIFIER="${SCRIPT_DIR}/verify-navigation-bundle.sh"
MANIFEST_RELATIVE="Contents/Resources/navigation-build.json"
SEED_DICT="${REPO_ROOT}/core/data/out/seed.lx"
SEED_NOTICE="${REPO_ROOT}/core/data/out/NOTICE-seed.txt"
# 英文词表安装产物（`make english-pack`）。它只是数据资产：随包同步替换，运行时由宿主
# 进程从 bundle 读文件，不联网、不写用户目录，也**不**进任何 .lx。
ENGLISH_WORDS="${REPO_ROOT}/core/data/out/english-words.tsv"
EMOJI_ANNOTATIONS="${REPO_ROOT}/core/data/out/emoji-annotations.tsv"
EMOJI_SEARCH="${REPO_ROOT}/core/data/out/emoji-search.tsv"
EMOJI_NOTICE="${REPO_ROOT}/core/data/out/NOTICE-emoji.txt"
EMOJI_VALIDATOR="${SCRIPT_DIR}/validate-emoji-resource.py"
AUXILIARY_DIR="${REPO_ROOT}/core/data/out"
AUXILIARY_VALIDATOR="${REPO_ROOT}/core/tools/auxiliary/verify_strokes.py"
LEVELS_EN="${REPO_ROOT}/core/data/levels/levels-en.tsv"
LEVELS_NOTICE="${REPO_ROOT}/core/data/levels/NOTICE-levels-en.txt"
ENGLISH_RESOURCE_HEADER="# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"
INFOPLIST_SRC="${PACKAGE_DIR}/Sources/MacInputMethodApp/Info.plist"
ENTITLEMENTS_SRC="${PACKAGE_DIR}/LingxiHost.entitlements"
VOICE_METADATA_VERIFIER="${SCRIPT_DIR}/verify-voice-metadata.py"
ICON_RESOURCES_DIR="${PACKAGE_DIR}/Sources/MacInputMethodApp/Resources"
APP_ICON_NAME="AppIcon.icns"
MENUBAR_ICON_NAME="MenuBarIcon.tiff"

CONFIGURATION="release"
DIST_DIR="${PACKAGE_DIR}/dist"
DO_INSTALL=0
DO_SIGN=1
DO_PACKAGE=1
DO_BUILD=1
ALLOW_DIRTY=0
BIN_DIR_OVERRIDE=""
EXECUTABLE_NAME="LingxiHost"
BUNDLE_NAME="Lingxi.app"
CONNECTION_NAME="com.lingxi.inputmethod.TrackA_Connection"
MANIFEST_PATH=""
LOCAL_CONTEXT_MODEL_DIR=""
LOCAL_CONTEXT_PREPARER="${SCRIPT_DIR}/prepare-local-context-model.py"
# 默认使用完整词库（当 core/data/out 存在时），避免意外打包轻量词库
if [[ -d "${REPO_ROOT}/core/data/out" && -f "${REPO_ROOT}/core/data/out/base.lx" && -f "${REPO_ROOT}/core/data/out/domain.lx" ]]; then
  FULL_DICT_DIR="${REPO_ROOT}/core/data/out"
else
  FULL_DICT_DIR=""
fi
SNAP_DIR=""
STAGED_DIR=""
INSTALL_LOCK=""
INSTALL_COMMITTED=0
INSTALL_ATTEMPTED=0
BUILD_TEMP=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)    CONFIGURATION="debug"; shift ;;
    --dist)     DIST_DIR="$2"; shift 2 ;;
    --install)  DO_INSTALL=1; shift ;;
    --app-only) DO_PACKAGE=0; shift ;;
    --no-sign)  DO_SIGN=0; DO_PACKAGE=0; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    --bin-dir)  BIN_DIR_OVERRIDE="$2"; shift 2 ;;
    --manifest) MANIFEST_PATH="$2"; shift 2 ;;
    --full-dictionaries) FULL_DICT_DIR="$2"; shift 2 ;;
    --local-context-model)
      [[ $# -ge 2 && -n "$2" ]] || { printf 'error: --local-context-model requires DIR\n' >&2; exit 2; }
      LOCAL_CONTEXT_MODEL_DIR="$2"; shift 2 ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

# Explicit invalid resources fail before any build/bundle side effects; omission stays L1-only.
if [[ -n "${LOCAL_CONTEXT_MODEL_DIR}" ]]; then
  python3 -I "${LOCAL_CONTEXT_PREPARER}" --verify "${LOCAL_CONTEXT_MODEL_DIR}" \
    || fail "固定本地模型资源或许可校验失败"
fi

# shellcheck source=release-gates.sh
source "${SCRIPT_DIR}/release-gates.sh"
[[ "${DO_INSTALL}" -eq 0 || "${DO_SIGN}" -eq 1 ]] || fail "--no-sign --install 禁止：生产安装必须签名并验证"
[[ "${DO_BUILD}" -eq 0 || -z "${BIN_DIR_OVERRIDE}" ]] || fail "--bin-dir 只用于 --no-build"

# EXIT 与信号共用回滚：只有 post-swap verify 成功后才能删除旧安装。
cleanup() {
  local rc=$?
  trap - EXIT
  trap '' INT TERM  # 回滚不再被第二个可捕获信号打断
  if [[ "${INSTALL_COMMITTED}" -eq 0 ]]; then
    if [[ -n "${SNAP_DIR}" && ( -e "${SNAP_DIR}/${BUNDLE_NAME}" || -L "${SNAP_DIR}/${BUNDLE_NAME}" ) ]]; then
      rm -rf "${TARGET}"
      if ! mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"; then
        echo "error: 恢复旧安装失败；保留唯一备份 ${SNAP_DIR}，请手动恢复" >&2
        SNAP_DIR=""
        rc=1
      fi
    elif [[ "${INSTALL_ATTEMPTED}" -eq 1 ]]; then
      rm -rf "${TARGET}"
    fi
  fi
  [[ -z "${SNAP_DIR}" ]] || rm -rf "${SNAP_DIR}"
  [[ -z "${STAGED_DIR}" ]] || rm -rf "${STAGED_DIR}"
  [[ -z "${INSTALL_LOCK}" ]] || rmdir "${INSTALL_LOCK}"
  [[ -z "${BUILD_TEMP}" ]] || rm -rf "${BUILD_TEMP}"
  exit "${rc}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# --dist 不得指向安装路径或其祖先/后代（包括软链别名），否则组装的 rm -rf 会提前毁掉旧包。
python3 - "${DIST_DIR}/${BUNDLE_NAME}" "${LINGXI_INSTALL_ROOT:-${HOME}/Library/Input Methods}/${BUNDLE_NAME}" <<'PY'
import os, sys
app, target = map(os.path.realpath, sys.argv[1:])
if os.path.commonpath([app, target]) in [app, target]:
    raise SystemExit('error: --dist 与安装路径重叠，禁止直接组装到安装目录')
PY
SOURCE_BEFORE="$(release_source_fingerprint "${REPO_ROOT}")" || fail "无法读取源码身份"
if [[ -n "$(release_dirty_status "${REPO_ROOT}")" ]]; then
  [[ "${ALLOW_DIRTY}" -eq 1 && "${DO_INSTALL}" -eq 0 && "${DO_PACKAGE}" -eq 0 ]] || fail "dirty 工作树禁止发布/安装（包括 Scripts、docs 与未跟踪文件）；本地调试用 --app-only --allow-dirty"
fi
BUILD_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/lingxi-release.XXXXXX")"
# 提前拷贝 receipt：--manifest 可以指向稍后会重组的 dist bundle 内部。
if [[ "${DO_BUILD}" -eq 0 ]]; then
  [[ -n "${MANIFEST_PATH}" && -f "${MANIFEST_PATH}" ]] || fail "--no-build 必须提供 --manifest PATH（已登记的 receipt）；LingxiHost 来源不可现场补造"
  cp "${MANIFEST_PATH}" "${BUILD_TEMP}/receipt.json"
  MANIFEST_PATH="${BUILD_TEMP}/receipt.json"
fi

# emoji-pack 只转换已缓存的 Unicode/CLDR 输入；`core/Makefile` 不传 `--download`，因此普通构建不联网。
# 测试夹具没有 core/Makefile，直接校验预置产物，避免测试引入生成或网络依赖。
if [[ "${DO_BUILD}" -eq 1 && -f "${REPO_ROOT}/core/Makefile" ]]; then
  step "(cd core && make emoji-pack)"
  (cd "${REPO_ROOT}/core" && make emoji-pack) || fail "emoji-pack 生成失败；未运行编译或安装"
fi

# ---------------------------------------------------------------------------
# 0) 前置检查：所有输入必须在场，否则明确失败（不静默降级）。
# ---------------------------------------------------------------------------
[[ -f "${INFOPLIST_SRC}" ]] || fail "缺少 Info.plist: ${INFOPLIST_SRC}"
python3 "${VOICE_METADATA_VERIFIER}" usage "${INFOPLIST_SRC}" || fail "语音权限描述验证失败"
python3 "${VOICE_METADATA_VERIFIER}" entitlements "${ENTITLEMENTS_SRC}" || fail "语音 entitlement 验证失败"
[[ -f "${SEED_DICT}" ]] || fail "缺少 seed.lx: ${SEED_DICT}。请先在 core/ 运行 make seed"
[[ -f "${SEED_NOTICE}" ]] || fail "缺少 NOTICE-seed.txt: ${SEED_NOTICE}。请先在 core/ 运行 make seed"
if [[ -n "${FULL_DICT_DIR}" ]]; then
  for resource in base.lx domain.lx NOTICE-base.txt NOTICE-domain.txt; do
    [[ -s "${FULL_DICT_DIR}/${resource}" ]] || fail "完整词库目录缺少非空 ${resource}: ${FULL_DICT_DIR}"
  done
fi
[[ -f "${ENGLISH_WORDS}" ]] || fail "缺少 english-words.tsv: ${ENGLISH_WORDS}。请先在 core/ 运行 make english-pack"
[[ -s "${ENGLISH_WORDS}" ]] || fail "english-words.tsv 为空: ${ENGLISH_WORDS}"
[[ -f "${EMOJI_ANNOTATIONS}" ]] || fail "缺少 emoji-annotations.tsv: ${EMOJI_ANNOTATIONS}。请先在 core/ 运行 make emoji-pack"
[[ -s "${EMOJI_ANNOTATIONS}" ]] || fail "emoji-annotations.tsv 为空: ${EMOJI_ANNOTATIONS}"
[[ "$(head -n 1 "${EMOJI_ANNOTATIONS}")" == "# lingxi-emoji-resource-v1 word emoji" ]] \
  || fail "emoji-annotations.tsv 不是 lingxi-emoji-resource-v1"
[[ -f "${EMOJI_SEARCH}" ]] || fail "缺少 emoji-search.tsv: ${EMOJI_SEARCH}。请先在 core/ 运行 make emoji-pack"
[[ -s "${EMOJI_SEARCH}" ]] || fail "emoji-search.tsv 为空: ${EMOJI_SEARCH}"
python3 "${EMOJI_VALIDATOR}" --search --repo-root "${REPO_ROOT}" --resource "${EMOJI_SEARCH}" \
  || fail "emoji-search.tsv 未通过运行时语义验证"
[[ -f "${EMOJI_NOTICE}" ]] || fail "缺少 NOTICE-emoji.txt: ${EMOJI_NOTICE}。请先在 core/ 运行 make emoji-pack"
[[ -s "${EMOJI_NOTICE}" ]] || fail "NOTICE-emoji.txt 为空: ${EMOJI_NOTICE}"
grep -qi 'UNICODE LICENSE V3' "${EMOJI_NOTICE}" || fail "NOTICE-emoji.txt 缺少 Unicode License v3 署名"
python3 "${EMOJI_VALIDATOR}" --repo-root "${REPO_ROOT}" --resource "${EMOJI_ANNOTATIONS}" \
  || fail "emoji-annotations.tsv 未通过运行时语义验证"
python3 "${AUXILIARY_VALIDATOR}" --directory "${AUXILIARY_DIR}" \
  || fail "辅助码资源不完整或来源校验失败；请先在 core/ 运行 make auxiliary-pack"
[[ -f "${LEVELS_EN}" ]] || fail "缺少 levels-en.tsv: ${LEVELS_EN}"
[[ -s "${LEVELS_EN}" ]] || fail "levels-en.tsv 为空: ${LEVELS_EN}"
[[ -f "${LEVELS_NOTICE}" ]] || fail "缺少 NOTICE-levels-en.txt: ${LEVELS_NOTICE}"
grep -qi 'CEFR-J.*1.5' "${LEVELS_NOTICE}" || fail "levels NOTICE 缺少 CEFR-J 1.5 署名"
grep -qi 'Octanove.*1.0' "${LEVELS_NOTICE}" || fail "levels NOTICE 缺少 Octanove 1.0 署名"
awk -F '\t' 'BEGIN { ok=1 } !/^#/ && NF != 2 { ok=0 } !/^#/ && $1 !~ /^(A1|A2|B1|B2|C1|C2)$/ { ok=0 } !/^#/ && $2 == "" { ok=0 } END { exit(ok ? 0 : 1) }' "${LEVELS_EN}" || fail "levels-en.tsv 行格式或 CEFR 等级无效"
[[ "$(head -n 1 "${ENGLISH_WORDS}")" == "${ENGLISH_RESOURCE_HEADER}" ]] \
  || fail "english-words.tsv 不是 english-resource-v2；请在 core/ 运行 make english-pack（禁止用 v1 资源发布）"
[[ -f "${PACKAGE_DIR}/Package.swift" ]] || fail "缺少 Package.swift: ${PACKAGE_DIR}/Package.swift"
# 图标是入库资源：先检查文件，再用 design/ 源临时渲染比对；不在构建时改写入库资源。
for icon in "${APP_ICON_NAME}" "${MENUBAR_ICON_NAME}"; do
  icon_path="${ICON_RESOURCES_DIR}/${icon}"
  [[ -f "${icon_path}" ]] \
    || fail "缺少图标资源: ${icon_path}。请先运行 bash Scripts/make-app-icon.sh 生成并提交"
  [[ -s "${icon_path}" ]] || fail "图标资源为空: ${icon}"
done
[[ "$(head -c 4 "${ICON_RESOURCES_DIR}/${APP_ICON_NAME}")" == "icns" ]] \
  || fail "${APP_ICON_NAME} 不是 ICNS 文件（magic 不是 'icns'）"
# 在编译前对照 SVG 重新渲染到临时目录，防止只更新设计却发布旧二进制图标。
step "校验 SVG 与入库图标一致"
bash "${SCRIPT_DIR}/make-app-icon.sh" --check || fail "图标与 SVG 不一致；先运行 make-app-icon.sh 更新资源"

[[ -f "${FFI_HEADER}" ]] || fail "缺少 Rust ABI 头文件: ${FFI_HEADER}"
command -v python3 >/dev/null 2>&1 || fail "缺少必需工具: python3（emoji 资源语义验证需要）"
[[ -f "${VERIFIER}" ]] || fail "缺少验证器: ${VERIFIER}"
[[ -f "${EMOJI_VALIDATOR}" ]] || fail "缺少 emoji 资源验证器: ${EMOJI_VALIDATOR}"

# 来源门禁：不能把已有归档的 hash/符号当作当前源码构建证据。
if [[ "${DO_BUILD}" -eq 1 ]]; then
  [[ -x "${RELEASE_WRAPPER}" && -x "${RELEASE_GUARD}" ]] || fail "缺少共享 Apple wrapper/guard，禁止绕过 Rust 构建门禁"
  step "${RELEASE_WRAPPER} ${RELEASE_CARGO_COMMAND}（cwd=core）"
  # 删除单个忽略产物，确保 target/config/env 指向别处时不会误用旧归档。
  # Cargo 发现最终输出缺失会重新产出；不清理 target 或任何用户数据。
  rm -f "${RUST_STATICLIB}"
  (cd "${REPO_ROOT}/core" && "${RELEASE_WRAPPER}" cargo build -p ffi --release --locked --offline \
    --target-dir "${REPO_ROOT}/core/target") || fail "guarded Rust release build 失败；未运行 Swift 链接"
fi
[[ -f "${RUST_STATICLIB}" ]] || fail "缺少 Rust release staticlib: ${RUST_STATICLIB}"
ARCHIVE_BEFORE="$(release_sha256 "${RUST_STATICLIB}")"
HEADER_BEFORE="$(release_sha256 "${FFI_HEADER}")"
[[ "$(release_source_fingerprint "${REPO_ROOT}")" == "${SOURCE_BEFORE}" ]] || fail "Rust build 期间源码/HEAD/tree 变化"

# 导航门禁 a)：archive 必须含头文件声明的全部符号。在 Swift 链接之前拒绝旧归档。
step "校验 libffi.a 符号（旧归档会在此被拒绝）"
bash "${VERIFIER}" --check-archive --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" \
  || fail "libffi.a 缺少头文件声明的符号，拒绝继续（未替换任何已安装的 bundle）。请重建: cargo build -p ffi --release"

# ---------------------------------------------------------------------------
# 1) 编译（SwiftPM 负责编译/链接；Rust staticlib 已经 guarded build）。
# ---------------------------------------------------------------------------
if [[ -n "${BIN_DIR_OVERRIDE}" ]]; then
  BIN_DIR="${BIN_DIR_OVERRIDE}"
else
  BIN_DIR="$(swift build -c "${CONFIGURATION}" --package-path "${PACKAGE_DIR}" --show-bin-path)"
fi
EXECUTABLE="${BIN_DIR}/${EXECUTABLE_NAME}"
TRANSLATION_LOCK="${PACKAGE_DIR}/Runtime/llama-runtime.lock.json"
TRANSLATION_HELPER="${PACKAGE_DIR}/TranslationHelper/.build/release/LingxiTranslationHelper"
if [[ -f "${TRANSLATION_LOCK}" ]]; then
  if [[ "${DO_BUILD}" -eq 1 ]]; then
    step "构建固定版本的离线翻译 helper"
    bash "${SCRIPT_DIR}/build-translation-runtime.sh" || fail "离线翻译 helper 构建失败"
  fi
  [[ -x "${TRANSLATION_HELPER}" ]] || fail "缺少离线翻译 helper；请先运行 build-translation-runtime.sh"
fi

if [[ "${DO_BUILD}" -eq 1 ]]; then
  if [[ -n "${BIN_DIR_OVERRIDE}" ]]; then
    fail "--bin-dir 只用于 --no-build（复用既有可执行文件），不能与构建同用"
  fi
  step "swift build -c ${CONFIGURATION} (${PACKAGE_DIR})"
  # SwiftPM 不保证感知 Package.swift 外部 archive 的内容变化，强制重新链接最终产品。
  rm -f "${EXECUTABLE}"
  swift build -c "${CONFIGURATION}" --package-path "${PACKAGE_DIR}"
  [[ "$(release_sha256 "${RUST_STATICLIB}")" == "${ARCHIVE_BEFORE}" ]] || fail "Swift 链接期间 archive 变化，拒绝生成 receipt"
  [[ "$(release_source_fingerprint "${REPO_ROOT}")" == "${SOURCE_BEFORE}" ]] || fail "Swift build 期间源码/HEAD/tree 变化，拒绝生成 receipt"
else
  step "跳过构建（--no-build），复用 ${EXECUTABLE}；仍校验符号与 manifest"
fi
[[ -x "${EXECUTABLE}" ]] || fail "可执行文件不存在或不可执行: ${EXECUTABLE}（${EXECUTABLE_NAME}）"

# 导航门禁 b)：可执行文件必须真的定义 Rust 符号（--no-build 复用的二进制同样不能来源不明）。
step "校验可执行文件符号"
bash "${VERIFIER}" --check-executable "${EXECUTABLE}" --header "${FFI_HEADER}" \
  || fail "可执行文件 ${EXECUTABLE_NAME} 缺少头文件声明的 Rust 符号，不是导航构建"
# 复用的可执行文件不得比 archive 更旧：旧于归档说明它链接的是更早的 libffi.a。
if [[ "${DO_BUILD}" -eq 0 && "${EXECUTABLE}" -ot "${RUST_STATICLIB}" ]]; then
  fail "--no-build 复用的 ${EXECUTABLE_NAME} 比 libffi.a 更旧，可能链接的是旧归档；请去掉 --no-build 重新构建"
fi

# 导航门禁 d)：--no-build 必须提供先前正常 build 产出的 manifest（receipt），可核对
# commit / tree / header / archive / binary 全部真实匹配；mtime 不足以证明来源，
# 现场重 emit 的 manifest 也不接受。这一道先于组装、签名与安装。
if [[ "${DO_BUILD}" -eq 0 ]]; then
  if [[ -z "${MANIFEST_PATH}" ]]; then
    fail "--no-build 必须提供 --manifest PATH（先前正常 build 产出的 receipt）；mtime 不足以证明来源，请去掉 --no-build 重新构建"
  fi
  [[ -f "${MANIFEST_PATH}" ]] || fail "--manifest 指向的文件不存在: ${MANIFEST_PATH}"
  step "校验 --manifest receipt（commit / tree / header / archive / binary 全部匹配）"
  bash "${VERIFIER}" --check-receipt --manifest "${MANIFEST_PATH}" --repo-root "${REPO_ROOT}" \
    --header "${FFI_HEADER}" --archive "${RUST_STATICLIB}" \
    --receipt-executable "${EXECUTABLE}" \
    || fail "--manifest receipt 核对未通过：拒绝复用该 ${EXECUTABLE_NAME}，请去掉 --no-build 重新构建"
fi

# ---------------------------------------------------------------------------
# 2) 组装 .app（固定布局，每次先清空旧的 bundle 目录）。
# ---------------------------------------------------------------------------
APP_DIR="${DIST_DIR}/${BUNDLE_NAME}"
step "组装 ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"

cp "${EXECUTABLE}" "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}"
chmod 0755 "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}"
if [[ -f "${TRANSLATION_LOCK}" ]]; then
  mkdir -p "${APP_DIR}/Contents/Helpers" "${APP_DIR}/Contents/Resources/TranslationRuntime"
  cp "${TRANSLATION_HELPER}" "${APP_DIR}/Contents/Helpers/LingxiTranslationHelper"
  chmod 0755 "${APP_DIR}/Contents/Helpers/LingxiTranslationHelper"
  cp "${TRANSLATION_LOCK}" "${APP_DIR}/Contents/Resources/TranslationRuntime/llama-runtime.lock.json"
  cp "${PACKAGE_DIR}/Runtime/LICENSE-llama.txt" "${APP_DIR}/Contents/Resources/TranslationRuntime/LICENSE-llama.txt"
fi
# SwiftPM may emit a linker ad-hoc signature. Normalize the copied Mach-O
# through the same entitlements/signature layout used below, then remove the
# temporary signature so manifest bytes round-trip after the bundle is signed.
codesign --remove-signature "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}" >/dev/null 2>&1 || true
# 使用与 bundle 签名相同的 identifier：签名长度不同会改变去签名后的 Mach-O 字节。
NORMALIZE_IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${INFOPLIST_SRC}")"
codesign --force --sign - --identifier "${NORMALIZE_IDENTIFIER}" --timestamp=none --pagesize 4096 --entitlements "${ENTITLEMENTS_SRC}" "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}" >/dev/null \
  || fail "无法规范化 SwiftPM linker signature"
codesign --remove-signature "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}" >/dev/null \
  || fail "无法移除临时 linker signature"
cp "${SEED_DICT}" "${APP_DIR}/Contents/Resources/seed.lx"
cp "${SEED_NOTICE}" "${APP_DIR}/Contents/Resources/NOTICE-seed.txt"
if [[ -n "${LOCAL_CONTEXT_MODEL_DIR}" ]]; then
  python3 -I "${LOCAL_CONTEXT_PREPARER}" --copy "${LOCAL_CONTEXT_MODEL_DIR}" \
    "${APP_DIR}/Contents/Resources/LocalContextModel" || fail "本地模型 bundle 拷贝/校验失败"
else
  # ORT is statically linked even in an L1-only package; its pinned notices are mandatory.
  python3 -I "${LOCAL_CONTEXT_PREPARER}" --copy-runtime-notices \
    "${APP_DIR}/Contents/Resources/LocalContextModel" || fail "ORT 许可拷贝/校验失败"
fi
if [[ -n "${FULL_DICT_DIR}" ]]; then
  for resource in base.lx domain.lx NOTICE-base.txt NOTICE-domain.txt; do
    cp "${FULL_DICT_DIR}/${resource}" "${APP_DIR}/Contents/Resources/${resource}"
  done
fi
cp "${ENGLISH_WORDS}" "${APP_DIR}/Contents/Resources/english-words.tsv"
cp "${EMOJI_ANNOTATIONS}" "${APP_DIR}/Contents/Resources/emoji-annotations.tsv"
cp "${EMOJI_SEARCH}" "${APP_DIR}/Contents/Resources/emoji-search.tsv"
cp "${EMOJI_NOTICE}" "${APP_DIR}/Contents/Resources/NOTICE-emoji.txt"
for auxiliary_name in aux-strokes.tsv aux-strokes-manifest.json NOTICE-auxiliary.txt LICENSE-OFL-1.1.txt; do
  cp "${AUXILIARY_DIR}/${auxiliary_name}" "${APP_DIR}/Contents/Resources/${auxiliary_name}"
done
cp "${LEVELS_EN}" "${APP_DIR}/Contents/Resources/levels-en.tsv"
cp "${LEVELS_NOTICE}" "${APP_DIR}/Contents/Resources/NOTICE-levels-en.txt"
cp "${ICON_RESOURCES_DIR}/${APP_ICON_NAME}" "${APP_DIR}/Contents/Resources/${APP_ICON_NAME}"
cp "${ICON_RESOURCES_DIR}/${MENUBAR_ICON_NAME}" "${APP_DIR}/Contents/Resources/${MENUBAR_ICON_NAME}"
cp "${INFOPLIST_SRC}" "${APP_DIR}/Contents/Info.plist"
for lproj in "${PACKAGE_DIR}/Sources/MacInputMethodApp/Localization/"*.lproj; do
  [[ -f "${lproj}/InfoPlist.strings" ]] || fail "本地化目录缺少 InfoPlist.strings: ${lproj}"
  plutil -lint "${lproj}/InfoPlist.strings" >/dev/null || fail "InfoPlist.strings 非法: ${lproj}"
  mkdir -p "${APP_DIR}/Contents/Resources/$(basename "${lproj}")"
  cp "${lproj}/InfoPlist.strings" "${APP_DIR}/Contents/Resources/$(basename "${lproj}")/InfoPlist.strings"
done
zh_name="$(plutil -extract com\\.lingxi\\.inputmethod\\.TrackA\\.Hans raw -o - "${APP_DIR}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" 2>/dev/null || true)"
[[ "${zh_name}" == "灵犀" ]] || fail "zh-Hans 输入模式显示名期望 '灵犀'，实际 '${zh_name}'"
printf 'APPL????' > "${APP_DIR}/Contents/PkgInfo"

[[ -f "${APP_DIR}/Contents/Resources/seed.lx" ]] || fail "bundle 缺少 Resources/seed.lx"
[[ -s "${APP_DIR}/Contents/Resources/seed.lx" ]] || fail "bundle 内 seed.lx 为空"
[[ -f "${APP_DIR}/Contents/Resources/NOTICE-seed.txt" ]] || fail "bundle 缺少 Resources/NOTICE-seed.txt"
if [[ -n "${FULL_DICT_DIR}" ]]; then
  for resource in base.lx domain.lx NOTICE-base.txt NOTICE-domain.txt; do
    [[ -s "${APP_DIR}/Contents/Resources/${resource}" ]] || fail "bundle 完整词库资源无效: ${resource}"
  done
  # 验证完整词库大小：base.lx 应该 > 40M（实际约 51M），防止误打包轻量词库
  BASE_SIZE="$(stat -f%z "${APP_DIR}/Contents/Resources/base.lx" 2>/dev/null || echo 0)"
  MIN_BASE_SIZE="$((40 * 1024 * 1024))"  # 40 MiB
  if [[ "${BASE_SIZE}" -lt "${MIN_BASE_SIZE}" ]]; then
    fail "base.lx 大小异常：实际 $(numfmt --to=iec-i --suffix=B "${BASE_SIZE}" 2>/dev/null || echo "${BASE_SIZE} bytes")，期望 > $(numfmt --to=iec-i --suffix=B "${MIN_BASE_SIZE}" 2>/dev/null || echo "${MIN_BASE_SIZE} bytes")。可能误打包了轻量词库。"
  fi
  step "词库大小验证通过：base.lx $(numfmt --to=iec-i --suffix=B "${BASE_SIZE}" 2>/dev/null || echo "${BASE_SIZE} bytes")"
fi
python3 "${AUXILIARY_VALIDATOR}" --directory "${APP_DIR}/Contents/Resources" \
  || fail "bundle 辅助码资源不完整或来源校验失败"
[[ -f "${APP_DIR}/Contents/Resources/english-words.tsv" ]] || fail "bundle 缺少 Resources/english-words.tsv"
[[ -s "${APP_DIR}/Contents/Resources/english-words.tsv" ]] || fail "bundle 内 english-words.tsv 为空"
[[ -f "${APP_DIR}/Contents/Resources/emoji-annotations.tsv" ]] || fail "bundle 缺少 Resources/emoji-annotations.tsv"
[[ -s "${APP_DIR}/Contents/Resources/emoji-annotations.tsv" ]] || fail "bundle 内 emoji-annotations.tsv 为空"
[[ "$(head -n 1 "${APP_DIR}/Contents/Resources/emoji-annotations.tsv")" == "# lingxi-emoji-resource-v1 word emoji" ]] \
  || fail "bundle emoji-annotations.tsv 版本无效"
[[ -s "${APP_DIR}/Contents/Resources/emoji-search.tsv" ]] || fail "bundle 内 emoji-search.tsv 缺失或为空"
python3 "${EMOJI_VALIDATOR}" --search --repo-root "${REPO_ROOT}" \
  --resource "${APP_DIR}/Contents/Resources/emoji-search.tsv" \
  || fail "bundle emoji-search.tsv 未通过运行时语义验证"
[[ -f "${APP_DIR}/Contents/Resources/NOTICE-emoji.txt" ]] || fail "bundle 缺少 Resources/NOTICE-emoji.txt"
[[ -s "${APP_DIR}/Contents/Resources/NOTICE-emoji.txt" ]] || fail "bundle 内 NOTICE-emoji.txt 为空"
grep -qi 'UNICODE LICENSE V3' "${APP_DIR}/Contents/Resources/NOTICE-emoji.txt" \
  || fail "bundle NOTICE-emoji.txt 缺少 Unicode License v3 署名"
python3 "${EMOJI_VALIDATOR}" --repo-root "${REPO_ROOT}" \
  --resource "${APP_DIR}/Contents/Resources/emoji-annotations.tsv" \
  || fail "bundle emoji-annotations.tsv 未通过运行时语义验证"
[[ -s "${APP_DIR}/Contents/Resources/levels-en.tsv" ]] || fail "bundle 内 levels-en.tsv 为空"
[[ -s "${APP_DIR}/Contents/Resources/NOTICE-levels-en.txt" ]] || fail "bundle 内 NOTICE-levels-en.txt 为空"
grep -qi 'CEFR-J.*1.5' "${APP_DIR}/Contents/Resources/NOTICE-levels-en.txt" || fail "bundle levels NOTICE 缺少 CEFR-J 1.5 署名"
grep -qi 'Octanove.*1.0' "${APP_DIR}/Contents/Resources/NOTICE-levels-en.txt" || fail "bundle levels NOTICE 缺少 Octanove 1.0 署名"
awk -F '\t' 'BEGIN { ok=1 } !/^#/ && NF != 2 { ok=0 } !/^#/ && $1 !~ /^(A1|A2|B1|B2|C1|C2)$/ { ok=0 } !/^#/ && $2 == "" { ok=0 } END { exit(ok ? 0 : 1) }' "${APP_DIR}/Contents/Resources/levels-en.tsv" || fail "bundle levels-en.tsv 行格式或 CEFR 等级无效"

# 图标：拷进 bundle 后立即用系统工具反解，验证的是产物而不是源文件。
[[ -f "${APP_DIR}/Contents/Resources/${APP_ICON_NAME}" ]] || fail "bundle 缺少 Resources/${APP_ICON_NAME}"
[[ -f "${APP_DIR}/Contents/Resources/${MENUBAR_ICON_NAME}" ]] || fail "bundle 缺少 Resources/${MENUBAR_ICON_NAME}"
step "校验图标资源"
ICON_CHECK_DIR="${BUILD_TEMP}/icon-check.iconset"
iconutil -c iconset -o "${ICON_CHECK_DIR}" "${APP_DIR}/Contents/Resources/${APP_ICON_NAME}" >/dev/null 2>&1 \
  || fail "${APP_ICON_NAME} 无法解包（图标损坏）"
ICON_REPS="$(find "${ICON_CHECK_DIR}" -type f -name '*.png' | wc -l | tr -d ' ')"
[[ "${ICON_REPS}" == "10" ]] || fail "${APP_ICON_NAME} 期望 10 个表示，实际 ${ICON_REPS}"
APP_ICON_PX="$(sips -g pixelWidth "${ICON_CHECK_DIR}/icon_512x512@2x.png" 2>/dev/null | awk '/pixelWidth/{print $2}')"
[[ "${APP_ICON_PX}" == "1024" ]] || fail "${APP_ICON_NAME} 最大表示期望 1024，实际 '${APP_ICON_PX}'"
MENUBAR_WIDTHS="$(tiffutil -info "${APP_DIR}/Contents/Resources/${MENUBAR_ICON_NAME}" 2>/dev/null \
  | sed -n 's/.*Image Width: \([0-9][0-9]*\).*/\1/p' | tr '\n' ' ')"
[[ "${MENUBAR_WIDTHS}" == "16 32 " ]] \
  || fail "${MENUBAR_ICON_NAME} 期望 16/32 两个表示，实际 '${MENUBAR_WIDTHS}'"
MENUBAR_ALPHA="$(sips -g hasAlpha "${APP_DIR}/Contents/Resources/${MENUBAR_ICON_NAME}" 2>/dev/null | awk '/hasAlpha/{print $2}')"
[[ "${MENUBAR_ALPHA}" == "yes" ]] || fail "${MENUBAR_ICON_NAME} 必须保留透明背景（模板图）"
echo "    ${APP_ICON_NAME}: ${ICON_REPS} 个表示，最大 ${APP_ICON_PX}px"
echo "    ${MENUBAR_ICON_NAME}: ${MENUBAR_WIDTHS}(透明背景模板图)"

# plist 必须是合法 XML plist，且关键 IMK 键在场。
plutil -lint "${APP_DIR}/Contents/Info.plist" >/dev/null \
  || fail "Info.plist 不是合法 plist: ${APP_DIR}/Contents/Info.plist"
for key in CFBundleExecutable CFBundleIdentifier CFBundlePackageType \
           InputMethodConnectionName InputMethodServerControllerClass NSPrincipalClass; do
  value="$(/usr/libexec/PlistBuddy -c "Print :${key}" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || true)"
  [[ -n "${value}" ]] || fail "Info.plist 缺少必需键: ${key}"
done
# 连接名必须与运行时 InputMethodServer 的期望一致（防回归：脚本与源码漂移）。
plist_conn="$(/usr/libexec/PlistBuddy -c "Print :InputMethodConnectionName" "${APP_DIR}/Contents/Info.plist")"
[[ "${plist_conn}" == "${CONNECTION_NAME}" ]] \
  || fail "InputMethodConnectionName 期望 '${CONNECTION_NAME}'，实际 '${plist_conn}'"
# CFBundleExecutable 必须与实际拷入的可执行文件名一致。
plist_exe="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "${APP_DIR}/Contents/Info.plist")"
[[ "${plist_exe}" == "${EXECUTABLE_NAME}" ]] \
  || fail "CFBundleExecutable 期望 '${EXECUTABLE_NAME}'，实际 '${plist_exe}'"

# TIS 登记契约键不得漂移（缺任一项 TIS 可能不把 bundle 当作输入源）。
# 证据/背景见 .superpowers/sdd/2026-10-06-macos-track-a-host-implementation/task-5-report.md §9。
for key in TISInputSourceID TISIntendedLanguage InputMethodType tsInputMethodCharacterRepertoireKey; do
  value="$(/usr/libexec/PlistBuddy -c "Print :${key}" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || true)"
  [[ -n "${value}" ]] || fail "Info.plist 缺少 TIS 登记契约键: ${key}"
done
plist_lang="$(/usr/libexec/PlistBuddy -c "Print :TISIntendedLanguage" "${APP_DIR}/Contents/Info.plist")"
[[ "${plist_lang}" == "zh-Hans" ]] \
  || fail "TISIntendedLanguage 期望 'zh-Hans'，实际 '${plist_lang}'"
plist_type="$(/usr/libexec/PlistBuddy -c "Print :InputMethodType" "${APP_DIR}/Contents/Info.plist")"
[[ "${plist_type}" == "Keyboard" ]] \
  || fail "InputMethodType 期望 'Keyboard'，实际 '${plist_type}'"
plist_repertoire="$(/usr/libexec/PlistBuddy -c "Print :tsInputMethodCharacterRepertoireKey" "${APP_DIR}/Contents/Info.plist")"
[[ "${plist_repertoire}" == *Hans* && "${plist_repertoire}" == *Latn* ]] \
  || fail "tsInputMethodCharacterRepertoireKey 期望含 Hans + Latn，实际 '${plist_repertoire}'"

# 图标键契约：脚本常量、Info.plist、Resources 里的文件名三方必须一致（防漂移）。
# tsInputMethodIconFileKey = TIS 输入法菜单栏图标（SDK TextServices.h kTSInputMethodIconFileKey，
# 路径相对 Contents/Resources）；TISIconIsTemplate 让系统按菜单外观着色模板图；
# tsInputModeMenuIconFileKey 是该输入模式的菜单图标（缺省时复用顶层图标，这里显式一致）。
MODE_ID="com.lingxi.inputmethod.TrackA.Hans"
icon_key_pairs=(
  "CFBundleIconFile=${APP_ICON_NAME}"
  "tsInputMethodIconFileKey=${MENUBAR_ICON_NAME}"
  "TISIconIsTemplate=true"
  "ComponentInputModeDict:tsInputModeListKey:${MODE_ID}:tsInputModeMenuIconFileKey=${MENUBAR_ICON_NAME}"
)
for pair in "${icon_key_pairs[@]}"; do
  icon_key="${pair%%=*}"; icon_expected="${pair#*=}"
  icon_actual="$(/usr/libexec/PlistBuddy -c "Print :${icon_key}" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || true)"
  [[ "${icon_actual}" == "${icon_expected}" ]] \
    || fail "Info.plist ${icon_key} 期望 '${icon_expected}'，实际 '${icon_actual}'"
done

# 导航门禁 c)：manifest（提交树 / 生成物 / producer）。签名会改写 Mach-O 并密封 Resources，
# 所以在签名前写入，验证器按「去签名」口径核对可执行文件。
if [[ "${DO_BUILD}" -eq 1 ]]; then
  PROVENANCE="${BUILD_TEMP}/provenance.plist"
  plutil -create xml1 "${PROVENANCE}"
  provenance_field() { plutil -insert "$1" -string "$2" "${PROVENANCE}"; }
  provenance_field gateVersion "${RELEASE_GATE_VERSION}"
  provenance_field commit "$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  provenance_field tree "$(git -C "${REPO_ROOT}" rev-parse 'HEAD^{tree}')"
  provenance_field sourceFingerprint "${SOURCE_BEFORE}"
  provenance_field cargoCommand "${RELEASE_CARGO_COMMAND}"
  provenance_field cargoCwd "core"
  provenance_field rustProfile "release"
  provenance_field rustToolchain "$(rustc -vV)"
  provenance_field wrapperSha256 "$(release_sha256 "${RELEASE_WRAPPER}")"
  provenance_field guardSha256 "$(release_sha256 "${RELEASE_GUARD}")"
  provenance_field archiveSha256 "${ARCHIVE_BEFORE}"
  provenance_field headerSha256 "${HEADER_BEFORE}"
  step "生成 ${MANIFEST_RELATIVE}（尚未登记为可复用 receipt）"
  bash "${VERIFIER}" --emit-manifest --bundle "${APP_DIR}" --manifest "${APP_DIR}/${MANIFEST_RELATIVE}" \
    --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" \
    --configuration "${CONFIGURATION}" --provenance "${PROVENANCE}" \
    || fail "生成 navigation-build.json 失败"
else
  # 不重 emit / 不重新登记：旧 receipt 的 source/build 事实必须原样保留。
  cp "${MANIFEST_PATH}" "${APP_DIR}/${MANIFEST_RELATIVE}"
fi

# ---------------------------------------------------------------------------
# 3) ad-hoc 签名（TIS 只会加载已签名的 bundle）。
# ---------------------------------------------------------------------------
if [[ "${DO_SIGN}" -eq 1 ]]; then
  step "ad-hoc 签名"
  # 固定 4 KiB 页：与链接器签名一致，去签名后 Mach-O 头字节不变，manifest 的
  # executableUnsignedSha256 才能在签名后复核（默认 16 KiB 页会改动头部 2 字节）。
  if [[ -f "${TRANSLATION_LOCK}" ]]; then
    codesign --force --sign - --timestamp=none --pagesize 4096 "${APP_DIR}/Contents/Helpers/LingxiTranslationHelper" >/dev/null \
      || fail "翻译 helper 签名失败"
    codesign --verify --strict "${APP_DIR}/Contents/Helpers/LingxiTranslationHelper" || fail "翻译 helper 签名校验失败"
  fi
  codesign --force --sign - --timestamp=none --pagesize 4096 --entitlements "${ENTITLEMENTS_SRC}" "${APP_DIR}" >/dev/null \
    || fail "codesign 失败"
  codesign --verify --strict "${APP_DIR}" \
    || fail "签名校验失败"
  signature="$(codesign -dv "${APP_DIR}" 2>&1 | sed -n 's/^Signature=//p')"
  echo "    signature=${signature:-<unknown>}"
else
  step "跳过签名（--no-sign）"
fi

# 整体核对：manifest 与 bundle、archive、头文件、提交树逐项一致；失败即终止，不进入安装。
VERIFY_ARGS=(--bundle "${APP_DIR}" --manifest "${APP_DIR}/${MANIFEST_RELATIVE}"
             --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}")
[[ "${DO_SIGN}" -eq 1 ]] && VERIFY_ARGS+=(--require-signature)
# 安装只放行干净提交树；其余场景可由 --allow-dirty 降级为警告。
if [[ "${ALLOW_DIRTY}" -eq 1 && "${DO_INSTALL}" -eq 0 ]]; then VERIFY_ARGS+=(--allow-dirty); fi
step "核对 bundle 身份（verify-navigation-bundle.sh）"
bash "${VERIFIER}" "${VERIFY_ARGS[@]}" || fail "bundle 身份核对未通过，终止（未安装）"
[[ "$(release_source_fingerprint "${REPO_ROOT}")" == "${SOURCE_BEFORE}" ]] || fail "组装期间源码/HEAD/tree 变化"
[[ "$(release_sha256 "${RUST_STATICLIB}")" == "${ARCHIVE_BEFORE}" ]] || fail "组装期间 archive 变化"
if [[ "${DO_BUILD}" -eq 1 && -z "$(release_dirty_status "${REPO_ROOT}")" ]]; then
  # 只有本入口成功执行 Rust+Swift+bundle verify 后才登记。独立 emit 不会产生此记录。
  RECEIPTS="$(release_receipt_dir "${REPO_ROOT}")"
  mkdir -p "${RECEIPTS}"
  RECEIPT_HASH="$(release_sha256 "${APP_DIR}/${MANIFEST_RELATIVE}")"
  cp "${APP_DIR}/${MANIFEST_RELATIVE}" "${BUILD_TEMP}/registered.json"
  mv "${BUILD_TEMP}/registered.json" "${RECEIPTS}/${RECEIPT_HASH}.json"
fi

# ---------------------------------------------------------------------------
# 4) 标准 Installer 产品包与分发 DMG（只打包已验证 bundle，不执行安装）。
# ---------------------------------------------------------------------------
if [[ "${DO_PACKAGE}" -eq 1 ]]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_DIR}/Contents/Info.plist")"
  ARCH="$(lipo -archs "${APP_DIR}/Contents/MacOS/${EXECUTABLE_NAME}" | tr ' ' '-')"
  PACKAGE_TEMP="${BUILD_TEMP}/Lingxi-${VERSION}-${ARCH}.pkg"
  # 清理旧版本的独立 pkg，避免历史构建产物继续伪装成正式交付物。
  find "${DIST_DIR}" -maxdepth 1 -type f -name 'Lingxi-*.pkg' -delete
  step "生成 DMG 内部的标准 pkg"
  bash "${SCRIPT_DIR}/make-installer-pkg.sh" "${APP_DIR}" "${PACKAGE_TEMP}" \
    || fail "pkg 安装包生成失败"
  step "生成唯一分发 DMG（包含 pkg、安装说明与许可）"
  bash "${SCRIPT_DIR}/make-installer-dmg.sh" "${APP_DIR}" "${PACKAGE_TEMP}" \
    "${DIST_DIR}/Lingxi-${VERSION}-${ARCH}.dmg" || fail "分发 DMG 生成失败"
fi

# ---------------------------------------------------------------------------
# 5) 可选安装到 ~/Library/Input Methods/。
# ---------------------------------------------------------------------------
echo
echo "bundle: ${APP_DIR}"
if [[ "${DO_INSTALL}" -eq 1 ]]; then
  INSTALL_ROOT="${LINGXI_INSTALL_ROOT:-${HOME}/Library/Input Methods}"
  step "安装到 ${INSTALL_ROOT}/${BUNDLE_NAME}"
  mkdir -p "${INSTALL_ROOT}"
  TARGET="${INSTALL_ROOT}/${BUNDLE_NAME}"
  # 同根并发安装直接失败，不等待，不让两个事务互相清理/覆盖。
  if mkdir "${INSTALL_ROOT}/.${BUNDLE_NAME}.install-lock"; then
    INSTALL_LOCK="${INSTALL_ROOT}/.${BUNDLE_NAME}.install-lock"
  else
    fail "安装目录正被另一事务使用；请检查 install-lock"
  fi
  install_one_step() { echo "    install: $*"; }

  # 1) 旧路径完全不动，先完成复制和签名/身份验证。
  STAGED_DIR="$(mktemp -d "${INSTALL_ROOT}/.${BUNDLE_NAME}.staged.XXXXXX")"
  STAGED_BUNDLE="${STAGED_DIR}/${BUNDLE_NAME}"
  cp -R "${APP_DIR}" "${STAGED_BUNDLE}" || fail "staged 复制失败：旧包保持不变"
  install_one_step "staged verify（pre-swap）"
  bash "${VERIFIER}" --bundle "${STAGED_BUNDLE}" --manifest "${STAGED_BUNDLE}/${MANIFEST_RELATIVE}" \
    --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" --require-signature \
    || fail "staged 副本核对未通过：旧包保持不变"
  [[ -z "$(release_dirty_status "${REPO_ROOT}")" && "$(release_source_fingerprint "${REPO_ROOT}")" == "${SOURCE_BEFORE}" ]] \
    || fail "安装前源码/HEAD/tree 变化"

  # 2) 两次同文件系统 rename 不是单个原子 swap；中间窗口由 EXIT/INT/TERM 回滚。
  # snapshot 只在全部核对成功后清理；任何恢复失败都保留唯一旧副本。
  if [[ -e "${TARGET}" || -L "${TARGET}" ]]; then
    SNAP_DIR="$(mktemp -d "${INSTALL_ROOT}/.${BUNDLE_NAME}.snapshot.XXXXXX")"
    mv "${TARGET}" "${SNAP_DIR}/${BUNDLE_NAME}" || fail "snapshot 失败"
  fi
  INSTALL_ATTEMPTED=1
  mv "${STAGED_BUNDLE}" "${TARGET}" || fail "切换安装路径失败：将恢复旧包"
  install_one_step "installed verify（post-swap）"
  bash "${VERIFIER}" --bundle "${TARGET}" --manifest "${TARGET}/${MANIFEST_RELATIVE}" \
    --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" --require-signature \
    || fail "已安装副本核对未通过：将恢复旧包"
  INSTALL_COMMITTED=1

  echo "已安装。在「系统设置 → 键盘 → 文字输入 → 输入法」中添加「Lingxi」，"
  echo "或注销/重新登录后由 TIS 重新扫描。"
else
  echo "未安装。打开 dist 中唯一的 DMG，双击其中的 pkg 安装/升级；开发调试可使用 --app-only --install。"
fi
