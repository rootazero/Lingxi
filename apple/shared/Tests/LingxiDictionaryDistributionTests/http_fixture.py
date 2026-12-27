"""Real local HTTP fixture for Swift distribution tests; no external network."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sys
import threading
import time

root = Path(sys.argv[1])
mode = sys.argv[2] if len(sys.argv) > 2 else "normal"
# Optional control directory: requests.log records every GET, hold/<name> blocks that
# response while it exists, and fail/<name> holds "<corrupt|interrupt|stall> [requests to pass first]".
# A stalled response stops halfway until that file is removed. "busy <n> [seconds]" instead answers
# the first n requests with 503 and that Retry-After (default 0).
control = Path(sys.argv[3]) if len(sys.argv) > 3 else None
served = {}
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def injected(self, name):
        """Records the request, waits while it is held, and returns the failure to inject."""
        if control is None:
            return None
        with lock:
            served[name] = served.get(name, 0) + 1
            count = served[name]
            with (control / "requests.log").open("a") as log:
                log.write(name + "\n")
        deadline = time.monotonic() + 30
        while (control / "hold" / name).exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        rule = control / "fail" / name
        if not rule.is_file():
            return None
        kind, *passing = rule.read_text().split()
        if kind == "busy":
            return rule.read_text() if count <= int(passing[0]) else None
        return kind if count > int(passing[0] if passing else 0) else None

    def do_GET(self):
        failure = self.injected(self.path.removeprefix("/"))
        if failure and failure.startswith("busy"):
            self.send_response(503)
            self.send_header("Retry-After", (failure.split() + ["0"])[2])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        # Reloaded per request so a test can publish another release mid-run.
        manifest = json.loads((root / "release/manifest.json").read_text())
        origin = f"http://127.0.0.1:{self.server.server_port}"
        # Optional list of withdrawn IDs. A withdrawn release is no longer offered.
        listed = root / "withdrawn.json"
        withdrawn = json.loads(listed.read_text()) if listed.is_file() else []
        etag = f'"{"-".join([manifest["release_id"], *withdrawn])}"'
        if mode == "slow" and self.path == "/channel.json":
            time.sleep(0.3)
        updated = {**manifest, "resources": [{**r, "url": f"{origin}/{r['filename']}"} for r in manifest["resources"]]}
        body = json.dumps(updated).encode()
        if mode == "oversize-manifest":
            body = body.ljust(256 * 1024 + 1, b" ")
        if self.path == "/channel.json":
            if self.headers.get("If-None-Match") == etag:
                self.send_response(304)
                self.end_headers()
                return
            if mode == "rate-limit":
                self.send_response(429)
                self.send_header("Retry-After", "3600")
                self.end_headers()
                return
            channel = {"schema_version": 1, "withdrawn_release_ids": withdrawn, "releases": [
                dict(series="lx1", release_id=manifest["release_id"], capabilities=manifest["capabilities"],
                     manifest_url=f"{origin}/manifest.json", manifest_sha256=hashlib.sha256(body).hexdigest())]
                if manifest["release_id"] not in withdrawn else []}
            body = json.dumps(channel).encode()
        elif self.path == "/manifest.json":
            if mode == "bad-manifest":
                body = b'{}'
        else:
            path = root / "release" / self.path.removeprefix("/")
            if path.parent != root / "release" or not path.is_file():
                self.send_error(404)
                return
            body = path.read_bytes()
            if (mode == "bad-file" and self.path == "/base.lx") or failure == "corrupt":
                body = b"corrupt"
        self.send_response(200)
        if self.path == "/channel.json":
            self.send_header("ETag", etag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        half = len(body) // 2
        self.wfile.write(body[:half] if failure in ("interrupt", "stall") else body)
        if failure == "stall":
            rule = control / "fail" / self.path.removeprefix("/")
            deadline = time.monotonic() + 30
            while rule.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.wfile.write(body[half:])


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
