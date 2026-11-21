#!/bin/bash
set -euo pipefail
MACOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$MACOS_DIR/TranslationHelper"
python3 - "$MACOS_DIR" <<'PY'
from pathlib import Path
import hashlib,json,subprocess,sys,tarfile,os,shutil
root=Path(sys.argv[1]); lock=json.loads((root/'Runtime/llama-runtime.lock.json').read_text())
commit=lock['commit']
if len(commit)!=40 or any(c not in '0123456789abcdef' for c in commit): raise SystemExit('Runtime commit must be a full SHA')
build=root/'TranslationHelper/.build'; build.mkdir(parents=True,exist_ok=True)
archive=build/'llama-source.tar.gz'; source=build/('llama.cpp-'+commit); native=build/'llama-build'
if not archive.exists(): subprocess.run(['curl','--fail','--location','--retry','2','https://codeload.github.com/ggml-org/llama.cpp/tar.gz/'+commit,'-o',str(archive)],check=True)
with archive.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
if digest!=lock['archive_sha256']: raise SystemExit('llama.cpp archive checksum mismatch')
if not source.exists():
 with tarfile.open(archive) as t:t.extractall(build,filter='data')
ccache = 'ON' if shutil.which('ccache') else 'OFF'
subprocess.run(['cmake','-S',str(source),'-B',str(native),'-DCMAKE_BUILD_TYPE=Release','-DBUILD_SHARED_LIBS=OFF',f'-DGGML_CCACHE={ccache}','-DGGML_METAL=OFF','-DGGML_ACCELERATE=ON','-DGGML_BLAS=ON','-DLLAMA_BUILD_APP=OFF','-DLLAMA_BUILD_COMMON=OFF','-DLLAMA_OPENSSL=OFF','-DLLAMA_BUILD_TESTS=OFF','-DLLAMA_BUILD_EXAMPLES=OFF','-DLLAMA_BUILD_TOOLS=OFF','-DLLAMA_BUILD_SERVER=OFF','-DLLAMA_CURL=OFF','-DCMAKE_OSX_DEPLOYMENT_TARGET=26.0'],check=True)
subprocess.run(['cmake','--build',str(native),'--config','Release','-j','2'],check=True)
env=os.environ.copy(); env['HYMT_LLAMA_SOURCE']=str(source);env['HYMT_LLAMA_BUILD']=str(native)
subprocess.run(['swift','build','--package-path',str(root/'TranslationHelper'),'-c','release','--product','LingxiTranslationHelper'],env=env,check=True)
binary=build/'release/LingxiTranslationHelper'
with binary.open('rb') as f: helper_hash=hashlib.file_digest(f,'sha256').hexdigest()
(build/'build-receipt.json').write_text(json.dumps({'commit':commit,'archive_sha256':digest,'helper_sha256':helper_hash,'binary':str(binary)},indent=2)+'\n')
print('Built pinned helper:',binary)
PY
