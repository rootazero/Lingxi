#!/usr/bin/env bash
# Run from the workspace root. Use a fresh log directory for each invocation.
set -euo pipefail

verify_replay() {
    python3 - "$1" <<'PY'
import re, sys
rows = {}
with open(sys.argv[1]) as stream:
    lines = stream.readlines()
if sum(line.startswith('test result: ok. 1 passed; 0 failed; 0 ignored;') for line in lines) != 1:
    sys.exit('expected exactly one executed replay')
for line in lines:
    if not line.startswith('RANK '):
        continue
    _, domain, scheme, rounds, total, pages, digest = line.split()
    key = int(domain), int(scheme)
    if key in rows or rounds != '100' or not re.fullmatch('[0-9a-f]{16}', digest):
        sys.exit(f'invalid replay {key}')
    expected = 0
    for page in pages.split(','):
        start, count = map(int, page.split(':'))
        if start != expected or count != min(3, int(total) - start) or count <= 0:
            sys.exit(f'invalid window {key} at {expected}')
        expected += count
    if expected != int(total) or expected <= 3:
        sys.exit(f'incomplete pagination {key}')
    rows[key] = line.strip()
if rows.keys() != {(d, s) for d in range(2) for s in range(8)}:
    sys.exit('missing replay configuration')
for key in sorted(rows):
    print(rows[key])
PY
}

verify_archives() {
    python3 - "$@" <<'PY'
import json, pathlib, sys
if len(sys.argv) != 4:
    sys.exit('expected three archive logs')
for run, log in enumerate(sys.argv[1:], 1):
    lines = pathlib.Path(log).read_text().splitlines()
    if sum(line.startswith('test result: ok. 1 passed; 0 failed; 0 ignored;') for line in lines) != 1:
        sys.exit(f'archive {run}: expected exactly one executed replay')
    records = {}
    for line in lines:
        if not line.startswith('ACCURACY '):
            continue
        row = json.loads(line.split(' ', 1)[1])
        key = row['case'], row['mode'], row['scheme'], row['dictionary']
        if key in records:
            sys.exit(f'archive {run}: duplicate configuration')
        if (row['first_difference'] is not None or row['visited'] <= 0 or
                row['page_starts'] != list(range(0, row['visited'], 3))):
            sys.exit(f'archive {run}: order changed or page missing')
        for stroke in row['keys']:
            del stroke['ns']
        records[key] = json.dumps(row, sort_keys=True)
    if len(records) != 104:
        sys.exit(f'archive {run}: expected 104 configurations')
    if run == 1:
        reference = records
    else:
        for key, record in reference.items():
            if records.get(key) != record:
                sys.exit(f'archive {run}: record differs for {key}')
print('verified 104 unique archive configurations across three processes')
PY
}

if [[ ${1:-} == --verify-archives ]]; then
    shift
    verify_archives "$@"
    exit
fi
if [[ ${1:-} == --verify-replay ]]; then
    verify_replay "$2"
    exit
fi

: "${LINGXI_ACCURACY_DICT:?set the verified 2026.12.27.1 release directory}"
root="$PWD/target/ranking"
export CARGO_TARGET_DIR="$root/cargo" TMPDIR="$root/tmp" CFFIXED_USER_HOME="$root/home" XDG_CACHE_HOME="$root/cache"
export CARGO_NET_OFFLINE=true RUSTUP_AUTO_INSTALL=0 PYTHONDONTWRITEBYTECODE=1
export LXB="$CARGO_TARGET_DIR/debug/lx-build"
mkdir -p "$CARGO_TARGET_DIR" "$TMPDIR" "$CFFIXED_USER_HOME" "$XDG_CACHE_HOME"
logs=$(mktemp -d "$root/acceptance.XXXXXX")
echo "Logs: $logs"
(cd "$LINGXI_ACCURACY_DICT" && shasum -a 256 -c - <<'SHA'
2d51d57ba6adc321a0d1dd1d989e9576d79740df2f298564182d2b8ed712b103  base.lx
1943355fc36172b24d3278264e46f800906b6a71db7a7f91897a1b56fce26161  domain.lx
SHA
) | tee "$logs/dictionaries.log"
bash apple/Scripts/test-candidate-ranking.sh

guarded() { bash apple/Scripts/cargo-guarded.sh cargo "$@"; }
run_tests() {
    local log="$logs/$1.log"
    shift
    guarded test --locked --offline "$@" > "$log" 2>&1 || { tail -30 "$log" >&2; exit 1; }
    grep -E '^test result: ok\. [1-9][0-9]* passed; 0 failed;' "$log"
}
archive() {
    run_tests "$1" --release -p ffi --test dictionary_accuracy "$2" -- --ignored --exact --nocapture
}
guarded build --locked --offline -p lx-build
for suite in stable_preference_ranking selection_intent_roundtrip calendar_persistence personal_expression_candidates; do
    run_tests "$suite" -p learning --test "$suite"
done
run_tests learning -p engine --test learning
run_tests wubi -p engine --test wubi
run_tests selection_intent -p ffi --test selection_intent
run_tests selection_preference -p ffi --lib selection_preference
for suite in stable_archive_order archived_local_learning_replay archived_segmented_choices_commit_the_whole_input \
    passive_sentence_preserves_every_partial_and_complete_page explicit_full_reading_survives_reopen_across_schemes; do
    archive "$suite" "$suite"
done
guarded build --locked --offline --release -p ffi --example installed_dictionary_latency
for round in 1 2 3; do
    archive "archive-$round" archived_dictionary_replay
    archive "replay-$round" replay_all_schemes_stable
    verify_replay "$logs/replay-$round.log" > "$logs/replay-$round.windows"
    cmp "$logs/replay-1.windows" "$logs/replay-$round.windows"
    /usr/bin/time -l "$CARGO_TARGET_DIR/release/examples/installed_dictionary_latency" \
        --dict "$LINGXI_ACCURACY_DICT/base.lx" --warmup 10 --samples 100 --init-rounds 3 --page-size 9 \
        > "$logs/all-$round.log" 2> "$logs/rss-$round.log"
    [[ $(grep -c '^INSTDICT_LATENCY_OP ' "$logs/all-$round.log") == 57 ]]
done

verify_archives "$logs"/archive-{1,2,3}.log

# Probe metrics have different units. A full sequence is not a single keystroke.
python3 - "$logs" <<'PY'
import json, pathlib, re, sys
root = pathlib.Path(sys.argv[1])
for run in range(1, 4):
    replay = (root / f'replay-{run}.log').read_text()
    engine = re.findall(r'^ENGINE \w+ domain=\w+ n=[1-9]\d* p99_ns=(\d+)$', replay, re.M)
    if len(engine) != 16 or max(map(int, engine)) > 5_000_000:
        sys.exit(f'replay {run}: incomplete engine measurements or P99 above 5 ms')
    lines = (root / f'all-{run}.log').read_text().splitlines()
    ops = [json.loads(line.split(' ', 1)[1]) for line in lines if line.startswith('INSTDICT_LATENCY_OP ')]
    keys = [op['p95_ns'] for op in ops if op['op'] in ('key_tail_char', 'key_backspace')]
    if len(keys) != 27 or max(keys) > 5_000_000:
        sys.exit(f'probe {run}: incomplete key measurements or P95 above 5 ms')
    print(f'round {run}: max engine P99 {max(map(int, engine))} ns, max FFI key P95 {max(keys)} ns')
PY
