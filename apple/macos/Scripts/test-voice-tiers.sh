#!/bin/bash
# Run from the repository root. Persist only test counts, measurements and run metadata.
set -euo pipefail
mode=${1:-}
case "$mode" in
    baseline|test|compare) ;;
    *) echo "usage: $0 baseline|test|compare" >&2; exit 2 ;;
esac
export VROOT="$PWD/.build/voice-tier" CARGO_TARGET_DIR="$PWD/core/target"
# A global sccache wrapper can exceed macOS socket path limits under this worktree's TMPDIR.
export RUSTC_WRAPPER='' CARGO_BUILD_JOBS=2
mkdir -p "$VROOT"
export TMPDIR
TMPDIR=$(mktemp -d "$VROOT/tmp.XXXXXX")
export CLANG_MODULE_CACHE_PATH="$VROOT/clang" SWIFTPM_MODULECACHE_OVERRIDE="$VROOT/modules"
export LINGXI_FFI_ARCHIVE="$CARGO_TARGET_DIR/debug/libffi.a"
log="$VROOT/$mode.log"
trap 'status=$?; echo "exit=$status" >> "$log"; rm -rf "$TMPDIR"; exit "$status"' EXIT
voice_cargo() { apple/Scripts/cargo-guarded.sh cargo "$@"; }
voice_swift() {
    swift test --package-path apple/macos --cache-path "$VROOT/cache" \
        --scratch-path "$VROOT/mac" --jobs 2 --filter "$1"
}
voice_bridge() { voice_cargo build --locked -p ffi && test -s "$LINGXI_FFI_ARCHIVE"; }

# Count production sources, including voice integration in mixed-purpose modules.
source_lines() {
    git grep -c -e '^' "$1" -- 'apple/macos/Sources/*.[ch]' 'apple/macos/Sources/*.mm' 'apple/macos/Sources/*.swift' \
        'apple/macos/VoiceHelper/*.cpp' 'apple/macos/VoiceHelper/*.h' \
        'apple/shared/Sources/*.swift' 'core/crates/ai/src/*.rs' 'core/crates/ffi/src/*.rs' |
        awk -F: '/apple\/macos\/Sources\// {host += $NF; next}
                 /apple\/macos\/VoiceHelper\// {helper += $NF; next}
                 {shared += $NF}
                 END {printf "lines host=%d shared=%d helper=%d\n", host, shared, helper}'
}
{
    date -u +%FT%TZ
    git rev-parse HEAD
    uname -smr
    swift --version
    echo "mode=$mode jobs=2"
} | tee "$log"
if [[ $mode == test ]]; then
    voice_cargo fmt --all -- --check
    voice_cargo test --locked -p ai --tests
    voice_cargo test --locked -p ffi --test voice_abi
    voice_bridge
    # Fetch/check pinned sherpa-onnx build inputs on a clean checkout. No model download.
    bash apple/macos/Scripts/build-voice-helper.sh
    voice_swift 'Voice|Speech|AudioCapture|CloudAI'
    swift test --package-path apple/shared --scratch-path "$VROOT/shared" --cache-path "$VROOT/cache" \
        --jobs 2 --filter Voice
    exit 0
fi
if [[ $mode == baseline ]]; then
    source_lines 9a1ee76e | tee -a "$log"
else
    grep -qx 'exit=0' "$VROOT/baseline.log"
    source_lines --untracked | tee -a "$log"
fi
voice_bridge
if [[ $mode == compare ]]; then bash apple/macos/Scripts/build-voice-helper.sh; fi
filter='VoicePerformanceTests|VoiceReplayTests|VoiceHostWiringTests'
voice_swift "$filter" >/dev/null
for run in 1 2 3 4 5; do
    echo "run=$run" | tee -a "$log"
    voice_swift "$filter" | awk '/^VOICE_(MEASURE|RESOURCE) /' | tee -a "$log"
    [[ $(grep -c '^VOICE_MEASURE stop-to-raw-accepted ' "$log") == "$run" ]]
    [[ $(grep -c '^VOICE_RESOURCE ' "$log") == "$run" ]]
done
if [[ $mode == compare ]]; then
    for result in baseline compare; do
        echo "$result"
        grep -E '^(lines |VOICE_MEASURE stop-to-raw-accepted |VOICE_RESOURCE )' "$VROOT/$result.log"
    done
fi
