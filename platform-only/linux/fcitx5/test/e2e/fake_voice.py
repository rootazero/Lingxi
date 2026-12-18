#!/usr/bin/env python3
"""Scripted stand-in for `lingxi-voice serve` that pins down protocol races deterministically.

Follows the real helper's numbering (each accepted `start` opens session n+1). It answers a
start with `listening` only after LISTEN_DELAY, so the host can still release the key while
the session is starting, and it holds back the `cancelled` answer to a cancel until the next
`start` arrives, so the host sees the abandoned session's terminal event after it has already
started a new one. `stop` answers with the final text "第N段" for session N."""

import json
import os
import select
import sys
import time

LISTEN_DELAY = 0.3


def emit(event, session, **fields):
    print(json.dumps({"event": event, "session": session, **fields}, ensure_ascii=False), flush=True)


def lines():
    """Yields stdin lines, or None when a listen deadline passes first."""
    buffer = b""
    while True:
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            yield line.decode()
        timeout = max(0.0, pending[0] - time.monotonic()) if pending else None
        if not select.select([0], [], [], timeout)[0]:
            yield None
            continue
        chunk = os.read(0, 4096)
        if not chunk:
            return
        buffer += chunk


if len(sys.argv) < 2 or sys.argv[1] != "serve":
    sys.exit("usage: fake_voice.py serve")
print(json.dumps({"event": "ready", "model": "fake"}), flush=True)
session = 0
held = None
pending = None  # (deadline, session) of a start not yet answered with `listening`
for line in lines():
    if line is None:
        emit("listening", pending[1])
        emit("partial", pending[1], text="第")
        pending = None
        continue
    cmd = json.loads(line)["cmd"]
    if cmd == "start":
        if held is not None:
            emit("cancelled", held)
            held = None
        session += 1
        pending = (time.monotonic() + LISTEN_DELAY, session)
    elif cmd == "stop":
        emit("recognizing", session)
        emit("final", session, text=f"第{session}段", audio_ms=1000)
    elif cmd == "cancel":
        pending = None
        held = session
    elif cmd == "quit":
        break
