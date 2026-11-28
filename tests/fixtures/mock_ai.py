"""Mock AI providers for `muster ask --provider` tests.

Speaks three wire formats on one port:
  POST /v1/messages         Anthropic Messages API (SSE)
  POST /v1/chat/completions OpenAI Chat Completions (SSE)  (base URL .../v1)
  POST /api/chat            Ollama native chat (NDJSON)

The turn is derived from the request: number of assistant messages so far.
MODE env:
  normal    turn 1: text + muster_status + muster_logs(api)   (reads)
            turn 2: muster_rollback(api)                       (action)
            turn 3: final text;  later user messages: "Follow-up answer."
  badtools  turn 1: unknown tool, unknown service, shell metachars, then end
  trunc     (anthropic) turn 1: tool_use with cut-off JSON + max_tokens, then end
  401 | 404 | 400   that HTTP error with a provider-style JSON body
  429once   first request 429 (retry-after: 0), then normal
  500       every request 503
  dropped   stream ends without a stop event
Every request is appended to $LOG as {"path","auth","xkey","version","client","body"}.
"""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE = os.environ.get("MODE", "normal")
LOG = os.environ.get("LOG", "/dev/null")
state = {"n": 0}


def sse(obj):
    return ("data: " + json.dumps(obj) + "\n\n").encode()


def turn_of(body):
    return sum(1 for m in body.get("messages", []) if m.get("role") == "assistant")


def plan(body):
    """[(kind, payload)] for this turn: ("text", s) / ("tool", (id, name, input)) and a stop."""
    t = turn_of(body)
    if MODE == "badtools":
        if t == 0:
            return [("tool", ("b1", "rm_rf", {})),
                    ("tool", ("b2", "muster_logs", {"service": "nope"})),
                    ("tool", ("b3", "muster_rollback", {"service": "api; rm -rf /"}))], "tool"
        return [("text", "ok")], "end"
    if MODE == "trunc":
        if t == 0:
            return [("badtool", ("t1", "muster_logs", '{"service": "ap'))], "max"
        return [("text", "ok")], "end"
    if t == 0:
        return [("text", "Let me check the **status** first.\n"),
                ("tool", ("tu_status", "muster_status", {})),
                ("tool", ("tu_logs", "muster_logs", {"service": "api", "lines": 20}))], "tool"
    if t == 1:
        return [("text", "The deploy failed. I'll roll it back.\n"),
                ("tool", ("tu_rb", "muster_rollback", {"service": "api"}))], "tool"
    if t == 2:
        return [("text", "Done:\n- Rolled back api\n")], "end"
    return [("text", "Follow-up answer.")], "end"


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *a):
        pass

    def send_json(self, code, obj, headers=None):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def start_stream(self, ctype):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.end_headers()

    def w(self, b):
        self.wfile.write(b)
        self.wfile.flush()

    def do_GET(self):
        if self.path == "/healthz":
            return self.send_json(200, {"ok": True})
        self.send_json(404, {})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw or b"{}")
        with open(LOG, "a") as f:
            f.write(json.dumps({"path": self.path,
                                "auth": self.headers.get("Authorization", ""),
                                "xkey": self.headers.get("x-api-key", ""),
                                "version": self.headers.get("anthropic-version", ""),
                                "client": self.headers.get("X-Muster-Client", ""),
                                "body": body}) + "\n")
        state["n"] += 1
        if MODE == "401":
            return self.send_json(401, {"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}})
        if MODE == "404":
            if self.path == "/api/chat":
                return self.send_json(404, {"error": "model \"%s\" not found, try pulling it first" % body.get("model")})
            return self.send_json(404, {"error": {"message": "The model does not exist", "type": "invalid_request_error"}})
        if MODE == "400":
            return self.send_json(400, {"error": {"message": "context length exceeded", "type": "invalid_request_error"}})
        if MODE == "500":
            return self.send_json(503, {"error": {"message": "overloaded"}})
        if MODE == "429once" and state["n"] == 1:
            return self.send_json(429, {"error": {"message": "rate limited"}}, {"retry-after": "0"})

        items, stop = plan(body)
        if self.path == "/v1/messages":
            return self.anthropic(items, stop)
        if self.path == "/v1/chat/completions":
            return self.openai(items, stop)
        if self.path == "/api/chat":
            return self.ollama(items, stop)
        self.send_json(404, {"error": "no route"})

    def anthropic(self, items, stop):
        self.start_stream("text/event-stream")
        self.w(sse({"type": "message_start", "message": {"id": "msg_1", "type": "message", "role": "assistant", "content": [],
                                                         "usage": {"input_tokens": 50, "output_tokens": 1, "cache_read_input_tokens": 7}}}))
        # Thinking block with a signature (must be echoed back unchanged)
        self.w(sse({"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}}))
        self.w(sse({"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "sig123"}}))
        self.w(sse({"type": "content_block_stop", "index": 0}))
        i = 1
        for kind, p in items:
            if kind == "text":
                self.w(sse({"type": "content_block_start", "index": i, "content_block": {"type": "text", "text": ""}}))
                half = len(p) // 2
                for part in (p[:half], p[half:]):
                    self.w(sse({"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": part}}))
            else:
                tid, name, inp = p
                js = inp if kind == "badtool" else json.dumps(inp)
                self.w(sse({"type": "content_block_start", "index": i, "content_block": {"type": "tool_use", "id": tid, "name": name, "input": {}}}))
                for k in range(0, len(js), 5):
                    self.w(sse({"type": "content_block_delta", "index": i, "delta": {"type": "input_json_delta", "partial_json": js[k:k + 5]}}))
            self.w(sse({"type": "content_block_stop", "index": i}))
            i += 1
        if MODE == "dropped":
            return
        reason = {"tool": "tool_use", "end": "end_turn", "max": "max_tokens"}[stop]
        self.w(sse({"type": "message_delta", "delta": {"stop_reason": reason}, "usage": {"output_tokens": 42}}))
        self.w(sse({"type": "message_stop"}))

    def openai(self, items, stop):
        self.start_stream("text/event-stream")
        idx = 0
        for kind, p in items:
            if kind == "text":
                for part in (p[:3], p[3:]):
                    self.w(sse({"choices": [{"index": 0, "delta": {"content": part}, "finish_reason": None}]}))
            else:
                tid, name, inp = p
                args = json.dumps(inp)
                self.w(sse({"choices": [{"index": 0, "delta": {"tool_calls": [
                    {"index": idx, "id": tid, "type": "function", "function": {"name": name, "arguments": ""}}]}, "finish_reason": None}]}))
                for k in range(0, len(args), 4):
                    self.w(sse({"choices": [{"index": 0, "delta": {"tool_calls": [
                        {"index": idx, "function": {"arguments": args[k:k + 4]}}]}, "finish_reason": None}]}))
                idx += 1
        if MODE == "dropped":
            return
        fr = {"tool": "tool_calls", "end": "stop", "max": "length"}[stop]
        self.w(sse({"choices": [{"index": 0, "delta": {}, "finish_reason": fr}]}))
        self.w(sse({"choices": [], "usage": {"prompt_tokens": 60, "completion_tokens": 30}}))
        self.w(b"data: [DONE]\n\n")

    def ollama(self, items, stop):
        self.start_stream("application/x-ndjson")
        calls = []
        for kind, p in items:
            if kind == "text":
                for part in (p[:4], p[4:]):
                    self.w((json.dumps({"message": {"role": "assistant", "content": part}, "done": False}) + "\n").encode())
            else:
                tid, name, inp = p
                calls.append({"function": {"name": name, "arguments": inp}})
        if calls:
            self.w((json.dumps({"message": {"role": "assistant", "content": "", "tool_calls": calls}, "done": False}) + "\n").encode())
        if MODE == "dropped":
            return
        self.w((json.dumps({"message": {"role": "assistant", "content": ""}, "done": True, "done_reason": "stop",
                            "prompt_eval_count": 70, "eval_count": 20}) + "\n").encode())


PORT = int(sys.argv[1])
HTTPServer(("127.0.0.1", PORT), H).serve_forever()
