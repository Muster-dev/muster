"""Minimal Fleet Cloud dashboard API for tests: /api/activity + /api/alerts/test.

Usage: mock_activity.py PORT LOGFILE
MODE env: ok (default) | pro (402 everywhere) | missing (404) | error (500)
          | nochannels (alerts/test → 422 no_channels)
Every request is appended to LOGFILE as one JSON line:
  {"method", "path", "auth", "client", "content_type", "body"}
"""
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1])
LOG = sys.argv[2]
EVENTS = []


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def record(self, body):
        with open(LOG, "a") as f:
            f.write(json.dumps({
                "method": self.command, "path": self.path,
                "auth": self.headers.get("Authorization", ""),
                "client": self.headers.get("X-Muster-Client", ""),
                "content_type": self.headers.get("Content-Type", ""),
                "body": body,
            }) + "\n")

    def mode_reply(self):
        mode = os.environ.get("MODE", "ok")
        if mode == "pro":
            self.send(402, {"error": "pro_required", "upgrade_url": "https://cloud.example.test/billing"})
            return True
        if mode == "missing":
            self.send(404, {"error": "not_found"})
            return True
        if mode == "error":
            self.send(500, {"error": "internal"})
            return True
        if self.headers.get("Authorization", "") != "Bearer mst_cli_testtoken123":
            self.send(401, {"error": "unauthorized"})
            return True
        return False

    def do_GET(self):
        self.record(None)
        if self.path == "/healthz":
            return self.send(200, {"status": "ok"})
        if self.mode_reply():
            return
        if self.path.startswith("/api/activity"):
            return self.send(200, {"events": list(reversed(EVENTS)), "next_cursor": None})
        self.send(404, {})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {"_raw": raw.decode("utf-8", "replace")}
        self.record(body)
        if self.mode_reply():
            return
        if self.path == "/api/activity":
            EVENTS.append(body)
            return self.send(202, {"ok": True, "id": body.get("id")})
        if self.path == "/api/alerts/test":
            if os.environ.get("MODE") == "nochannels":
                return self.send(422, {"error": "no_channels"})
            return self.send(200, {"ok": True, "channels": [
                {"type": "slack", "name": "#deploys", "ok": True},
                {"type": "email", "name": "ops@example.test", "ok": False, "error": "bounced"}]})
        self.send(404, {})


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
