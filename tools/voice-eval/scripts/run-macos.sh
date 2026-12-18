#!/usr/bin/env bash
# Runs both forced Apple routes (SpeechTranscriber, DictationTranscriber), fast and realtime.
#
#   LINGXI_VOICE_EVAL_DIR=~/lingxi-voice-eval tools/voice-eval/scripts/run-macos.sh
#
# Writes $LINGXI_VOICE_EVAL_DIR/results/macos-*.jsonl (outside the repo, never committed).
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
package="$(cd "$here/../../apple/macos" && pwd)"
: "${LINGXI_VOICE_EVAL_DIR:?set LINGXI_VOICE_EVAL_DIR to the eval dir outside the repo}"

(cd "$package" && swift build -c release --product lingxi-voice-eval >&2)
bin="$package/.build/release/lingxi-voice-eval"
cd "$here"
python3 -m voice_eval.manifest verify
results="$LINGXI_VOICE_EVAL_DIR/results"
mkdir -p "$results"
list="$results/macos-list.tsv"
python3 -m voice_eval.manifest list >"$list"
for route in speech dictation; do
  for pace in fast realtime; do
    echo "== apple-$route $pace" >&2
    "$bin" --list "$list" --route "$route" --pace "$pace" >"$results/macos-apple-$route-$pace.jsonl"
  done
done
rm -f "$list"
ls -1 "$results"/macos-*.jsonl
