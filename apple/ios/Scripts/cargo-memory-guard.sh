#!/bin/bash
# Adapted unchanged memory policy from the established /tmp/lingxi-cargo-guard.sh.
# Internal entry: cargo-guarded.sh holds BOTH shared locks before calling this.
set -euo pipefail

available_bytes() {
    vm_stat | /usr/bin/python3 -I -c '
import re, sys
text = sys.stdin.read()
page = re.search(r"page size of (\d+) bytes", text)
counts = [re.search(r"^Pages " + kind + r":\s*(\d+)\.", text, re.M)
          for kind in ("free", "inactive", "speculative")]
if page is None or any(value is None for value in counts):
    sys.exit("Cargo memory guard: cannot parse vm_stat; refusing command")
print(int(page.group(1)) * sum(int(value.group(1)) for value in counts))
'
}

minimum_bytes=$((4 * 1024 * 1024 * 1024))
bytes=$(available_bytes) || exit 1
if ((bytes < minimum_bytes)); then
    # No password prompt, data deletion, or application termination.
    purge >/dev/null 2>&1 || sudo -n purge >/dev/null 2>&1 || true
    bytes=$(available_bytes) || exit 1
fi
if ((bytes < minimum_bytes)); then
    printf 'Cargo memory guard: 4 GiB minimum not met (%s bytes available); command not run\n' "$bytes" >&2
    exit 1
fi
if (($#)); then
    exec "$@"
fi
