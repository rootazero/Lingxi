#!/usr/bin/env bash
# Run at the worktree root on an unlocked macOS desktop. Captures only the test's own panel.
set -euo pipefail
verify() {
    python3 - "$1" "$2" <<'PY'
import json, math, statistics, sys
from pathlib import Path

def check(ok, message):
    if not ok:
        raise SystemExit(message)

def valid(value):
    return type(value) in (int, float) and math.isfinite(value) and value > 0

handler = json.loads(Path(sys.argv[1]).read_text())["records"]
visible = json.loads(Path(sys.argv[2]).read_text())
pairs = {(s, o) for s in [0, 1] for o in ["vertical", "horizontal"]}
common = ["app", "net", "application", "wall", "can", "an", "ok", "haha"]
keys = {0: common + ["nihao", "shuiguo"], 1: common + ["nihc", "uvgo"]}
expected = {(s, o, key) for s, o in pairs for key in keys[s]}
check(len(handler) == 40 and {(r["scheme"],r["orientation"],r["keys"]) for r in handler} == expected,
      "Incomplete host coverage")
check(len(visible) == 4 and {(r["scheme"], r["orientation"]) for r in visible} == pairs,
      "Incomplete visible coverage")
slow_cpu = []
for row in handler:
    n = row["compositions"]
    wall = row["handler_samples_ms"]
    cpu = row["handler_thread_cpu_samples_ms"]
    check(n >= 100 and row["warmup_compositions"] == 25
          and len(wall) == len(cpu) == row["handler_ms"]["count"] == n * len(row["keys"])
          and all(map(valid, wall)) and all(map(valid, cpu))
          and math.isclose(sorted(wall)[math.ceil(.95*len(wall))-1], row["handler_ms"]["p95"], rel_tol=1e-12),
          "Invalid host samples")
    slow_cpu.extend(c for w, c in zip(wall, cpu) if w > 5)
print(f"Keys over 5 ms: {len(slow_cpu)}, including {sum(c > 5 for c in slow_cpu)} with main-thread CPU over 5 ms")
for row in visible:
    values = sorted(row["samples_ms"])
    check(row["key"] == "n" and row["first"] and len(values) >= 100 and all(map(valid, values))
          and len(values) == row["window_server_ms"]["count"]
          and math.isclose(values[math.ceil(.95*len(values))-1], row["window_server_ms"]["p95"], rel_tol=1e-12), "Invalid visible samples")
failed = False
for dataset, metric, limit in [(handler, "handler_ms", 5), (visible, "window_server_ms", 20)]:
    p95 = [r[metric]["p95"] for r in dataset]
    over = sum(v > limit for v in p95)
    print(f"{metric} P95 median={statistics.median(p95):.3f} max={max(p95):.3f} over={over}/{len(p95)}")
    for row, value in zip(dataset, p95):
        if value > limit:
            key = row.get("keys", row.get("key"))
            print(f"Over {limit} ms: {metric} {row['scheme']}/{row['orientation']}/{key} {value} ms")
    failed |= over > 0
sys.exit(int(failed))
PY
}

if [[ ${1:-} == --verify ]]; then
    verify "$2" "$3"
    exit
fi

: "${LINGXI_ACCURACY_DICT:?Set the absolute 2026.12.27.1 dictionary directory}"
root="$PWD/target/ranking"
export CARGO_TARGET_DIR="$root/cargo" CFFIXED_USER_HOME="$root/home" XDG_CACHE_HOME="$root/cache"
export CARGO_NET_OFFLINE=true RUSTUP_AUTO_INSTALL=0
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
mkdir -p "$root/tmp" "$CFFIXED_USER_HOME" "$XDG_CACHE_HOME"
TMPDIR=$(mktemp -d "$root/tmp/latency.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
logs=$(mktemp -d "$root/latency.XXXXXX")
echo "Logs $logs"
(cd "$LINGXI_ACCURACY_DICT" && shasum -a 256 -c - <<'SHA'
2d51d57ba6adc321a0d1dd1d989e9576d79740df2f298564182d2b8ed712b103  base.lx
1943355fc36172b24d3278264e46f800906b6a71db7a7f91897a1b56fce26161  domain.lx
SHA
)
bash apple/Scripts/test-candidate-latency.sh
bash apple/Scripts/cargo-guarded.sh cargo build --locked --offline --release -p ffi
export HOME="$CFFIXED_USER_HOME" CLANG_MODULE_CACHE_PATH="$XDG_CACHE_HOME/clang" SWIFTPM_MODULECACHE_OVERRIDE="$XDG_CACHE_HOME/swift"
# SwiftPM sees the archive as a linker argument, not a build input.
# Use a unique regular file so an incremental run relinks the Rust code under test.
export LINGXI_FFI_ARCHIVE="$TMPDIR/libffi.a"
cp "$CARGO_TARGET_DIR/release/libffi.a" "$LINGXI_FFI_ARCHIVE"
export LINGXI_UI_PERF=1 LINGXI_UI_PERF_DICT="$LINGXI_ACCURACY_DICT/base.lx" LINGXI_UI_PERF_DOMAIN="$LINGXI_ACCURACY_DICT/domain.lx" LINGXI_UI_PERF_ENGLISH="$LINGXI_ACCURACY_DICT/english-words.tsv" LINGXI_UI_PERF_EMOJI="$LINGXI_ACCURACY_DICT/emoji-annotations.tsv" LINGXI_UI_PERF_REPORT="$logs/host.json" LINGXI_UI_PERF_SAMPLES=100
unset LINGXI_UI_VISIBLE LINGXI_UI_PERF_EXPECT_SHORT_COVERAGE
suite() {
    swift test "$@" --package-path apple/macos --scratch-path "$PWD/target/ranking/host-release" --cache-path "$XDG_CACHE_HOME/spm" --disable-automatic-resolution --disable-keychain --skip-update -c release -Xswiftc -enable-testing --no-parallel --filter "MixedInputUILatencyTests/$selector"
}
selector=testProductionInputToPanelLatency
failed=0
suite >"$logs/host.log" 2>&1 || { tail -30 "$logs/host.log"; failed=1; }
unset LINGXI_UI_PERF
export LINGXI_UI_VISIBLE=1 LINGXI_UI_PERF_REPORT="$logs/visible.json"
selector=testWindowServerFirstCandidate
suite --skip-build >"$logs/visible.log" 2>&1 || { tail -30 "$logs/visible.log"; failed=1; }
verify "$logs/host.json" "$logs/visible.json" || failed=1
exit "$failed"
