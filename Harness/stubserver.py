#!/usr/bin/env python3
"""A tiny OpenAI-compatible stub for Harness/servertest.swift. Usage: stubserver.py [port]; the API key is "secret"."""
import json, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def ok(self):
        if self.headers.get("Authorization") == "Bearer secret": return True
        self.reply(401, {"error": {"message": "bad key"}}); return False
    def reply(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if not self.ok(): return
        if self.path == "/v1/models": self.reply(200, {"data": [{"id": "stub-small"}, {"id": "stub-large"}]})
        else: self.reply(404, {"error": "not found"})
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if not self.ok(): return
        if self.path != "/v1/chat/completions": return self.reply(404, {"error": "not found"})
        msgs = req["messages"]
        if req["model"] == "stub-broken": return self.reply(400, {"error": {"message": "the request exceeds the available context size"}})
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
        def send(delta, finish=None, usage=None):
            o = {"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            if usage: o = {"choices": [], "usage": usage}
            self.wfile.write(("data: " + json.dumps(o) + "\n\n").encode()); self.wfile.flush()
        if msgs[-1]["role"] == "tool":
            assert msgs[-1].get("tool_call_id") == msgs[-2]["tool_calls"][0]["id"], "tool result must answer the call"
            for w in ["18% of 2340 ", "is ", msgs[-1]["content"], "."]: send({"content": w})
            send({}, "stop")
        elif req.get("tools"):
            send({"reasoning_content": "I should use the calculator."})
            send({"tool_calls": [{"index": 0, "id": "c1", "type": "function", "function": {"name": "calculate", "arguments": ""}}]})
            for part in ['{"expres', 'sion": "2340', '*0.18"}']: send({"tool_calls": [{"index": 0, "function": {"arguments": part}}]})
            send({}, "tool_calls")
        elif "slow" in msgs[-1]["content"]:
            for i in range(200): send({"content": "word%d " % i}); time.sleep(0.05)
            send({}, "stop")
        else:
            sysmsg = msgs[0]["content"] if msgs[0]["role"] == "system" else ""
            for w in ["Hello ", "from ", "the stub. ", "System: " + sysmsg]: send({"content": w})
            send({}, "stop")
        send(None, usage={"prompt_tokens": 42, "completion_tokens": 7})
        self.wfile.write(b"data: [DONE]\n\n")

HTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 8177), H).serve_forever()
