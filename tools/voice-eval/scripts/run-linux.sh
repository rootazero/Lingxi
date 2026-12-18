#!/usr/bin/env bash
# Runs the Linux sherpa-onnx candidates over the manifest on this host.
#
#   LINGXI_VOICE_EVAL_DIR=~/lingxi-voice-eval-20261218 \
#   LINGXI_VOICE_BIN=.../target/release/lingxi-voice \
#   tools/voice-eval/scripts/run-linux.sh
#
# Writes $LINGXI_VOICE_EVAL_DIR/results/linux-*.jsonl (outside the repo, never committed).
# Variants: 960 ms greedy / beam / beam+hotwords, each fast and realtime; 480 ms greedy too
# when that model is installed. Hotwords are the corpus entities of the dev and names items.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
: "${LINGXI_VOICE_EVAL_DIR:?set LINGXI_VOICE_EVAL_DIR to the eval dir outside the repo}"
bin="${LINGXI_VOICE_BIN:?set LINGXI_VOICE_BIN to the lingxi-voice binary}"
models="${LINGXI_VOICE_MODELS:-$HOME/.local/share/Lingxi/voice/models}"
model960="$(find "$models" -maxdepth 1 -type d -name '*960ms*' | head -n1)"
model480="$(find "$models" -maxdepth 1 -type d -name '*480ms*' | head -n1)"
[ -n "$model960" ] || { echo "no 960ms model under $models" >&2; exit 1; }

cd "$here"
python3 -m voice_eval.manifest verify
results="$LINGXI_VOICE_EVAL_DIR/results"
mkdir -p "$results"
list="$results/linux-list.tsv"
python3 -m voice_eval.manifest list >"$list"
hotwords="$results/linux-hotwords.txt"
python3 - >"$hotwords" <<'EOF'
from voice_eval import corpus
seen = []
for item in corpus.load():
    if item.category in ("dev", "names"):
        seen += [e for e in item.entities if e not in seen]
print("\n".join(seen))
EOF

run() { # name model decoding pace [hotwords]
  local name="$1" model="$2" decoding="$3" pace="$4"
  shift 4
  echo "== $name $pace" >&2
  "$bin" transcribe --list "$list" --model "$model" --decoding "$decoding" --pace "$pace" \
    --name "$name" "$@" >"$results/linux-$name-$pace.jsonl"
}

for pace in fast realtime; do
  run sherpa-960-greedy "$model960" greedy "$pace"
  run sherpa-960-beam "$model960" beam "$pace"
  run sherpa-960-beam-hotwords "$model960" beam "$pace" --hotwords "$hotwords"
  if [ -n "$model480" ]; then
    run sherpa-480-greedy "$model480" greedy "$pace"
  fi
done
rm -f "$list" "$hotwords"
ls -1 "$results"/linux-*.jsonl
