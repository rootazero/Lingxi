#!/usr/bin/env bash
# Build only the recognizer. No model, test audio or runtime downloads in the app.
set -euo pipefail
package="$(cd "$(dirname "$0")/.." && pwd)"
assets="$package/../../.build/voice-assets"
out="$package/.build/voice-helper"
name=sherpa-onnx-v2.0.4-osx-universal2-static-no-tts-lib
header=sherpa-onnx/c-api/c-api.h
mkdir -p "$assets/sherpa-onnx/c-api" "$out"
tmp="$(mktemp -d "$assets/build.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fetch() {
  local path="$assets/$1" url="$2" digest="$3"
  if [[ ! -f "$path" ]]; then
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$url" -o "$tmp/download"
    [[ "$(shasum -a 256 "$tmp/download" | awk '{print $1}')" == "$digest" ]] || exit 1
    mv "$tmp/download" "$path"
  fi
  [[ "$(shasum -a 256 "$path" | awk '{print $1}')" == "$digest" ]] || { echo "SHA-256 mismatch: $1" >&2; exit 1; }
}
fetch "$name.tar.bz2" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/$name.tar.bz2" \
  3e54adae580d3a170d18f200d3fcc24da48de33e82570508343f15f412fbccc2
fetch "$header" "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/$header" \
  584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b
# Compare extracted libraries to the verified archive. Never link globbed cache entries.
python3 -I - "$assets" "$name" "$tmp/libraries" <<'PY'
import hashlib, pathlib, sys, tarfile
root, name, listing = sys.argv[1:]
with tarfile.open(f'{root}/{name}.tar.bz2', 'r|bz2') as archive, open(listing, 'w') as files:
    for member in archive:
        if not member.isfile() or not member.name.endswith('.a'):
            continue
        path = pathlib.Path(root, member.name)
        data = archive.extractfile(member).read()
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        elif hashlib.sha256(path.read_bytes()).digest() != hashlib.sha256(data).digest():
            sys.exit(f'library mismatch: {path.name}')
        print(path, file=files)
PY
libs=()
while IFS= read -r lib; do
  archs=" $(lipo -archs "$lib") "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || exit 1
  libs+=("$lib")
done < "$tmp/libraries"
xcrun clang++ -std=c++17 -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=26.0 \
  -I"$assets" "$package/VoiceHelper/main.cpp" "${libs[@]}" -Wl,-dead_strip \
  -framework Foundation -framework Accelerate -framework CoreML -framework CoreAudio -framework AudioToolbox \
  -o "$tmp/LingxiVoiceHelper"
mv "$tmp/LingxiVoiceHelper" "$out/LingxiVoiceHelper"
