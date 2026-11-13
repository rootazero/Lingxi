#!/usr/bin/env bash
#
# verify-navigation-bundle.sh — 候选导航 bundle 身份与交付门禁（T10）。
#
# 回答一个问题：这个 Lingxi.app（或这个 libffi.a）是不是由「这棵提交树 + 这份 Rust ABI 头文件」
# 产出、并且真的带着候选导航所需的 Rust 符号？所有 hash 都由本脚本现场计算，
# 不读取任何预置的「期望值」，也不写死任何工作树路径。
#
# 三类事实在 manifest 中分开记录（navigation-build.json）：
#   committedTree     提交树事实：commit / tree / dirty / ABI 头文件 hash / 必需符号
#   generated         生成物事实：libffi.a、可执行文件、seed/base/domain 及各自 NOTICE、英文/emoji 资源、Info.plist 与图标的 SHA-256
#   nonCodeArtifacts  不属于代码资源的本地报告（baseline.json、性能报告、截图）：只声明「不得入包」
#
# 用法：
#   verify-navigation-bundle.sh --bundle APP --manifest JSON [--repo-root DIR] [--archive FILE]
#                               [--header FILE] [--allow-dirty] [--require-signature]
#   verify-navigation-bundle.sh --emit-manifest --bundle APP --manifest OUT --repo-root DIR
#                               --archive FILE [--header FILE] [--configuration NAME]
#   verify-navigation-bundle.sh --check-archive --archive FILE [--header FILE | --repo-root DIR]
#   verify-navigation-bundle.sh --check-executable FILE [--header FILE | --repo-root DIR]
#   verify-navigation-bundle.sh --check-receipt --manifest FILE --repo-root DIR
#                                [--header FILE | --repo-root DIR] [--archive FILE]
#                                [--receipt-executable FILE]
#
# 退出码：0 通过；1 验证失败（代码/产物问题）；2 用法错误；3 阻塞（缺 bundle、manifest、工具或仓库，
# 属于资源门禁，不是代码失败）。
#
# 符号检查说明：Apple `nm` 读不了 Rust LLVM 22 的 bitcode 归档（Unknown attribute kind），
# 所以 archive 用 `strings` 整行精确匹配 `_符号`；可执行文件是真正的 Mach-O，用 `nm`。
set -uo pipefail

SCHEMA="lingxi.navigation-build/1"
HEADER_REL="core/crates/ffi/include/lingxi_track_a.h"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
EXECUTABLE_NAME="LingxiHost"
EMOJI_VALIDATOR="${SCRIPT_DIR}/validate-emoji-resource.py"
AUXILIARY_VALIDATOR="${DEFAULT_REPO_ROOT}/core/tools/auxiliary/verify_strokes.py"
LOCAL_CONTEXT_PREPARER="${SCRIPT_DIR}/prepare-local-context-model.py"
# 候选导航交付必需的 Rust 符号（T7-T9 导航契约锚点）；仅解析出 lx_* 是不够的，
# 旧头文件或来源不明的头文件可能在 parse 时漏过这俩，从而让旧 archive / fake archive 滑过。
required_nav_symbols=(lx_host_query_slice lx_host_set_view)

MODE="verify"
BUNDLE=""
MANIFEST=""
REPO_ROOT=""
ARCHIVE=""
HEADER=""
CONFIGURATION="unspecified"
ALLOW_DIRTY=0
REQUIRE_SIGNATURE=0
CHECK_TARGET=""
RECEIPT_EXECUTABLE=""
PROVENANCE=""
# shellcheck source=release-gates.sh
source "${SCRIPT_DIR}/release-gates.sh"

usage() {
  sed -n '2,/^set -uo pipefail/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
}

blocked() { echo "BLOCKED: $*" >&2; exit 3; }
usage_error() { echo "用法错误: $*" >&2; exit 2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle)             [[ $# -ge 2 ]] || usage_error "--bundle 需要参数"; BUNDLE="$2"; shift 2 ;;
    --manifest)           [[ $# -ge 2 ]] || usage_error "--manifest 需要参数"; MANIFEST="$2"; shift 2 ;;
    --repo-root)          [[ $# -ge 2 ]] || usage_error "--repo-root 需要参数"; REPO_ROOT="$2"; shift 2 ;;
    --archive)            [[ $# -ge 2 ]] || usage_error "--archive 需要参数"; ARCHIVE="$2"; shift 2 ;;
    --header)             [[ $# -ge 2 ]] || usage_error "--header 需要参数"; HEADER="$2"; shift 2 ;;
    --configuration)      [[ $# -ge 2 ]] || usage_error "--configuration 需要参数"; CONFIGURATION="$2"; shift 2 ;;
    --provenance)         [[ $# -ge 2 ]] || usage_error "--provenance 需要参数"; PROVENANCE="$2"; shift 2 ;;
    --emit-manifest)      MODE="emit"; shift ;;
    --check-archive)      MODE="check-archive"; shift ;;
    --check-executable)   MODE="check-executable"; [[ $# -ge 2 ]] || usage_error "--check-executable 需要文件"; CHECK_TARGET="$2"; shift 2 ;;
    --check-receipt)      MODE="check-receipt"; shift ;;
    --receipt-executable) [[ $# -ge 2 ]] || usage_error "--receipt-executable 需要参数"; RECEIPT_EXECUTABLE="$2"; shift 2 ;;
    --allow-dirty)        ALLOW_DIRTY=1; shift ;;
    --require-signature)  REQUIRE_SIGNATURE=1; shift ;;
    -h|--help)            usage; exit 0 ;;
    *) usage_error "未知参数: $1" ;;
  esac
done

for tool in plutil nm lipo shasum strings git codesign; do
  command -v "${tool}" >/dev/null 2>&1 || blocked "缺少必需工具: ${tool}"
done
command -v python3 >/dev/null 2>&1 || blocked "缺少必需工具: python3"
[[ -f "${EMOJI_VALIDATOR}" ]] || blocked "缺少 emoji 资源验证器: ${EMOJI_VALIDATOR}"

[[ -n "${REPO_ROOT}" ]] || REPO_ROOT="${DEFAULT_REPO_ROOT}"
[[ -n "${HEADER}" ]] || HEADER="${REPO_ROOT}/${HEADER_REL}"
[[ -n "${ARCHIVE}" ]] || ARCHIVE="${REPO_ROOT}/core/target/release/libffi.a"

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# 可执行文件 hash 取「去掉签名后」的字节：codesign 会改写 Mach-O，
# 而 manifest 位于被签名密封的 Resources 里，只能在签名前写，所以两端都用同一个去签名口径。
unsigned_sha256_of() {
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/lingxi-unsigned.XXXXXX")" || return 1
  cp "$1" "${tmp}"
  codesign --remove-signature "${tmp}" >/dev/null 2>&1 || true
  sha256_of "${tmp}"
  rm -f "${tmp}"
}

# 头文件声明的全部 lx_* 导出函数名（唯一 ABI 契约），一行一个。
header_symbols() {
  sed -nE 's/^[A-Za-z_][A-Za-z0-9_ *]*[ *](lx_[a-z0-9_]+)\(.*/\1/p' "$1" | sort -u
}

# archive 含该符号？Rust LLVM bitcode 归档里符号表字符串之间没有分隔符（会粘成一长串），
# 但每个导出符号在 Mach-O 符号表中以独占一行的 `_符号` 出现，所以必须整行精确匹配；
# 子串或边界匹配会在真实归档上全部漏判，也会被 panic 文案等无关字符串误判。
archive_has_symbol() {
  # 不用 grep -q：它提前退出会让 strings 收到 SIGPIPE，在 pipefail 下把「找到了」误判成失败。
  strings -a "$1" | grep -Fx "_$2" >/dev/null
}

# 可执行文件定义了该符号？（真实 Mach-O，nm）
executable_has_symbol() {
  nm -U "$1" 2>/dev/null | awk '{print $NF}' | grep -Fx "_$2" >/dev/null
}

FAILS=()
WARNS=()
fail_check() { FAILS+=("$*"); }
warn_check() { WARNS+=("$*"); }

finish() {
  local item
  for item in "${WARNS[@]+"${WARNS[@]}"}"; do echo "WARN: ${item}" >&2; done
  if [[ ${#FAILS[@]} -gt 0 ]]; then
    for item in "${FAILS[@]}"; do echo "FAIL: ${item}" >&2; done
    echo "FAIL: ${#FAILS[@]} 项检查未通过" >&2
    exit 1
  fi
  echo "PASS: $1"
  exit 0
}

require_header() {
  [[ -f "${HEADER}" ]] || blocked "缺少 Rust ABI 头文件: ${HEADER}"
  [[ -s "${HEADER}" ]] || blocked "Rust ABI 头文件为空: ${HEADER}"
  local symbols
  symbols="$(header_symbols "${HEADER}")"
  [[ -n "${symbols}" ]] || blocked "Rust ABI 头文件 ${HEADER} 没有解析出任何 lx_* 符号；不是有效 ABI 头"
  local required
  local missing_symbols=()
  for required in "${required_nav_symbols[@]}"; do
    grep -Fxq "${required}" <<<"${symbols}" || missing_symbols+=("${required}")
  done
  if [[ ${#missing_symbols[@]} -gt 0 ]]; then
    blocked "Rust ABI 头文件 ${HEADER} 缺少导航必需符号 ${missing_symbols[*]}；拒绝作为 ABI 来源"
  fi
}

# ar 归档结构校验：必须真的是 ar 归档，不是含相同字符串的文本文件。
assert_ar_archive() {
  local file="$1" label="$2" magic
  magic="$(file -b "${file}")"
  [[ "${magic}" == *"current ar archive"* ]] \
    || fail_check "${label} 不是 ar 归档（file 报 '${magic}'）；拒绝使用"
}

# Mach-O 镜像结构校验：必须真的是 Mach-O，不是含相同字符串的文本文件。
assert_macho_executable() {
  local file="$1" label="$2" magic
  magic="$(file -b "${file}")"
  [[ "${magic}" == *"Mach-O"* ]] \
    || fail_check "${label} 不是 Mach-O 镜像（file 报 '${magic}'）；拒绝使用"
}

# 从 manifest 取字段，缺则返回空（不当作 fatal；调用方根据语义判断）。
jget() { plutil -extract "$1" raw -o - "${MANIFEST}" 2>/dev/null || true; }

# 验证 manifest 的 receipt：commit/tree/header/archive/binary 真实匹配当前仓库与产物。
# 不接受 mtime 或现场重 emit 的 manifest：必须来自先前正常 build 产出。
check_receipt() {
  local receipt_exe="${1:-}"
  [[ -f "${MANIFEST}" ]] || fail_check "--check-receipt: manifest 不存在: ${MANIFEST}"
  [[ -d "${REPO_ROOT}" ]] || fail_check "--check-receipt: repo-root 不存在: ${REPO_ROOT}"
  git -C "${REPO_ROOT}" rev-parse --git-dir >/dev/null 2>&1 \
    || fail_check "--check-receipt: ${REPO_ROOT} 不是 git 仓库"
  local m_commit m_tree m_dirty m_header m_archive m_exe actual_header actual_tree actual_archive actual_exe committed_header
  m_commit="$(jget committedTree.commit || true)"
  m_tree="$(jget committedTree.tree || true)"
  m_dirty="$(jget committedTree.dirty || true)"
  m_header="$(jget committedTree.ffiHeaderSha256 || true)"
  [[ -n "${m_commit}" ]] || fail_check "manifest 缺少 committedTree.commit"
  [[ -n "${m_tree}" ]] || fail_check "manifest 缺少 committedTree.tree"
  [[ -n "${m_header}" ]] || fail_check "manifest 缺少 committedTree.ffiHeaderSha256"
  actual_header="$(sha256_of "${HEADER}")"
  [[ "${m_header}" == "${actual_header}" ]] || fail_check "header sha256 不一致: manifest '${m_header}'，实际 ${actual_header}"
  if ! git -C "${REPO_ROOT}" cat-file -e "${m_commit}^{commit}" 2>/dev/null; then
    fail_check "manifest commit '${m_commit}' 不在仓库中"
  else
    actual_tree="$(git -C "${REPO_ROOT}" rev-parse "${m_commit}^{tree}")"
    [[ "${m_tree}" == "${actual_tree}" ]] || fail_check "tree 不一致: manifest '${m_tree}'，commit ${m_commit} 的 tree 是 ${actual_tree}"
    committed_header="$(git -C "${REPO_ROOT}" show "${m_commit}:${HEADER_REL}" 2>/dev/null | shasum -a 256 | awk '{print $1}')"
    [[ "${committed_header}" == "${m_header}" ]] \
      || fail_check "header sha256 与 commit ${m_commit} 里提交的头文件不一致: 提交 ${committed_header}，manifest ${m_header}"
  fi
  [[ "${m_commit}" == "$(git -C "${REPO_ROOT}" rev-parse HEAD)" ]] || fail_check "receipt commit 不是当前 HEAD"
  [[ "${m_tree}" == "$(git -C "${REPO_ROOT}" rev-parse 'HEAD^{tree}')" ]] || fail_check "receipt tree 不是当前 tree"
  [[ "${m_dirty}" == "false" ]] || fail_check "receipt 必须来自 clean 工作树"
  [[ -z "$(release_dirty_status "${REPO_ROOT}")" ]] || fail_check "当前工作树 dirty，禁止复用 receipt"
  [[ -f "${ARCHIVE}" ]] || fail_check "receipt archive 不存在: ${ARCHIVE}"
  [[ -n "${receipt_exe}" ]] || fail_check "receipt 必须指定 --receipt-executable"
  [[ "$(jget provenance.gateVersion)" == "${RELEASE_GATE_VERSION}" ]] || fail_check "receipt 不是 release provenance gate 产物"
  check_provenance
  local registered
  registered="$(release_receipt_dir "${REPO_ROOT}")/$(sha256_of "${MANIFEST}").json"
  [[ -f "${registered}" ]] && cmp -s "${MANIFEST}" "${registered}" \
    || fail_check "receipt 未由本工作树 guarded build 登记；拒绝现场 emit/改写"
  if [[ -n "${ARCHIVE}" && -f "${ARCHIVE}" ]]; then
    m_archive="$(jget generated.ffiArchiveSha256 || true)"
    [[ -n "${m_archive}" ]] || fail_check "manifest 缺少 generated.ffiArchiveSha256"
    actual_archive="$(sha256_of "${ARCHIVE}")"
    [[ "${m_archive}" == "${actual_archive}" ]] \
      || fail_check "archive sha256 与 manifest 不一致: manifest '${m_archive}'，实际 ${actual_archive}"
    assert_ar_archive "${ARCHIVE}" "libffi.a"
  fi
  local m_emoji_search actual_emoji_search
  if [[ -f "${REPO_ROOT}/apple/macos/Runtime/llama-runtime.lock.json" ]]; then
    [[ "$(jget generated.translationRuntimeSha256)" == "$(sha256_of "${REPO_ROOT}/apple/macos/Runtime/llama-runtime.lock.json")" ]] \
      || fail_check "翻译运行时 pin 与 receipt 不一致"
    local helper="${REPO_ROOT}/apple/macos/TranslationHelper/.build/release/LingxiTranslationHelper"
    [[ -x "${helper}" ]] || fail_check "缺少 receipt 对应的翻译 helper"
    [[ "$(jget generated.translationHelperUnsignedSha256)" == "$(unsigned_sha256_of "${helper}")" ]] \
      || fail_check "翻译 helper 与 receipt 不一致"
  fi
  m_emoji_search="$(jget generated.emojiSearchSha256 || true)"
  [[ -n "${m_emoji_search}" ]] || fail_check "manifest 缺少 generated.emojiSearchSha256"
  [[ -f "${REPO_ROOT}/core/data/out/emoji-search.tsv" ]] || fail_check "receipt emoji-search.tsv 不存在"
  actual_emoji_search="$(sha256_of "${REPO_ROOT}/core/data/out/emoji-search.tsv")"
  [[ "${m_emoji_search}" == "${actual_emoji_search}" ]] \
    || fail_check "emoji-search sha256 与 receipt 不一致"
  local m_emoji m_emoji_notice actual_emoji actual_emoji_notice
  m_emoji="$(jget generated.emojiAnnotationsSha256 || true)"
  m_emoji_notice="$(jget generated.emojiNoticeSha256 || true)"
  [[ -n "${m_emoji}" ]] || fail_check "manifest 缺少 generated.emojiAnnotationsSha256"
  [[ -n "${m_emoji_notice}" ]] || fail_check "manifest 缺少 generated.emojiNoticeSha256"
  [[ -f "${REPO_ROOT}/core/data/out/emoji-annotations.tsv" ]] || fail_check "receipt emoji-annotations.tsv 不存在"
  [[ -f "${REPO_ROOT}/core/data/out/NOTICE-emoji.txt" ]] || fail_check "receipt NOTICE-emoji.txt 不存在"
  actual_emoji="$(sha256_of "${REPO_ROOT}/core/data/out/emoji-annotations.tsv")"
  actual_emoji_notice="$(sha256_of "${REPO_ROOT}/core/data/out/NOTICE-emoji.txt")"
  [[ "${m_emoji}" == "${actual_emoji}" ]] \
    || fail_check "emoji-annotations sha256 与 receipt 不一致: manifest ${m_emoji}，实际 ${actual_emoji}"
  [[ "${m_emoji_notice}" == "${actual_emoji_notice}" ]] \
    || fail_check "NOTICE-emoji sha256 与 receipt 不一致: manifest ${m_emoji_notice}，实际 ${actual_emoji_notice}"
  if [[ -n "${receipt_exe}" ]]; then
    [[ -f "${receipt_exe}" ]] || fail_check "--receipt-executable 不存在: ${receipt_exe}"
    assert_macho_executable "${receipt_exe}" "receipt executable"
    m_exe="$(jget generated.executableUnsignedSha256 || true)"
    [[ -n "${m_exe}" ]] || fail_check "manifest 缺少 generated.executableUnsignedSha256"
    actual_exe="$(unsigned_sha256_of "${receipt_exe}")"
    [[ "${m_exe}" == "${actual_exe}" ]] \
      || fail_check "executable sha256 与 manifest 不一致: manifest '${m_exe}'，实际 ${actual_exe}"
  fi
}

# provenance 的产生与登记分离：emit 可供夹具/审计使用，但不能颁发 release receipt。
check_provenance() {
  [[ "$(jget provenance.gateVersion)" == "${RELEASE_GATE_VERSION}" ]] || fail_check "provenance gateVersion 不匹配"
  [[ "$(jget provenance.commit)" == "$(git -C "${REPO_ROOT}" rev-parse HEAD)" ]] || fail_check "provenance HEAD 不匹配"
  [[ "$(jget provenance.tree)" == "$(git -C "${REPO_ROOT}" rev-parse 'HEAD^{tree}')" ]] || fail_check "provenance tree 不匹配"
  [[ "$(jget provenance.sourceFingerprint)" == "$(release_source_fingerprint "${REPO_ROOT}")" ]] || fail_check "provenance 源码指纹不匹配"
  [[ "$(jget provenance.cargoCommand)" == "${RELEASE_CARGO_COMMAND}" ]] || fail_check "provenance Cargo command 不匹配"
  [[ "$(jget provenance.rustProfile)" == release && -n "$(jget provenance.rustToolchain)" ]] || fail_check "provenance 缺少 release profile/toolchain"
  [[ "$(jget provenance.archiveSha256)" == "$(jget generated.ffiArchiveSha256)" ]] || fail_check "provenance archive hash 不匹配"
  [[ "$(jget provenance.headerSha256)" == "$(jget committedTree.ffiHeaderSha256)" ]] || fail_check "provenance header hash 不匹配"
}

# 检查 archive 含全部头文件符号；缺失的逐个点名。
check_archive_symbols() {
  local symbol
  [[ -f "${ARCHIVE}" ]] || blocked "缺少 libffi.a: ${ARCHIVE}（先 cargo build -p ffi --release）"
  assert_ar_archive "${ARCHIVE}" "libffi.a"
  while IFS= read -r symbol; do
    archive_has_symbol "${ARCHIVE}" "${symbol}" || fail_check "archive 缺少头文件声明的符号 ${symbol}（旧归档？请重建 libffi.a）"
  done < <(header_symbols "${HEADER}")
}

check_executable_symbols() {
  local file="$1" symbol
  [[ -f "${file}" ]] || blocked "缺少可执行文件: ${file}"
  assert_macho_executable "${file}" "executable"
  while IFS= read -r symbol; do
    executable_has_symbol "${file}" "${symbol}" || fail_check "executable 缺少 Rust 符号 ${symbol}（未链接新版 libffi.a）"
  done < <(header_symbols "${HEADER}")
}

if [[ "${MODE}" == "check-archive" ]]; then
  require_header
  check_archive_symbols
  finish "archive 含头文件声明的全部符号"
fi

if [[ "${MODE}" == "check-executable" ]]; then
  require_header
  check_executable_symbols "${CHECK_TARGET}"
  finish "executable 含头文件声明的全部符号"
fi

if [[ "${MODE}" == "check-receipt" ]]; then
  require_header
  check_receipt "${RECEIPT_EXECUTABLE}"
  finish "manifest receipt 与当前仓库 / header / archive / executable 一致"
fi

[[ -n "${BUNDLE}" ]] || usage_error "缺少 --bundle"
[[ -n "${MANIFEST}" ]] || usage_error "缺少 --manifest"

# ---------------------------------------------------------------------------
# 生成 manifest：现场计算 hash，来源均为磁盘上的真实文件。
# ---------------------------------------------------------------------------
if [[ "${MODE}" == "emit" ]]; then
  [[ -d "${BUNDLE}" ]] || blocked "缺少 bundle: ${BUNDLE}"
  require_header
  [[ -f "${ARCHIVE}" ]] || blocked "缺少 libffi.a: ${ARCHIVE}"
  git -C "${REPO_ROOT}" rev-parse --git-dir >/dev/null 2>&1 || blocked "${REPO_ROOT} 不是 git 仓库，无法记录提交树身份"
  contents="${BUNDLE}/Contents"
  exe="${contents}/MacOS/${EXECUTABLE_NAME}"
  res="${contents}/Resources"
  for file in "${exe}" "${res}/seed.lx" "${res}/NOTICE-seed.txt" "${res}/english-words.tsv" "${res}/emoji-annotations.tsv" "${res}/emoji-search.tsv" "${res}/NOTICE-emoji.txt" "${res}/levels-en.tsv" "${res}/NOTICE-levels-en.txt" "${res}/AppIcon.icns" "${res}/MenuBarIcon.tiff" "${contents}/Info.plist"; do
    [[ -f "${file}" ]] || blocked "bundle 缺少文件: ${file#"${BUNDLE}"/}"
  done
  if [[ -f "${REPO_ROOT}/apple/macos/Runtime/llama-runtime.lock.json" ]]; then
    [[ -x "${contents}/Helpers/LingxiTranslationHelper" ]] || blocked "bundle 缺少翻译 helper"
    for runtime_file in llama-runtime.lock.json LICENSE-llama.txt; do
      [[ -s "${res}/TranslationRuntime/${runtime_file}" ]] || blocked "bundle 缺少翻译运行时文件: ${runtime_file}"
      cmp -s "${REPO_ROOT}/apple/macos/Runtime/${runtime_file}" "${res}/TranslationRuntime/${runtime_file}" \
        || blocked "翻译运行时文件与源码不匹配: ${runtime_file}"
    done
    assert_macho_executable "${contents}/Helpers/LingxiTranslationHelper" "翻译 helper"
  fi
  [[ -s "${res}/emoji-search.tsv" ]] || blocked "emoji-search.tsv is empty"
  python3 "${EMOJI_VALIDATOR}" --search --repo-root "${REPO_ROOT}" --resource "${res}/emoji-search.tsv" \
    || blocked "emoji-search.tsv 未通过运行时语义验证"
  [[ -s "${res}/emoji-annotations.tsv" ]] || blocked "emoji-annotations.tsv 为空"
  [[ "$(head -n 1 "${res}/emoji-annotations.tsv")" == "# lingxi-emoji-resource-v1 word emoji" ]] \
    || blocked "emoji-annotations.tsv 版本无效"
  [[ -s "${res}/NOTICE-emoji.txt" ]] || blocked "NOTICE-emoji.txt 为空"
  grep -qi 'UNICODE LICENSE V3' "${res}/NOTICE-emoji.txt" \
    || blocked "NOTICE-emoji.txt 缺少 Unicode License v3 署名"
  python3 "${EMOJI_VALIDATOR}" --repo-root "${REPO_ROOT}" --resource "${res}/emoji-annotations.tsv" \
    || blocked "emoji-annotations.tsv 未通过运行时语义验证"
  python3 "${AUXILIARY_VALIDATOR}" --directory "${res}" \
    || blocked "辅助码资源校验失败"
  python3 -I "${LOCAL_CONTEXT_PREPARER}" --verify-bundle-resources "${res}/LocalContextModel" \
    || blocked "LocalContextModel 固定资源或 ORT 许可校验失败"
  commit="$(git -C "${REPO_ROOT}" rev-parse HEAD)" || blocked "无法读取 HEAD"
  tree="$(git -C "${REPO_ROOT}" rev-parse 'HEAD^{tree}')" || blocked "无法读取 HEAD tree"
  dirty=false
  if [[ -n "$(release_dirty_status "${REPO_ROOT}")" ]]; then
    dirty=true
  fi
  mkdir -p "$(dirname "${MANIFEST}")"
  # plutil 不能原地改 JSON：先在临时 XML plist 里逐项插入，最后转换为 JSON 落盘。
  final_manifest="${MANIFEST}"
  MANIFEST="$(mktemp "${TMPDIR:-/tmp}/lingxi-manifest.XXXXXX")" || blocked "无法创建临时 manifest"
  trap 'rm -f "${MANIFEST}"' EXIT
  plutil -create xml1 "${MANIFEST}" || blocked "无法创建临时 manifest"
  put_string() { plutil -insert "$1" -string "$2" "${MANIFEST}"; }
  put_dict() { plutil -insert "$1" -dictionary "${MANIFEST}"; }
  put_string schema "${SCHEMA}"

  put_dict committedTree
  put_string committedTree.commit "${commit}"
  put_string committedTree.tree "${tree}"
  plutil -insert committedTree.dirty -bool "${dirty}" "${MANIFEST}"
  put_string committedTree.ffiHeaderPath "${HEADER_REL}"
  put_string committedTree.ffiHeaderSha256 "$(sha256_of "${HEADER}")"
  plutil -insert committedTree.requiredSymbols -array "${MANIFEST}"
  while IFS= read -r symbol; do
    plutil -insert committedTree.requiredSymbols -string "${symbol}" -append "${MANIFEST}"
  done < <(header_symbols "${HEADER}")

  put_dict generated
  put_string generated.configuration "${CONFIGURATION}"
  if [[ -x "${contents}/Helpers/LingxiTranslationHelper" ]]; then
    put_string generated.translationHelperUnsignedSha256 "$(unsigned_sha256_of "${contents}/Helpers/LingxiTranslationHelper")"
    put_string generated.translationRuntimeSha256 "$(sha256_of "${res}/TranslationRuntime/llama-runtime.lock.json")"
    put_string generated.translationLicenseSha256 "$(sha256_of "${res}/TranslationRuntime/LICENSE-llama.txt")"
  fi
  put_string generated.ffiArchiveSha256 "$(sha256_of "${ARCHIVE}")"
  put_string generated.executableBuiltSha256 "$(sha256_of "${exe}")"
  put_string generated.executableUnsignedSha256 "$(unsigned_sha256_of "${exe}")"
  put_string generated.executableArchs "$(lipo -archs "${exe}" 2>/dev/null | tr ' ' ',')"
  put_string generated.seedSha256 "$(sha256_of "${res}/seed.lx")"
  put_string generated.noticeSha256 "$(sha256_of "${res}/NOTICE-seed.txt")"
  [[ ! -f "${res}/base.lx" ]] || put_string generated.baseSha256 "$(sha256_of "${res}/base.lx")"
  [[ ! -f "${res}/domain.lx" ]] || put_string generated.domainSha256 "$(sha256_of "${res}/domain.lx")"
  [[ ! -f "${res}/NOTICE-base.txt" ]] || put_string generated.baseNoticeSha256 "$(sha256_of "${res}/NOTICE-base.txt")"
  [[ ! -f "${res}/NOTICE-domain.txt" ]] || put_string generated.domainNoticeSha256 "$(sha256_of "${res}/NOTICE-domain.txt")"
  put_string generated.englishWordsSha256 "$(sha256_of "${res}/english-words.tsv")"
  put_string generated.emojiSearchSha256 "$(sha256_of "${res}/emoji-search.tsv")"
  put_string generated.emojiAnnotationsSha256 "$(sha256_of "${res}/emoji-annotations.tsv")"
  put_string generated.emojiNoticeSha256 "$(sha256_of "${res}/NOTICE-emoji.txt")"
  put_string generated.auxiliaryTableSha256 "$(sha256_of "${res}/aux-strokes.tsv")"
  put_string generated.auxiliaryManifestSha256 "$(sha256_of "${res}/aux-strokes-manifest.json")"
  put_string generated.auxiliaryNoticeSha256 "$(sha256_of "${res}/NOTICE-auxiliary.txt")"
  put_string generated.auxiliaryLicenseSha256 "$(sha256_of "${res}/LICENSE-OFL-1.1.txt")"
  put_string generated.levelsSha256 "$(sha256_of "${res}/levels-en.tsv")"
  put_string generated.levelsNoticeSha256 "$(sha256_of "${res}/NOTICE-levels-en.txt")"
  put_string generated.ortLicenseSha256 "$(sha256_of "${res}/LocalContextModel/LICENSE-ORT-MIT.txt")"
  put_string generated.ortThirdPartyNoticesSha256 "$(sha256_of "${res}/LocalContextModel/ORT-ThirdPartyNotices.txt")"
  [[ ! -f "${res}/LocalContextModel/manifest.json" ]] || put_string generated.localContextManifestSha256 "$(sha256_of "${res}/LocalContextModel/manifest.json")"
  put_string generated.infoPlistSha256 "$(sha256_of "${contents}/Info.plist")"
  put_string generated.appIconSha256 "$(sha256_of "${res}/AppIcon.icns")"
  put_string generated.menuBarIconSha256 "$(sha256_of "${res}/MenuBarIcon.tiff")"
  if [[ -n "${PROVENANCE}" ]]; then
    [[ -f "${PROVENANCE}" ]] || blocked "缺少 provenance 文件"
    plutil -insert provenance -xml "$(plutil -convert xml1 -o - "${PROVENANCE}")" "${MANIFEST}" || blocked "无法写入 provenance"
  fi

  put_dict producer
  put_string producer.script "apple/macos/Scripts/build-input-method.sh"
  put_string producer.swift "$(swift --version 2>/dev/null | head -n 1 || true)"
  put_string producer.rustc "$(rustc --version 2>/dev/null | head -n 1 || echo unavailable)"
  put_string producer.clang "$(clang --version 2>/dev/null | head -n 1 || echo unavailable)"
  put_string producer.macOS "$(sw_vers -productVersion 2>/dev/null || echo unknown)"
  put_string producer.macOSBuild "$(sw_vers -buildVersion 2>/dev/null || echo unknown)"
  put_string producer.hostArch "$(uname -m)"
  put_string producer.symbolCheck "archive: strings(_symbol); executable: nm -U"

  put_dict nonCodeArtifacts
  put_string nonCodeArtifacts.note "baseline.json、after.json、性能报告与截图是测量记录，不是代码资源；本地报告放在被忽略的 .local/，不得进入 bundle。"
  plutil -insert nonCodeArtifacts.excludedFromBundle -array "${MANIFEST}"
  for name in baseline.json after.json rust.json swift.json audit.json time.txt '*.png' '.local/**'; do
    plutil -insert nonCodeArtifacts.excludedFromBundle -string "${name}" -append "${MANIFEST}"
  done
  rm -f "${final_manifest}"
  plutil -convert json -r -o "${final_manifest}" "${MANIFEST}" || blocked "无法写出 ${final_manifest}"
  echo "manifest: ${final_manifest##*/}"
  exit 0
fi

# ---------------------------------------------------------------------------
# 验证。
# ---------------------------------------------------------------------------
[[ -d "${BUNDLE}" ]] || blocked "缺少 bundle: ${BUNDLE}"
[[ -f "${MANIFEST}" ]] || blocked "缺少 manifest: ${MANIFEST}"
require_header

schema="$(jget schema || true)"
[[ "${schema}" == "${SCHEMA}" ]] || { fail_check "manifest schema 期望 '${SCHEMA}'，实际 '${schema}'"; finish "unreachable"; }

contents="${BUNDLE}/Contents"
exe="${contents}/MacOS/${EXECUTABLE_NAME}"
res="${contents}/Resources"

# A fresh manifest must not legitimize missing or mistyped TCC usage descriptions.
if ! voice_metadata_error="$(python3 "${SCRIPT_DIR}/verify-voice-metadata.py" usage "${contents}/Info.plist" 2>&1)"; then
  fail_check "${voice_metadata_error}"
fi

# 1) 布局与非代码资源。
for rel in "MacOS/${EXECUTABLE_NAME}" "Info.plist" "PkgInfo" "Resources/seed.lx" "Resources/NOTICE-seed.txt" \
           "Resources/english-words.tsv" "Resources/emoji-annotations.tsv" "Resources/emoji-search.tsv" "Resources/NOTICE-emoji.txt" "Resources/levels-en.tsv" "Resources/NOTICE-levels-en.txt" "Resources/AppIcon.icns" "Resources/MenuBarIcon.tiff"; do
  [[ -f "${contents}/${rel}" ]] || fail_check "bundle 缺少 Contents/${rel}"
done
[[ -f "${res}/levels-en.tsv" ]] || fail_check "bundle 缺少 Contents/Resources/levels-en.tsv"
[[ -f "${res}/NOTICE-levels-en.txt" ]] || fail_check "bundle 缺少 Contents/Resources/NOTICE-levels-en.txt"
if [[ -d "${res}" ]]; then
  while IFS= read -r file; do
    case "${file#"${res}"/}" in
      seed.lx|base.lx|domain.lx|NOTICE-seed.txt|NOTICE-base.txt|NOTICE-domain.txt|english-words.tsv|emoji-annotations.tsv|emoji-search.tsv|NOTICE-emoji.txt|levels-en.tsv|NOTICE-levels-en.txt|navigation-build.json|AppIcon.icns|MenuBarIcon.tiff) ;;
      aux-strokes.tsv|aux-strokes-manifest.json|NOTICE-auxiliary.txt|LICENSE-OFL-1.1.txt) ;;
      TranslationRuntime/llama-runtime.lock.json|TranslationRuntime/LICENSE-llama.txt) ;;
      zh-Hans.lproj/InfoPlist.strings|en.lproj/InfoPlist.strings) ;;
      LocalContextModel/lm_step.ort|LocalContextModel/model.json|LocalContextModel/vocab.json|LocalContextModel/manifest.json|LocalContextModel/NOTICE|LocalContextModel/LICENSE-Apache-2.0.txt|LocalContextModel/LICENSE-ORT-MIT.txt|LocalContextModel/ORT-ThirdPartyNotices.txt) ;;
      *) fail_check "Resources 里有不在白名单内的文件 ${file#"${res}"/}（baseline.json / 性能报告 / 截图不是代码资源，不得入包）" ;;
    esac
  done < <(find "${res}" -type f | sort)
fi

python3 "${AUXILIARY_VALIDATOR}" --directory "${res}" \
  || fail_check "辅助码资源校验失败"

# Independently pinned notices are mandatory; any model-bearing directory must be complete.
python3 -I "${LOCAL_CONTEXT_PREPARER}" --verify-bundle-resources "${res}/LocalContextModel" \
  || fail_check "LocalContextModel 固定资源或 ORT 许可校验失败"

# 2) 生成物 hash：与 manifest 逐项对账。
compare_hash() { # 名称 manifest键 实际值
  local expected
  expected="$(jget "$2" || true)"
  if [[ -z "${expected}" ]]; then
    fail_check "manifest 缺少 $2"
  elif [[ "${expected}" != "$3" ]]; then
    fail_check "$1 sha256 不一致: manifest ${expected}，实际 $3"
  fi
}
if [[ -f "${REPO_ROOT}/apple/macos/Runtime/llama-runtime.lock.json" ]] || [[ -n "$(jget generated.translationHelperUnsignedSha256)" ]]; then
  helper="${contents}/Helpers/LingxiTranslationHelper"
  [[ -x "${helper}" ]] || fail_check "bundle 缺少翻译 helper"
  assert_macho_executable "${helper}" "翻译 helper"
  compare_hash "翻译 helper" generated.translationHelperUnsignedSha256 "$(unsigned_sha256_of "${helper}")"
  for runtime_file in llama-runtime.lock.json LICENSE-llama.txt; do
    [[ -s "${res}/TranslationRuntime/${runtime_file}" ]] || fail_check "缺少翻译运行时文件: ${runtime_file}"
    cmp -s "${REPO_ROOT}/apple/macos/Runtime/${runtime_file}" "${res}/TranslationRuntime/${runtime_file}" \
      || fail_check "翻译运行时文件与源码不匹配: ${runtime_file}"
  done
  compare_hash "翻译运行时" generated.translationRuntimeSha256 "$(sha256_of "${res}/TranslationRuntime/llama-runtime.lock.json")"
  compare_hash "翻译运行时许可" generated.translationLicenseSha256 "$(sha256_of "${res}/TranslationRuntime/LICENSE-llama.txt")"
fi
if [[ -f "${exe}" ]]; then
  compare_hash "executable" generated.executableUnsignedSha256 "$(unsigned_sha256_of "${exe}")"
fi
[[ -f "${res}/seed.lx" ]] && compare_hash "seed" generated.seedSha256 "$(sha256_of "${res}/seed.lx")"
[[ -f "${res}/NOTICE-seed.txt" ]] && compare_hash "NOTICE" generated.noticeSha256 "$(sha256_of "${res}/NOTICE-seed.txt")"
[[ -f "${res}/base.lx" ]] && compare_hash "base" generated.baseSha256 "$(sha256_of "${res}/base.lx")"
[[ -f "${res}/domain.lx" ]] && compare_hash "domain" generated.domainSha256 "$(sha256_of "${res}/domain.lx")"
[[ -f "${res}/NOTICE-base.txt" ]] && compare_hash "NOTICE-base" generated.baseNoticeSha256 "$(sha256_of "${res}/NOTICE-base.txt")"
[[ -f "${res}/NOTICE-domain.txt" ]] && compare_hash "NOTICE-domain" generated.domainNoticeSha256 "$(sha256_of "${res}/NOTICE-domain.txt")"
[[ -f "${res}/english-words.tsv" ]] && compare_hash "english-words" generated.englishWordsSha256 "$(sha256_of "${res}/english-words.tsv")"
[[ -f "${res}/emoji-annotations.tsv" ]] && compare_hash "emoji-annotations" generated.emojiAnnotationsSha256 "$(sha256_of "${res}/emoji-annotations.tsv")"
[[ -f "${res}/NOTICE-emoji.txt" ]] && compare_hash "NOTICE-emoji" generated.emojiNoticeSha256 "$(sha256_of "${res}/NOTICE-emoji.txt")"
[[ -f "${res}/emoji-search.tsv" ]] && compare_hash "emoji-search" generated.emojiSearchSha256 "$(sha256_of "${res}/emoji-search.tsv")"
if [[ -f "${res}/emoji-search.tsv" ]]; then
  [[ -s "${res}/emoji-search.tsv" ]] || fail_check "emoji-search.tsv is empty"
  if ! search_validation="$(python3 "${EMOJI_VALIDATOR}" --search --repo-root "${REPO_ROOT}" --resource "${res}/emoji-search.tsv" 2>&1)"; then
    fail_check "${search_validation}"
  fi
fi
if [[ -f "${res}/emoji-annotations.tsv" ]]; then
  local_emoji_validation=""
  if ! local_emoji_validation="$(python3 "${EMOJI_VALIDATOR}" --repo-root "${REPO_ROOT}" --resource "${res}/emoji-annotations.tsv" 2>&1)"; then
    fail_check "${local_emoji_validation}"
  fi
fi
if [[ -f "${res}/NOTICE-emoji.txt" ]]; then
  [[ -s "${res}/NOTICE-emoji.txt" ]] || fail_check "NOTICE-emoji.txt 为空"
  grep -qi 'UNICODE LICENSE V3' "${res}/NOTICE-emoji.txt" \
    || fail_check "NOTICE-emoji.txt 缺少 Unicode License v3 署名"
fi
compare_hash "auxiliary table" generated.auxiliaryTableSha256 "$(sha256_of "${res}/aux-strokes.tsv")"
compare_hash "auxiliary manifest" generated.auxiliaryManifestSha256 "$(sha256_of "${res}/aux-strokes-manifest.json")"
compare_hash "auxiliary notice" generated.auxiliaryNoticeSha256 "$(sha256_of "${res}/NOTICE-auxiliary.txt")"
compare_hash "auxiliary license" generated.auxiliaryLicenseSha256 "$(sha256_of "${res}/LICENSE-OFL-1.1.txt")"
[[ -f "${res}/levels-en.tsv" ]] && compare_hash "levels-en" generated.levelsSha256 "$(sha256_of "${res}/levels-en.tsv")"
[[ -f "${res}/NOTICE-levels-en.txt" ]] && compare_hash "levels NOTICE" generated.levelsNoticeSha256 "$(sha256_of "${res}/NOTICE-levels-en.txt")"
[[ -f "${res}/LocalContextModel/LICENSE-ORT-MIT.txt" ]] && compare_hash "ORT license" generated.ortLicenseSha256 "$(sha256_of "${res}/LocalContextModel/LICENSE-ORT-MIT.txt")"
[[ -f "${res}/LocalContextModel/ORT-ThirdPartyNotices.txt" ]] && compare_hash "ORT notices" generated.ortThirdPartyNoticesSha256 "$(sha256_of "${res}/LocalContextModel/ORT-ThirdPartyNotices.txt")"
if [[ -f "${res}/LocalContextModel/manifest.json" ]]; then
  compare_hash "local model manifest" generated.localContextManifestSha256 "$(sha256_of "${res}/LocalContextModel/manifest.json")"
elif [[ -n "$(jget generated.localContextManifestSha256)" ]]; then
  fail_check "bundle 缺少 LocalContextModel/manifest.json"
fi
[[ -f "${res}/AppIcon.icns" ]] && compare_hash "AppIcon" generated.appIconSha256 "$(sha256_of "${res}/AppIcon.icns")"
[[ -f "${res}/MenuBarIcon.tiff" ]] && compare_hash "MenuBarIcon" generated.menuBarIconSha256 "$(sha256_of "${res}/MenuBarIcon.tiff")"
[[ -f "${contents}/Info.plist" ]] && compare_hash "Info.plist" generated.infoPlistSha256 "$(sha256_of "${contents}/Info.plist")"

# 3) 架构与符号：必需符号来自 manifest，且必须与当前头文件声明一致。
if [[ -f "${exe}" ]]; then
  expected_archs="$(jget generated.executableArchs || true)"
  actual_archs="$(lipo -archs "${exe}" 2>/dev/null | tr ' ' ',')"
  [[ "${expected_archs}" == "${actual_archs}" ]] \
    || fail_check "executable 架构不一致: manifest '${expected_archs}'，实际 '${actual_archs}'"
fi
manifest_symbols=()
index=0
while value="$(plutil -extract "committedTree.requiredSymbols.${index}" raw -o - "${MANIFEST}" 2>/dev/null)"; do
  manifest_symbols+=("${value}")
  index=$((index + 1))
done
header_list="$(header_symbols "${HEADER}")"
manifest_list="$(printf '%s\n' "${manifest_symbols[@]+"${manifest_symbols[@]}"}" | sed '/^$/d' | sort -u)"
[[ "${header_list}" == "${manifest_list}" ]] \
  || fail_check "manifest 必需符号与头文件声明不一致: header=[$(echo ${header_list})] manifest=[$(echo ${manifest_list})]"
for required in lx_host_query_slice lx_host_set_view; do
  grep -Fxq "${required}" <<<"${manifest_list}" || fail_check "manifest 未要求导航符号 ${required}"
done
if [[ -f "${exe}" ]]; then
  while IFS= read -r symbol; do
    executable_has_symbol "${exe}" "${symbol}" || fail_check "executable 缺少 Rust 符号 ${symbol}"
  done <<<"${header_list}"
fi

# 4) 提交树身份与 ABI 头文件。
git -C "${REPO_ROOT}" rev-parse --git-dir >/dev/null 2>&1 || blocked "${REPO_ROOT} 不是 git 仓库，无法核对提交树身份"
m_commit="$(jget committedTree.commit || true)"
m_tree="$(jget committedTree.tree || true)"
m_dirty="$(jget committedTree.dirty || true)"
m_header="$(jget committedTree.ffiHeaderSha256 || true)"
actual_header="$(sha256_of "${HEADER}")"
if [[ "${m_header}" != "${actual_header}" ]]; then
  fail_check "header sha256 不一致: manifest '${m_header}'，实际 ${actual_header}"
fi
if ! git -C "${REPO_ROOT}" cat-file -e "${m_commit}^{commit}" 2>/dev/null; then
  fail_check "manifest commit '${m_commit}' 不在仓库中"
else
  actual_tree="$(git -C "${REPO_ROOT}" rev-parse "${m_commit}^{tree}")"
  [[ "${m_tree}" == "${actual_tree}" ]] || fail_check "tree 不一致: manifest '${m_tree}'，commit ${m_commit} 的 tree 是 ${actual_tree}"
  if [[ "${m_dirty}" != "true" ]]; then
    committed_header="$(git -C "${REPO_ROOT}" show "${m_commit}:${HEADER_REL}" 2>/dev/null | shasum -a 256 | awk '{print $1}')"
    [[ "${committed_header}" == "${m_header}" ]] \
      || fail_check "header sha256 与 commit ${m_commit} 里提交的头文件不一致: 提交 ${committed_header}，manifest ${m_header}"
  fi
  head_commit="$(git -C "${REPO_ROOT}" rev-parse HEAD 2>/dev/null || true)"
  [[ "${head_commit}" == "${m_commit}" ]] || warn_check "manifest commit ${m_commit} 不是当前 HEAD ${head_commit}"
fi
if [[ "${m_dirty}" == "true" ]]; then
  if [[ "${ALLOW_DIRTY}" -eq 1 ]]; then
    warn_check "bundle 来自 dirty 工作树（committedTree.dirty=true），提交树事实不能完整复现；已因 --allow-dirty 放行"
  else
    fail_check "bundle 来自 dirty 工作树（committedTree.dirty=true），提交树事实不可复现；提交后重建，或显式 --allow-dirty"
  fi
fi

if [[ -n "$(jget provenance.gateVersion)" ]]; then
  check_provenance
fi

# 5) libffi.a：hash 与符号。archive 不在场只告警（bundle 可能在别处验证），在场则必须一致。
if [[ -f "${ARCHIVE}" ]]; then
  compare_hash "archive" generated.ffiArchiveSha256 "$(sha256_of "${ARCHIVE}")"
  while IFS= read -r symbol; do
    archive_has_symbol "${ARCHIVE}" "${symbol}" || fail_check "archive 缺少符号 ${symbol}"
  done <<<"${header_list}"
else
  warn_check "archive 不在场（${ARCHIVE##*/}），跳过 archive hash 与符号对账"
fi

# 6) 签名（构建脚本在签名后要求；夹具与未签名产物不要求）。
if [[ "${REQUIRE_SIGNATURE}" -eq 1 ]]; then
  codesign --verify --strict "${BUNDLE}" >/dev/null 2>&1 || fail_check "bundle 签名校验失败（codesign --verify --strict）"
  # Inspect the embedded signature, not a source-file hash or a copied entitlement plist.
  if ! voice_metadata_error="$(codesign --display --entitlements :- "${BUNDLE}" 2>/dev/null | python3 "${SCRIPT_DIR}/verify-voice-metadata.py" entitlements - 2>&1)"; then
    fail_check "${voice_metadata_error}"
  fi
fi

finish "bundle 身份、符号与资源清单一致"
