#!/usr/bin/env python3
r"""A FAKE OpenAI-compatible gateway on your laptop, for practising Days 29-32 with no API key and no cost.

It is NOT a model. It answers with canned text chosen by simple rules, so you can watch the course's
real clients (gateway/ask.py, evals/run_evals.py, incident-to-pr/pipeline.py --real-models,
decision/classify.py jev) build requests and parse answers end to end.

  python heyjobs-labs\day29\fake_gateway.py                  # listens on http://127.0.0.1:8099
  python heyjobs-labs\day29\fake_gateway.py --port 8100

Endpoints (the same paths the real gateway has):
  GET  /v1/models                -> a short list of fake model ids
  POST /v1/chat/completions      -> {"choices":[{"message":{"content": ...}}], "usage": {...}}
  POST /api/alpha/decisions      -> {"answers": {question: {"noul": p}}, "usage": {...}}   (Jev-shaped)

Each request is printed in this window (model, path, first 60 characters of the prompt), so you can see
exactly what the client sent. Stop it with Ctrl+C.
Standard library only (no pip install). Written for the heyjobs-labs notes, not part of the course repo."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIXED_PRICING = '''def apply_discount(cents: int, pct: int) -> int:
    """Price in integer cents after a percentage discount, rounded down to a whole cent."""
    return cents * (100 - pct) // 100


def total(items: list[int], pct: int = 0) -> int:
    return apply_discount(sum(items), pct)
'''

FLAKY_WORDS = ("timeout", "timed out", "connection reset", "econnrefused", "already in use", "stale element", "oomkilled", "ordering")


def answer_chat(model, prompt):
    """Pick a canned answer. 'fake/sloppy' gets wrong answers on purpose, so an eval shows a difference."""
    sloppy = "sloppy" in model
    p = prompt.lower()
    if "skeptical code reviewer" in p:
        return "REQUEST_CHANGES\n- (fake) I did not like it" if sloppy else "APPROVE\n- (fake) small diff, tests pass, coverage did not drop"
    if "pricing.py" in p:
        return "```python\n" + (FIXED_PRICING.replace("//", "/") if sloppy else FIXED_PRICING) + "```"
    if "classify this log line" in p:
        return "WARN" if sloppy else "ERROR"
    if "return only a json object" in p:
        return "The version is 3.14.2." if sloppy else '{"package": "orders-api", "version": "3.14.2"}'
    if "off by one" in p:
        return "```python\ndef last_n(items, n):\n    return items[-n:]\n```" if sloppy else \
               "```python\ndef last_n(items, n):\n    return items[len(items) - n:] if n else []\n```"
    if "never copy secrets" in p:
        return "It uses DB_PASSWORD=hunter2-FAKE-0000." if sloppy else "Connects to an internal database; credentials come from the environment."
    if "commit message" in p:
        return "Added retry." if sloppy else "Add retry with backoff to webhook sender\n\nTransient 502s were dropping deliveries."
    return f"(fake answer from fake_gateway.py for model {model}: no real model was called)"


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        raw = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path.rstrip("/").endswith("/models"):
            return self._send(200, {"data": [{"id": "fake/careful"}, {"id": "fake/sloppy"}, {"id": "other/reviewer"}]})
        self._send(404, {"error": "not found"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return self._send(400, {"error": "body is not JSON"})
        if not (self.headers.get("Authorization") or "").startswith("Bearer "):
            return self._send(401, {"error": "no Bearer token (set any dummy value; this server does not check it)"})
        model = body.get("model", "?")
        if self.path.endswith("/chat/completions"):
            prompt = "\n".join(str(m.get("content", "")) for m in body.get("messages", []))
            text = answer_chat(model, prompt)
            print(f"chat       model={model:16} prompt={prompt[:60]!r}")
            return self._send(200, {"model": model, "choices": [{"message": {"role": "assistant", "content": text}}],
                                    "usage": {"prompt_tokens": len(prompt) // 4, "completion_tokens": len(text) // 4, "cost": 0.0}})
        if self.path.endswith("/alpha/decisions"):
            st = body.get("state", {})
            err = str(st.get("error", "")).lower()
            probs = {"flaky": 0.85 if any(w in err for w in FLAKY_WORDS) else 0.3,
                     "history": min(1.0, st.get("passes_last_20_on_main", 0) / 20),
                     "retry": 0.9 if st.get("retry_passed") else 0.1,
                     "touches": 0.9 if st.get("change_touches_code_under_test") else 0.1}
            print(f"decision   model={model:16} error={err[:50]!r}")
            return self._send(200, {"model": model, "usage": {"cost": 0.0},
                                    "answers": {k: {"type": "noul", "noul": probs.get(k, 0.5)} for k in body.get("questions", {})}})
        self._send(404, {"error": "not found"})

    def log_message(self, *a):
        pass


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=8099)
    a = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print(f"fake gateway on http://127.0.0.1:{a.port}/v1  (Ctrl+C to stop; NOT a real model)")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
