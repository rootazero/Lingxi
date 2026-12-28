#!/bin/bash
# Shared Apple Cargo gate. Keep the established cross-worktree lock order.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ ${1:-} == --help || $# == 0 ]]; then
    printf '%s\n' 'Usage: cargo-guarded.sh COMMAND [ARG ...]' \
        'Acquires /tmp/lingxi-cargo.lock then /tmp/lingxi-cargo-build.lock.' \
        'Inside both locks: actual vm_stat (free+inactive+speculative)*page_size >=4GiB (2GiB on GitHub runners).' \
        'Low or unreadable memory: refuse without cleanup or starting COMMAND.' \
        'Use for EVERY Cargo child, including fmt. No downloads or automatic target installation.'
    [[ $# != 0 ]] || exit 2
    exit 0
fi
exec /usr/bin/python3 -I - "$SCRIPT_DIR/cargo-memory-guard.sh" "$@" <<'PY'
import fcntl
import subprocess
import sys
from contextlib import ExitStack

with ExitStack() as stack:
    for path in ('/tmp/lingxi-cargo.lock', '/tmp/lingxi-cargo-build.lock'):
        handle = stack.enter_context(open(path, 'a'))
        fcntl.flock(handle, fcntl.LOCK_EX)
    try:
        result = subprocess.run(['bash', *sys.argv[1:]])
    except OSError as error:
        sys.exit(f'Cargo wrapper: {error}')
    sys.exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)
PY
