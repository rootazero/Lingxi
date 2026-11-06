#!/bin/bash
# Repository-local version of the established dual-wrap; no /tmp script setup.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ ${1:-} == --help || $# == 0 ]]; then
    printf '%s\n' 'Usage: cargo-guarded.sh COMMAND [ARG ...]' \
        'Acquires /tmp/lingxi-cargo.lock then /tmp/lingxi-cargo-build.lock.' \
        'Inside both locks: actual vm_stat (free+inactive+speculative)*page_size >=4GiB.' \
        'Low memory: purge or sudo -n purge, then recheck; otherwise refuse.' \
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
