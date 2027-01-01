#!/usr/bin/env bash
# Offline synthetic checks. Do not capture windows here.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p target/ranking
dir=$(mktemp -d "$PWD/target/ranking/gate.XXXXXX")
trap 'rm -rf "$dir"' EXIT
python3 - "$dir" <<'PY'
import json, subprocess, sys
from pathlib import Path

directory = Path(sys.argv[1])
host, visible = [], []
for s in range(2):
    for o in ["horizontal", "vertical"]:
        for key in ["an", "can", "app", "net", "application", "wall", "ok", "haha"] + (
                ["nihao", "shuiguo"] if s == 0 else ["nihc", "uvgo"]):
            host.append(dict(orientation=o, scheme=s, keys=key, warmup_compositions=25, compositions=100,
                             handler_ms=dict(count=100*len(key), p95=5),
                             handler_samples_ms=[5]*(100*len(key)),
                             handler_thread_cpu_samples_ms=[3]*(100*len(key))))
        visible.append(dict(orientation=o, scheme=s, key="n", first="年", samples_ms=[20]*100,
                            window_server_ms=dict(count=100, p95=20)))

def verify(expected):
    a, b = directory / "host", directory / "visible"
    a.write_text(json.dumps(dict(records=host)))
    b.write_text(json.dumps(visible))
    r = subprocess.run(["bash", "apple/Scripts/check-candidate-latency.sh", "--verify", a, b],
                       capture_output=True, text=True)
    if (r.returncode == 0) != expected:
        raise SystemExit("Unexpected gate result " + r.stdout + r.stderr)
    return r.stdout

verify(True)
host[0]["handler_ms"]["p95"] = 5.000167
verify(False)
host[0]["handler_samples_ms"] = [5.000167]*200
if "0/horizontal/an 5.000167" not in verify(False):
    raise SystemExit("Missing over-budget group or rounded to the threshold")
host[0]["handler_samples_ms"] = [5]*200
host[0]["handler_ms"]["p95"] = 5
visible[1]["window_server_ms"]["p95"] = 20.001
visible[1]["samples_ms"] = [20.001]*100
verify(False)
visible[1]["window_server_ms"]["p95"] = 20
verify(False)
visible[1]["samples_ms"] = [20]*100
host[0]["handler_ms"]["count"] -= 1
verify(False)
host[0]["handler_ms"]["count"] += 1
host[0]["handler_samples_ms"] = [5.001]*200
verify(False)
host[0]["handler_samples_ms"] = [5]*200
host[0]["handler_thread_cpu_samples_ms"].pop()
verify(False)
host[0]["handler_thread_cpu_samples_ms"].append(3)
verify(True)
visible.pop()
verify(False)
PY
