#!/usr/bin/env bash
# Runs both forced Apple routes and, with LINGXI_VOICE_MODEL_DIR, the local helper.
#
#   LINGXI_VOICE_EVAL_DIR=~/lingxi-voice-eval tools/voice-eval/scripts/run-macos.sh
#
# Writes $LINGXI_VOICE_EVAL_DIR/results/macos-*.jsonl (outside the repo, never committed).
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
package="$(cd "$here/../../apple/macos" && pwd)"
: "${LINGXI_VOICE_EVAL_DIR:?set LINGXI_VOICE_EVAL_DIR to the eval dir outside the repo}"

cd "$here"
python3 -m voice_eval.manifest verify
scratch="$package/../../.build/voice-tier"
mkdir -p "$scratch"
if [[ -n ${LINGXI_VOICE_MODEL_DIR:-} ]]; then
  bash "$package/Scripts/build-voice-helper.sh" >&2
fi
swift build --package-path "$package" --cache-path "$scratch/cache" --scratch-path "$scratch/mac" \
  --jobs 2 -c release --product lingxi-voice-eval >&2
bin="$scratch/mac/release/lingxi-voice-eval"
results="$LINGXI_VOICE_EVAL_DIR/results"
mkdir -p "$results"
list=$(mktemp "$results/macos-list.XXXXXX")
trap 'rm -f "$list"' EXIT
python3 -m voice_eval.manifest list >"$list"
outputs=()
for route in speech dictation; do
  for pace in fast realtime; do
    echo "== apple-$route $pace" >&2
    output="$results/macos-apple-$route-$pace.jsonl"
    "$bin" --list "$list" --route "$route" --pace "$pace" >"$output"
    outputs+=("$output")
  done
done
if [[ -n ${LINGXI_VOICE_MODEL_DIR:-} ]]; then
  for pace in fast realtime; do
    echo "== local-x-asr $pace" >&2
    output="$results/macos-local-x-asr-$pace.jsonl"
    "$bin" --list "$list" --route local --pace "$pace" --model-directory "$LINGXI_VOICE_MODEL_DIR" \
      --helper "$package/.build/voice-helper/LingxiVoiceHelper" >"$output"
    outputs+=("$output")
  done
fi
printf '%s\n' "${outputs[@]}"
