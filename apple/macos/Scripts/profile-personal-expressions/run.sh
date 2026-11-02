#!/usr/bin/env bash
# Opt-in, offline, test-only profiling. Every measurement uses a fresh xctest process.
# Usage: bash apple/macos/Scripts/profile-personal-expressions/run.sh [/tmp/lingxi-task9/new-directory]
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
mkdir -p /tmp/lingxi-task9
out="${1:-$(mktemp -d /tmp/lingxi-task9/personal-profile.XXXXXX)}"
case "$out" in /tmp/lingxi-task9/*) ;; *) echo 'Output must be under /tmp/lingxi-task9/' >&2; exit 2 ;; esac
if [[ -n "${1:-}" && -e "$out" ]]; then echo 'Use a fresh output directory to preserve prior evidence' >&2; exit 2; fi
mkdir -p "$out"
unset DYLD_INSERT_LIBRARIES LINGXI_EXPRESSION_ALLOCATIONS
source_file="$root/apple/macos/Scripts/profile-personal-expressions/malloc-counter.c"
run() {
    local name="$1"
    shift
    local status=0
    "$@" >"$out/$name.log" 2>&1 || status=$?
    echo "$status" >"$out/$name.exit"
    if [[ "$status" -ne 0 ]]; then echo "$name failed ($status): $out/$name.log" >&2; exit "$status"; fi
}
run compile-probe xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -fno-builtin \
    -DLINGXI_ALLOCATION_PROBE "$source_file" -o "$out/counter-probe"
run counter-probe env LINGXI_EXPRESSION_ALLOCATIONS=1 "$out/counter-probe"
run compile-counter xcrun clang -dynamiclib -std=c11 -O2 -Wall -Wextra -Werror -fno-builtin \
    -fvisibility=hidden "$source_file" -o "$out/malloc-counter.dylib"
# Freeze this worktree's already verified release archive; no Cargo or shared .build mutation.
cp "$root/core/target/release/libffi.a" "$out/libffi.a"
shasum -a 256 "$out/libffi.a" "$source_file" \
    "$root/apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift" >"$out/inputs.sha256"
export LINGXI_FFI_ARCHIVE="$out/libffi.a"
cd "$root/apple/macos"
run build swift build --scratch-path "$out/scratch" --disable-automatic-resolution --build-tests --jobs 2
bundle="$out/scratch/out/Products/Debug/NavigationPerformanceTests.xctest"
if [[ ! -d "$bundle" ]]; then echo "Expected isolated test product missing: $bundle" >&2; exit 2; fi
xctest="$(xcrun --find xctest)"
export LINGXI_EXPRESSION_PERF=1
for mode in latency allocations; do
    for scenario in empty 4096 full_homophone_bucket continuous_commits maintenance expression_completion_20 expression_completion_64; do
        export CFFIXED_USER_HOME="$out/home/$mode/$scenario"
        mkdir -p "$CFFIXED_USER_HOME"
        export LINGXI_EXPRESSION_PERF_SCENARIO="$scenario"
        export LINGXI_EXPRESSION_PERF_OUTPUT="$out/$mode-$scenario.json"
        if [[ "$mode" == allocations ]]; then
            run "$mode-$scenario" env LINGXI_EXPRESSION_ALLOCATIONS=1 DYLD_INSERT_LIBRARIES="$out/malloc-counter.dylib" \
                "$xctest" -XCTest PersonalExpressionPerformanceTests/testFivePersonalExpressionScenarios "$bundle"
        else
            run "$mode-$scenario" "$xctest" -XCTest PersonalExpressionPerformanceTests/testFivePersonalExpressionScenarios "$bundle"
        fi
    done
 done
python3 - "$out" <<'PY'
import hashlib
import json
import pathlib
import sys
out = pathlib.Path(sys.argv[1])
summary = []
for mode in ("latency", "allocations"):
    for scenario in ("empty", "4096", "full_homophone_bucket", "continuous_commits", "maintenance",
                    "expression_completion_20", "expression_completion_64"):
        row, = json.loads((out / f"{mode}-{scenario}.json").read_text())
        entry = {k: row[k] for k in ("scenario", "process_id", "process_lifetime_peak_rss_bytes",
            "single_scenario_selected", "provider_requests", "missing_l2_requests_including_warmups",
            "lifecycle_rejected_events", "allocation_instrumented", "latency_scope")}
        if mode == "latency":
            entry.update({k: row[k] for k in ("host_key", "offscreen_first_candidates", "l2_validate_apply")})
        else:
            entry["per_key_allocations"] = {k: v for k, v in row["per_key_allocations"].items() if k != "events"}
        summary.append(entry)
(out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
files = [p for p in out.iterdir() if p.is_file() and p.name != "artifact-sha256.json"]
(out / "artifact-sha256.json").write_text(json.dumps({p.name: hashlib.sha256(p.read_bytes()).hexdigest()
    for p in sorted(files)}, indent=2, sort_keys=True) + "\n")
print(f"Profile complete: {out}/summary.json (raw per-key events in allocations-*.json)")
PY
