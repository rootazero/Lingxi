#!/usr/bin/env bash
# Opt-in, offline, test-only profiling. Every measurement uses a fresh test process.
# LINGXI_PROFILE_KIND=selection adds the L1 preference matrix; default remains expressions.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
profile="${LINGXI_PROFILE_KIND:-expressions}"
case "$profile" in
    expressions)
        prefix=/tmp/lingxi-task9
        scenarios=(empty 4096 full_homophone_bucket continuous_commits maintenance expression_completion_20 expression_completion_64)
        test_source=PersonalExpressionPerformanceTests.swift
        ;;
    selection)
        prefix=/tmp/lingxi-l1-ranking
        scenarios=(empty 4096 four_challengers multiple_readings continuous_commits maintenance domain_prefix)
        test_source=SelectionPreferencePerformanceTests.swift
        : "${LINGXI_L1_BASE:?Set the absolute production base resource path}"
        : "${LINGXI_L1_DOMAIN:?Set the absolute production domain resource path}"
        ;;
    *) printf 'Unknown profiling kind: %s\n' "$profile" >&2; exit 2 ;;
esac
mkdir -p "$prefix"
out="${1:-$(mktemp -d "$prefix/profile.XXXXXX")}"
case "$out" in "$prefix"/*) ;; *) printf 'Output must be under %s/\n' "$prefix" >&2; exit 2 ;; esac
if [[ -n "${1:-}" && -e "$out" ]]; then printf 'Use a fresh output directory to preserve prior evidence\n' >&2; exit 2; fi
mkdir -p "$out"
unset DYLD_INSERT_LIBRARIES LINGXI_EXPRESSION_ALLOCATIONS LINGXI_EXPRESSION_PERF LINGXI_SELECTION_PERF
source_file="$root/apple/macos/Scripts/profile-personal-expressions/malloc-counter.c"
run() {
    local name="$1"
    shift
    local status=0
    "$@" >"$out/$name.log" 2>&1 || status=$?
    printf '%s\n' "$status" >"$out/$name.exit"
    if [[ "$status" -ne 0 ]]; then
        printf '%s failed (%s): %s/%s.log\n' "$name" "$status" "$out" "$name" >&2
        # Collect every selection scenario, but never convert its failed test into acceptance.
        case "$profile:$name" in selection:latency-*|selection:allocations-*) ;; *) exit "$status" ;; esac
    fi
}
run compile-probe xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -fno-builtin \
    -DLINGXI_ALLOCATION_PROBE "$source_file" -o "$out/counter-probe"
run counter-probe env LINGXI_EXPRESSION_ALLOCATIONS=1 "$out/counter-probe"
run compile-counter xcrun clang -dynamiclib -std=c11 -O2 -Wall -Wextra -Werror -fno-builtin \
    -fvisibility=hidden "$source_file" -o "$out/malloc-counter.dylib"
# Freeze this worktree's release archive; no Cargo or shared .build mutation.
cp "$root/core/target/release/libffi.a" "$out/libffi.a"
shasum -a 256 "$out/libffi.a" "$source_file" \
    "$root/apple/macos/Tests/NavigationPerformanceTests/$test_source" \
    "$root/apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift" >"$out/inputs.sha256"
if [[ "$profile" == selection ]]; then shasum -a 256 "$LINGXI_L1_BASE" "$LINGXI_L1_DOMAIN" >>"$out/inputs.sha256"; fi
export LINGXI_FFI_ARCHIVE="$out/libffi.a"
cd "$root/apple/macos"
run build swift build --scratch-path "$out/scratch" --disable-automatic-resolution --build-tests --jobs 2
bundle="$out/scratch/out/Products/Debug/NavigationPerformanceTests.xctest"
if [[ ! -d "$bundle" ]]; then printf 'Expected isolated test product missing: %s\n' "$bundle" >&2; exit 2; fi
if [[ "$profile" == selection ]]; then
    export LINGXI_SELECTION_PERF=1
    measure=(swift test --scratch-path "$out/scratch" --disable-automatic-resolution --skip-build --filter SelectionPreferencePerformanceTests)
else
    export LINGXI_EXPRESSION_PERF=1
    measure=("$(xcrun --find xctest)" -XCTest PersonalExpressionPerformanceTests/testFivePersonalExpressionScenarios "$bundle")
fi
for mode in latency allocations; do
    for scenario in "${scenarios[@]}"; do
        export CFFIXED_USER_HOME="$out/home/$mode/$scenario"
        mkdir -p "$CFFIXED_USER_HOME"
        export LINGXI_EXPRESSION_PERF_SCENARIO="$scenario" LINGXI_SELECTION_PERF_SCENARIO="$scenario"
        export LINGXI_EXPRESSION_PERF_OUTPUT="$out/$mode-$scenario.json" LINGXI_SELECTION_PERF_OUTPUT="$out/$mode-$scenario.json"
        if [[ "$mode" == allocations ]]; then
            if [[ "$profile" == selection ]]; then
                run "$mode-$scenario" env LINGXI_EXPRESSION_ALLOCATIONS=1 LINGXI_ALLOCATION_COUNTER_PATH="$out/malloc-counter.dylib" "${measure[@]}"
            else
                run "$mode-$scenario" env LINGXI_EXPRESSION_ALLOCATIONS=1 DYLD_INSERT_LIBRARIES="$out/malloc-counter.dylib" "${measure[@]}"
            fi
        else
            run "$mode-$scenario" "${measure[@]}"
        fi
    done
done
python3 -I - "$out" "$profile" <<'PY'
import hashlib
import json
import pathlib
import sys
out = pathlib.Path(sys.argv[1])
scenarios = ("empty", "4096", "four_challengers", "multiple_readings", "continuous_commits", "maintenance", "domain_prefix") if sys.argv[2] == "selection" else ("empty", "4096", "full_homophone_bucket", "continuous_commits", "maintenance", "expression_completion_20", "expression_completion_64")
summary = []
for mode in ("latency", "allocations"):
    for scenario in scenarios:
        result_file = out / f"{mode}-{scenario}.json"
        status = int((out / f"{mode}-{scenario}.exit").read_text())
        if not result_file.is_file():
            summary.append({"scenario": scenario, "mode": mode, "exit": status, "status": "missing-output"})
            continue
        row, = json.loads(result_file.read_text())
        entry = {k: row[k] for k in ("scenario", "process_id", "process_lifetime_peak_rss_bytes",
            "single_scenario_selected", "provider_requests", "missing_l2_requests_including_warmups",
            "lifecycle_rejected_events", "allocation_instrumented", "latency_scope")}
        if mode == "latency":
            entry.update({k: row[k] for k in ("host_key", "offscreen_first_candidates", "l2_validate_apply")})
        else:
            entry["per_key_allocations"] = {k: v for k, v in row["per_key_allocations"].items() if k != "events"}
        if "rejected_l2_deliveries_including_warmups" in row:
            entry["rejected_l2_deliveries_including_warmups"] = row["rejected_l2_deliveries_including_warmups"]
        if "maintenance" in row:
            entry["maintenance"] = row["maintenance"]
        if "first_input_candidate_total" in row:
            entry["first_input_candidate_total"] = row["first_input_candidate_total"]
        entry.update({"mode": mode, "exit": status})
        summary.append(entry)
(out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
files = [p for p in out.iterdir() if p.is_file() and p.name != "artifact-sha256.json"]
(out / "artifact-sha256.json").write_text(json.dumps({p.name: hashlib.sha256(p.read_bytes()).hexdigest()
    for p in sorted(files)}, indent=2, sort_keys=True) + "\n")
failed = [f"{mode}-{scenario}" for mode in ("latency", "allocations") for scenario in scenarios
    if int((out / f"{mode}-{scenario}.exit").read_text()) != 0
    or not (out / f"{mode}-{scenario}.json").is_file()]
print(f"Profile collected: {out}/summary.json (raw per-key events in allocations-*.json)")
if failed:
    print("FAILED measurements: " + ", ".join(failed), file=sys.stderr)
    raise SystemExit(1)
PY
