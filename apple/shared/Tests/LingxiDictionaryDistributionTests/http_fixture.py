"""Real local HTTP fixture for Swift distribution tests; no external network."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sys
import time

root = Path(sys.argv[1])
manifest = json.loads((root / "release/manifest.json").read_text())
mode = sys.argv[2] if len(sys.argv) > 2 else "normal"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        origin = f"http://127.0.0.1:{self.server.server_port}"
        etag = f'"{manifest["release_id"]}"'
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
            channel = {"schema_version": 1, "withdrawn_release_ids": [], "releases": [
                dict(series="lx1", release_id=manifest["release_id"], capabilities=manifest["capabilities"],
                     manifest_url=f"{origin}/manifest.json", manifest_sha256=hashlib.sha256(body).hexdigest())]}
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
            if mode == "bad-file" and self.path == "/base.lx":
                body = b"corrupt"
        self.send_response(200)
        if self.path == "/channel.json":
            self.send_header("ETag", etag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
