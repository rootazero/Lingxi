#!/usr/bin/env bash
#
# build-input-method.sh — 构建可安装的 macOS 输入法 bundle（Track A Task 5 前置集成）。
#
# 为什么需要这个脚本（SwiftPM 契约缺口）：
#   SwiftPM **没有** `.app` 产物类型——`Package.swift` 只能声明 executable / library。
#   而 macOS 输入法（InputMethodKit / TIS）必须是一个 `CFBundlePackageType=APPL`
#   的 `.app` bundle（见 Apple IMKFR 与 rime/squirrel、vChewing 的实际 `Info.plist`）。
#   所以「SwiftPM product + shell script」里，SwiftPM 负责编译/链接，本脚本负责
#   按固定布局组装 `.app`、写入 Info.plist、ad-hoc 签名。这是当前唯一可行的确定性做法。
#
# 本脚本做的事（全部离线、可重复）：
#   1) `swift build -c <config>` 产出 `LingxiHost`（已静态链接 `core/target/release/libffi.a`）；
#   2) 按固定布局组装 `<dist>/Lingxi.app`：
#        Lingxi.app/Contents/MacOS/LingxiHost      ← 可执行文件
#        Lingxi.app/Contents/Info.plist            ← Sources/MacInputMethodApp/Info.plist（IMK 契约）
#        Lingxi.app/Contents/PkgInfo               ← "APPL????"
#        Lingxi.app/Contents/Resources/            ← 预留
#   3) `plutil -lint` 校验 plist，`codesign` 做 ad-hoc 签名（TIS 要求已签名 bundle）；
#   4) 可选 `--install` 复制到 `~/Library/Input Methods/`。
#
# 导航交付门禁（T10，全部在任何 `--install` 替换之前完成）：
#   a) libffi.a 必须含 `lingxi_track_a.h` 声明的全部 lx_* 符号（旧归档缺 lx_host_query_slice /
#      lx_host_set_view 会在此被拒绝）；
#   b) 可执行文件（含 `--no-build` 复用的）必须真的定义这些符号，不接受来源不明的二进制；
#   c) 组装后写 `Contents/Resources/navigation-build.json`（提交树 / 生成物 / producer 三类事实，
#      不含用户路径），签名后再用 `verify-navigation-bundle.sh` 整体核对；
#   d) 安装只在 dirty=false 的提交树上放行，且装完再核对一次已安装副本。
#   不使用 dlsym 兜底：符号缺失就是失败。
#
# 不修改 Rust、不新增第三方依赖、不联网。
#
# 用法：
#   Scripts/build-input-method.sh [--debug] [--dist DIR] [--install] [--no-sign] [--no-build]
#                                 [--bin-dir DIR] [--allow-dirty]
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
  --install      构建后复制到 ~/Library/Input Methods/（默认不安装）
  --no-sign      跳过 codesign（默认 ad-hoc 签名）
  --no-build     跳过 swift build，复用已有可执行文件；仍须通过符号与 manifest 核对
  --bin-dir DIR  指定可执行文件所在目录（默认取 swift build --show-bin-path；供测试隔离）
  --manifest     --no-build 时提供先前正常 build 产出的 manifest（receipt），可核对 commit / tree /
                 header / archive / binary 全部真实匹配
  --allow-dirty  允许来自 dirty 工作树的 bundle（只给警告）；--install 时不放行
  -h, --help     显示本帮助

始终以 release 归档 core/target/release/libffi.a 链接（Package.swift 内固定路径）；
若该归档缺失，脚本会明确报错并提示先跑 `cargo build -p ffi --release`。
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
INFOPLIST_SRC="${PACKAGE_DIR}/Sources/MacInputMethodApp/Info.plist"

CONFIGURATION="release"
DIST_DIR="${PACKAGE_DIR}/dist"
DO_INSTALL=0
DO_SIGN=1
DO_BUILD=1
ALLOW_DIRTY=0
BIN_DIR_OVERRIDE=""
EXECUTABLE_NAME="LingxiHost"
BUNDLE_NAME="Lingxi.app"
CONNECTION_NAME="com.lingxi.inputmethod.TrackA_Connection"
MANIFEST_PATH=""
SNAP_DIR=""
STAGED_BUNDLE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)    CONFIGURATION="debug"; shift ;;
    --dist)     DIST_DIR="$2"; shift 2 ;;
    --install)  DO_INSTALL=1; shift ;;
    --no-sign)  DO_SIGN=0; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    --bin-dir)  BIN_DIR_OVERRIDE="$2"; shift 2 ;;
    --manifest) MANIFEST_PATH="$2"; shift 2 ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

# ---------------------------------------------------------------------------
# 0) 前置检查：所有输入必须在场，否则明确失败（不静默降级）。
# ---------------------------------------------------------------------------
[[ -f "${INFOPLIST_SRC}" ]] || fail "缺少 Info.plist: ${INFOPLIST_SRC}"
[[ -f "${SEED_DICT}" ]] || fail "缺少 seed.lx: ${SEED_DICT}。请先在 core/ 运行 make seed"
[[ -f "${SEED_NOTICE}" ]] || fail "缺少 NOTICE-seed.txt: ${SEED_NOTICE}。请先在 core/ 运行 make seed"
[[ -f "${PACKAGE_DIR}/Package.swift" ]] || fail "缺少 Package.swift: ${PACKAGE_DIR}/Package.swift"
[[ -f "${RUST_STATICLIB}" ]] || fail "缺少 Rust staticlib: ${RUST_STATICLIB}
   Package.swift 以 archive 全路径链接该归档。请先构建（shell 中）:
     cargo build -p ffi --release --manifest-path ${REPO_ROOT}/core/Cargo.toml"

[[ -f "${FFI_HEADER}" ]] || fail "缺少 Rust ABI 头文件: ${FFI_HEADER}"
[[ -f "${VERIFIER}" ]] || fail "缺少验证器: ${VERIFIER}"

# 导航门禁 a)：archive 必须含头文件声明的全部符号。在编译、组装、安装之前拒绝旧归档。
step "校验 libffi.a 符号（旧归档会在此被拒绝）"
bash "${VERIFIER}" --check-archive --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" \
  || fail "libffi.a 缺少头文件声明的符号，拒绝继续（未替换任何已安装的 bundle）。请重建: cargo build -p ffi --release"

# ---------------------------------------------------------------------------
# 1) 编译（SwiftPM 负责编译/链接；Rust staticlib 由上面的前置检查保证存在）。
# ---------------------------------------------------------------------------
if [[ -n "${BIN_DIR_OVERRIDE}" ]]; then
  BIN_DIR="${BIN_DIR_OVERRIDE}"
else
  BIN_DIR="$(swift build -c "${CONFIGURATION}" --package-path "${PACKAGE_DIR}" --show-bin-path)"
fi
EXECUTABLE="${BIN_DIR}/${EXECUTABLE_NAME}"

if [[ "${DO_BUILD}" -eq 1 ]]; then
  if [[ -n "${BIN_DIR_OVERRIDE}" ]]; then
    fail "--bin-dir 只用于 --no-build（复用既有可执行文件），不能与构建同用"
  fi
  step "swift build -c ${CONFIGURATION} (${PACKAGE_DIR})"
  swift build -c "${CONFIGURATION}" --package-path "${PACKAGE_DIR}"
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
cp "${SEED_DICT}" "${APP_DIR}/Contents/Resources/seed.lx"
cp "${SEED_NOTICE}" "${APP_DIR}/Contents/Resources/NOTICE-seed.txt"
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

# 导航门禁 c)：manifest（提交树 / 生成物 / producer）。签名会改写 Mach-O 并密封 Resources，
# 所以在签名前写入，验证器按「去签名」口径核对可执行文件。
step "生成 ${MANIFEST_RELATIVE}"
bash "${VERIFIER}" --emit-manifest --bundle "${APP_DIR}" --manifest "${APP_DIR}/${MANIFEST_RELATIVE}" \
  --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}" \
  --configuration "${CONFIGURATION}" \
  || fail "生成 navigation-build.json 失败"

# ---------------------------------------------------------------------------
# 3) ad-hoc 签名（TIS 只会加载已签名的 bundle）。
# ---------------------------------------------------------------------------
if [[ "${DO_SIGN}" -eq 1 ]]; then
  step "ad-hoc 签名"
  # 固定 4 KiB 页：与链接器签名一致，去签名后 Mach-O 头字节不变，manifest 的
  # executableUnsignedSha256 才能在签名后复核（默认 16 KiB 页会改动头部 2 字节）。
  codesign --force --sign - --timestamp=none --pagesize 4096 "${APP_DIR}" >/dev/null \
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

# ---------------------------------------------------------------------------
# 4) 可选安装到 ~/Library/Input Methods/。
# ---------------------------------------------------------------------------
echo
echo "bundle: ${APP_DIR}"
if [[ "${DO_INSTALL}" -eq 1 ]]; then
  INSTALL_ROOT="${LINGXI_INSTALL_ROOT:-${HOME}/Library/Input Methods}"
  step "安装到 ${INSTALL_ROOT}/${BUNDLE_NAME}"
  mkdir -p "${INSTALL_ROOT}"
  TARGET="${INSTALL_ROOT}/${BUNDLE_NAME}"
  cleanup_install() {
    if [[ -n "${SNAP_DIR}" && -d "${SNAP_DIR}" ]]; then
      rm -rf "${SNAP_DIR}" || true
    fi
    if [[ -n "${STAGED_BUNDLE}" && -d "${STAGED_BUNDLE}" ]]; then
      rm -rf "${STAGED_BUNDLE}" || true
    fi
  }
  trap cleanup_install EXIT

  install_one_step() { echo "    install: $*"; }

  # 1) snapshot 现有副本（若存在）。SNAP_DIR 与 STAGED_BUNDLE 都建在 INSTALL_ROOT 下，
  # 这样 mv 走的是同一文件系统的 rename（原子）；bundle 改名前先把它搬走留出位置。
  if [[ -e "${TARGET}" ]]; then
    SNAP_DIR="$(mktemp -d "${INSTALL_ROOT}/.${BUNDLE_NAME}.snapshot.XXXXXX")" \
      || fail "无法创建 snapshot 目录: ${INSTALL_ROOT}/.${BUNDLE_NAME}.snapshot.*"
    mv "${TARGET}" "${SNAP_DIR}/${BUNDLE_NAME}" \
      || { rm -rf "${SNAP_DIR}"; fail "snapshot 已安装副本失败（${TARGET} 未被改动）"; }
    install_one_step "snapshot 旧副本 → ${SNAP_DIR##*/}/"
  fi

  # 2) staged copy：先复制到隐藏目录，验证通过再原子替换。
  STAGED_DIR="$(mktemp -d "${INSTALL_ROOT}/.${BUNDLE_NAME}.staged.XXXXXX")" \
    || { [[ -n "${SNAP_DIR}" ]] && mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"; fail "无法创建 staged 目录"; }
  STAGED_BUNDLE="${STAGED_DIR}/${BUNDLE_NAME}"
  install_one_step "staged cp -R → ${STAGED_DIR##*/}/"
  cp -R "${APP_DIR}" "${STAGED_BUNDLE}" \
    || { [[ -n "${SNAP_DIR}" ]] && mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"; rm -rf "${STAGED_DIR}"; fail "staged 复制失败（${APP_DIR} → ${STAGED_BUNDLE}）"; }

  # 3) pre-swap verify：在替换前先核对 staged 副本。
  install_one_step "staged verify（pre-swap）"
  STAGED_VERIFY=(--bundle "${STAGED_BUNDLE}" --manifest "${STAGED_BUNDLE}/${MANIFEST_RELATIVE}"
                 --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}")
  [[ "${DO_SIGN}" -eq 1 ]] && STAGED_VERIFY+=(--require-signature)
  if ! bash "${VERIFIER}" "${STAGED_VERIFY[@]}"; then
    [[ -n "${SNAP_DIR}" ]] && mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"
    rm -rf "${STAGED_DIR}"
    fail "staged 副本核对未通过：旧包保持不变"
  fi

  # 4) 原子替换：mv staged → 正式位置。rm -rf TARGET 不再调用，mv 本身是原子 rename。
  mv "${STAGED_BUNDLE}" "${TARGET}" \
    || { [[ -n "${SNAP_DIR}" ]] && mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"; rm -rf "${STAGED_DIR}"; fail "staged → 正式路径原子 mv 失败：旧包保持不变"; }
  STAGED_BUNDLE=""
  install_one_step "atomic swap → ${TARGET##*/}"

  # 5) post-swap verify：核对已安装副本。若失败从 snapshot 恢复旧包。
  install_one_step "installed verify（post-swap）"
  INSTALLED_VERIFY=(--bundle "${TARGET}" --manifest "${TARGET}/${MANIFEST_RELATIVE}"
                    --repo-root "${REPO_ROOT}" --archive "${RUST_STATICLIB}" --header "${FFI_HEADER}")
  [[ "${DO_SIGN}" -eq 1 ]] && INSTALLED_VERIFY+=(--require-signature)
  if ! bash "${VERIFIER}" "${INSTALLED_VERIFY[@]}"; then
    if [[ -n "${SNAP_DIR}" && -d "${SNAP_DIR}/${BUNDLE_NAME}" ]]; then
      rm -rf "${TARGET}"
      mv "${SNAP_DIR}/${BUNDLE_NAME}" "${TARGET}"
      SNAP_DIR=""
      fail "已安装副本核对未通过：已从 snapshot 恢复旧包"
    else
      fail "已安装副本核对未通过：无 snapshot 可恢复（旧包不存在），请手动检查 ${TARGET}"
    fi
  fi

  # 6) 清理 snapshot。
  if [[ -n "${SNAP_DIR}" ]]; then
    rm -rf "${SNAP_DIR}"
    SNAP_DIR=""
    install_one_step "清理 snapshot"
  fi

  echo "已安装。在「系统设置 → 键盘 → 文字输入 → 输入法」中添加「Lingxi」，"
  echo "或注销/重新登录后由 TIS 重新扫描。"
else
  echo "未安装。安装方式（任选其一）:"
  echo "  （a）bash Scripts/build-input-method.sh --install"
  echo "  （b）cp -R '${APP_DIR}' \"\$HOME/Library/Input Methods/\""
  echo "      然后注销/重新登录，并在「系统设置 → 键盘 → 文字输入 → 输入法」中添加「Lingxi」。"
fi
