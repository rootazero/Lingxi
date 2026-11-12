#!/usr/bin/env bash
# 构建/验证器共享的本地发布身份。仅 source，不提供登记 receipt 的命令行入口。
# receipt 是本机流水线记录，不是防御同一用户改写 .git 的密码学信任根。
RELEASE_GATE_VERSION="lingxi.release-gate/1"
RELEASE_CARGO_COMMAND="cargo build -p ffi --release --locked --offline --target-dir core/target"
RELEASE_APPLE_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../Scripts" && pwd)"
RELEASE_WRAPPER="${RELEASE_APPLE_SCRIPTS}/cargo-guarded.sh"
RELEASE_GUARD="${RELEASE_APPLE_SCRIPTS}/cargo-memory-guard.sh"

release_sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
release_dirty_status() { git -C "$1" status --porcelain --untracked-files=all --ignore-submodules=none; }
release_receipt_dir() { printf '%s/lingxi-release-receipts\n' "$(git -C "$1" rev-parse --absolute-git-dir)"; }

# 对整棵工作树的 tracked/untracked 文件内容取指纹（包括 Scripts、docs/spec/decision）。
# 忽略的 target/.build/dist/data 不作为源码；入包的 seed/NOTICE 另由 manifest 校验。
# NUL 路径分隔，避免空格/换行文件名逃过门禁；不依赖 mtime。
release_source_fingerprint() {
  python3 - "$1" <<'PY'
import hashlib, os, stat, subprocess, sys
root = sys.argv[1]
def git(*args):
    return subprocess.check_output(['git', '-C', root, *args])
h = hashlib.sha256()
for value in [git('rev-parse', 'HEAD'), git('rev-parse', 'HEAD^{tree}'),
              git('status', '--porcelain=v1', '-z', '--untracked-files=all', '--ignore-submodules=none')]:
    h.update(value + b'\0')
paths = set(git('ls-files', '-z', '--cached', '--others', '--exclude-standard').split(b'\0'))
for path in sorted(paths - {b''}):
    full = os.path.join(os.fsencode(root), path)
    h.update(path + b'\0')
    try:
        mode = os.lstat(full).st_mode
    except FileNotFoundError:
        h.update(b'deleted\0')
        continue
    h.update(str(stat.S_IMODE(mode)).encode() + b'\0')
    if stat.S_ISLNK(mode):
        h.update(b'link\0' + os.readlink(full) + b'\0')
    elif stat.S_ISREG(mode):
        with open(full, 'rb') as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b''):
                h.update(chunk)
        h.update(b'\0')
    else:
        raise SystemExit('unsupported release input: ' + os.fsdecode(path))
print(h.hexdigest())
PY
}
