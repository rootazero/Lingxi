#!/usr/bin/env bash
# Exercise the replay log gate without requiring the release dictionary.
set -euo pipefail
dir=$(mktemp -d "${TMPDIR:?}/ranking-gate.XXXXXX")
trap 'rm -rf "$dir"' EXIT
verify() { bash apple/Scripts/check-candidate-ranking.sh --verify-replay "$1"; }
for domain in 0 1; do
    for scheme in {0..7}; do
        echo "RANK $domain $scheme 100 7 0:3,3:3,6:1 0123456789abcdef"
    done
done > "$dir/rows"
printf 'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out\n' >> "$dir/rows"
verify "$dir/rows" > /dev/null
sed 's/1 passed/0 passed/' "$dir/rows" > "$dir/zero"
sed '1s/3:3,//' "$dir/rows" > "$dir/gap"
sed '1s/,6:1//' "$dir/rows" > "$dir/tail"
sed '1d' "$dir/rows" > "$dir/scheme"
reject() {
    local expected=$1
    shift
    if "$@" > "$dir/output" 2> "$dir/error"; then
        echo "accepted invalid replay, expected $expected" >&2
        exit 1
    fi
    if ! grep -Fxq "$expected" "$dir/error"; then
        cat "$dir/error" >&2
        echo "missing diagnostic: $expected" >&2
        exit 1
    fi
    echo "rejected: $expected"
}
reject 'expected exactly one executed replay' verify "$dir/zero"
reject 'invalid window (0, 0) at 3' verify "$dir/gap"
reject 'incomplete pagination (0, 0)' verify "$dir/tail"
reject 'missing replay configuration' verify "$dir/scheme"

python3 - "$dir" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
for variant in ('first', 'second', 'third', 'duplicate', 'missing', 'rank', 'key', 'gap', 'difference'):
    with (root / variant).open('w') as log:
        for n in range(104):
            if n == 0 and variant == 'missing':
                continue
            row = dict(case=str(n // 8), mode=str(n % 2), scheme=str(n // 2 % 2), dictionary=str(n // 4 % 2),
                       visited=4, page_starts=[0, 3], first_difference=None, rank=2,
                       keys=[dict(key=1, ns=n + len(variant), rank_on_page=2)])
            if n == 1:
                if variant == 'duplicate': row['mode'] = '0'
                if variant == 'rank': row['rank'] = 3
                if variant == 'key': row['keys'][0]['rank_on_page'] = 3
                if variant == 'gap': row['page_starts'] = [0]
                if variant == 'difference': row['first_difference'] = 1
            print('ACCURACY', json.dumps(row), file=log)
        print('test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out', file=log)
PY
archives() { bash apple/Scripts/check-candidate-ranking.sh --verify-archives "$dir/first" "$dir/$1" "$dir/third"; }
archives second
reject 'archive 2: duplicate configuration' archives duplicate
reject 'archive 2: expected 104 configurations' archives missing
reject 'archive 2: order changed or page missing' archives gap
reject 'archive 2: order changed or page missing' archives difference
reject "archive 2: record differs for ('0', '1', '0', '0')" archives rank
reject "archive 2: record differs for ('0', '1', '0', '0')" archives key
