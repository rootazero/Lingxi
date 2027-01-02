#!/usr/bin/env bash
# Make a local test transfer only. Never put this archive in a distribution.
set -euo pipefail
umask 077
resources=$(cd "${1:?pass the main checkout containing the five resources}" && pwd -P)
cd "$(dirname "$0")/../../../.."
commit=$(git rev-parse HEAD)
id=$(python3 -c 'import secrets; print(secrets.token_hex(6))')
out="$PWD/.superpowers/sdd/2027-01-02-windows-foreground/lx$id"
mkdir -p "$(dirname "$out")"
mkdir "$out" "$out/src"
trap 'rm -rf -- "$out/src"' EXIT
export TMPDIR="$out" COPYFILE_DISABLE=1 LC_ALL=C
git archive "$commit" Cargo.toml Cargo.lock core/{crates,tools/lx-build,assets,dictionaries.toml} \
    apple/Scripts/{cargo-guarded,cargo-memory-guard,check-candidate-ranking,test-candidate-ranking,check-candidate-latency,test-candidate-latency}.sh \
    platform-only/{windows,dictionaries} nsh/{shared,desktop} ':(exclude)nsh/desktop/Explorer.acceptance.tsx' \
    | tar -xf - -C "$out/src"
cd "$out/src"
test ! -e nsh/desktop/Explorer.acceptance.tsx
test -f nsh/desktop/Keyboard.acceptance.tsx
test -z "$(find . -type l -print -quit)"
mkdir -p core/data/out
cp "$resources"/target/releases/2026.12.27.1/{base,domain}.lx "$resources"/core/data/out/{english-words,emoji-annotations,aux-strokes}.tsv core/data/out/
shasum -a 256 --check --status <<'HASHES'
2d51d57ba6adc321a0d1dd1d989e9576d79740df2f298564182d2b8ed712b103  core/data/out/base.lx
1943355fc36172b24d3278264e46f800906b6a71db7a7f91897a1b56fce26161  core/data/out/domain.lx
561c5a11be9c0632c0644746d8dd4c971bdcddd98033e275b11ce7a27c9290b4  core/data/out/english-words.tsv
4393dd389a52188c9b417d912867c0e15d13c0cf2c7e781cc89fd476d3ea9fd7  core/data/out/emoji-annotations.tsv
a4d1f2e5bd6534905625eab7e3812bf637e6448f4bb45615487c3add0acfd081  core/data/out/aux-strokes.tsv
HASHES
find . -type f -print0 | xargs -0 shasum -a 256 | sort > ../manifest.txt
printf '%s\n' "$id" "$commit" > ../origin.txt
tar -cf ../src.tar .
cd ..
shasum -a 256 origin.txt manifest.txt src.tar > SHA256SUMS
printf '%s\n' "$out"
