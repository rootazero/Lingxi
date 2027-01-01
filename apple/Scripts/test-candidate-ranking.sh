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
for error in zero gap tail scheme; do
    if verify "$dir/$error"; then
        echo "accepted invalid replay: $error" >&2
        exit 1
    fi
done
echo 'verified valid replay and rejected zero tests, missing middle, tail and scheme'
