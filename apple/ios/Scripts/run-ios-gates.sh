#!/bin/bash
# Selected local automation, NOT installed-keyboard or product acceptance.
set -uo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
usage() {
    printf '%s\n' 'Usage: run-ios-gates.sh --tooling | --simulator' \
        '--tooling: isolated shell/guard regression tests only; no Cargo/Xcode.' \
        '--simulator: tooling, archive/resource/target provenance, archive-free SwiftPM coverage,' \
        '  selected real-FFI/UIKit integration + canvas capture, embedded-bundle checks, visual comparisons.' \
        'Requires existing arm64 iOS/simulator archives and the complete shared base/domain dictionary (no automatic rebuild).' \
        'Build prerequisites explicitly with Scripts/build-rust-ios.sh and prepare-ios-ffi-tests.sh;' \
        'both use repository-local cargo-guarded.sh, dual shared locks, and actual >=4GiB vm_stat.' \
        'Stage shared resources with prepare-ios-resources.sh; update reviewed provenance if inputs change.' \
        'For a full simulator/archive build use build-ios.sh; archive signing requires explicit identity/team.' \
        'No runtime download, device deployment, policy edits, or native-host archive fallback.' \
        'Current lane: --simulator --current-receipt RECEIPT --destination EXISTING_UDID' \
        '  verifies the build-owned receipt before/after; runs full LingxiIOS scheme with coverage.' \
        'Create RECEIPT with build-rust-ios.sh --current-receipt NEW_WORKTREE_RECEIPT first.'
}
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
selection=${1:-}
[[ $selection == --tooling || $selection == --simulator ]] || { usage >&2; exit 2; }
shift
CURRENT_RECEIPT=""
DESTINATION=C43F405F-6C9F-4CFA-BEC9-5E479DC987CD
while [[ $# -gt 0 ]]; do
    case "$1" in
        --current-receipt) [[ $# -ge 2 && -n $2 ]] || exit 2; CURRENT_RECEIPT=$2; shift 2 ;;
        --destination) [[ $# -ge 2 && -n $2 ]] || exit 2; DESTINATION=$2; shift 2 ;;
        *) usage >&2; exit 2 ;;
    esac
done
[[ $selection == --simulator || -z $CURRENT_RECEIPT ]] || exit 2
PREREQUISITES=(prerequisites)
SELECTORS=(-only-testing:LingxiKeyboardTests/KeyboardFlowIntegrationTests
    -only-testing:LingxiKeyboardTests/KeyboardVisualEvidenceTests
    -only-testing:LingxiIOSFFITests -only-testing:LingxiIOSBuildTests)
if [[ -n $CURRENT_RECEIPT ]]; then
    PREREQUISITES+=(--current-receipt "$CURRENT_RECEIPT")
    SELECTORS=()
fi
mkdir -p "$IOS_ROOT/.build/final-fix"
RUN=$(mktemp -d "$IOS_ROOT/.build/ios-gates-XXXXXX") || exit 1
first_failure=0
run_check() {
    local name=$1 status
    shift
    if "$@" >"$RUN/$name.log" 2>&1; then status=0; else status=$?; fi
    if [[ $status == 0 ]]; then
        printf '%s PASS exit=0 log=%s\n' "$name" "$RUN/$name.log"
    else
        printf '%s FAIL exit=%s log=%s\n' "$name" "$status" "$RUN/$name.log"
        [[ $first_failure != 0 ]] || first_failure=$status
    fi
    return "$status"
}
pending() {
    printf '%s\n' 'NOT RUN: iOS26 runtime; installed keyboard/Spotlight; actual Full Access toggle;' \
        'live VoiceOver; hardware P50/P95/P99; extension phys_footprint/jetsam/recovery.' \
        'Visual acceptance OPEN: comparisons are hostless canvas evidence, not native parity approval.' \
        'Central /verify readiness is independent (UNMAPPED/NOT_READY is not repaired by this script).'
}
# Read-only prerequisite checks precede all real test/build launches.
if [[ $selection == --simulator ]]; then
    if ! run_check prerequisites python3 -I "$SCRIPT_DIR/check-ios-inputs.py" "${PREREQUISITES[@]}"; then
        pending; exit "$first_failure"
    fi
fi
run_check tooling python3 -I -m unittest discover -s "$IOS_ROOT/Tests/Tooling" -p 'test_*.py' || true
if [[ $selection == --simulator ]]; then
    run_check package swift test --package-path "$IOS_ROOT" --enable-code-coverage || true
    # A fresh marker rejects missing/stale snapshots even if a selector accidentally runs zero tests.
    if ! run_check visual-marker touch "$IOS_ROOT/.build/final-fix/visual-evidence-run"; then
        pending; exit "$first_failure"
    fi
    xcode_args=(
        -project "$IOS_ROOT/LingxiIOS.xcodeproj" -scheme LingxiIOS
        -destination "platform=iOS Simulator,id=$DESTINATION"
        -derivedDataPath "$RUN/derived" -resultBundlePath "$RUN/simulator.xcresult"
        -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile
        -enableCodeCoverage YES
    )
    if ((${#SELECTORS[@]})); then xcode_args+=("${SELECTORS[@]}"); fi
    if run_check simulator xcodebuild "${xcode_args[@]}" test CODE_SIGNING_ALLOWED=NO; then
        if run_check results python3 -I "$SCRIPT_DIR/check-ios-inputs.py" results "$RUN/simulator.xcresult"; then
            run_check bundle python3 -I "$SCRIPT_DIR/check-ios-inputs.py" bundle \
                "$RUN/derived/Build/Products/Debug-iphonesimulator/Lingxi.app" || true
            run_check visual python3 -I "$SCRIPT_DIR/compare-ios-visuals.py" compare || true
        else
            printf '%s\n' 'bundle/visual NOT RUN: selected result inventory failed.'
        fi
    else
        printf '%s\n' 'bundle/visual NOT RUN: selected simulator test failed (no stale capture success).'
    fi
fi
if [[ -n "$CURRENT_RECEIPT" ]]; then
    run_check receipt-after python3 -I "$SCRIPT_DIR/check-ios-inputs.py" "${PREREQUISITES[@]}" || true
fi
pending
if [[ $first_failure == 0 ]]; then printf '%s\n' 'selected automated checks PASS (not product acceptance)'; fi
exit "$first_failure"
