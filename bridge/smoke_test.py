#!/usr/bin/env python3
"""Self-contained smoke test for glasses_bridge (no secrets, no outbound calls).

Starts the real BridgeHandler on PORT (default 8799) in a background thread with
secrets forcibly cleared, exercises the endpoints over real HTTP, then shuts down.
Never contacts xAI or the agent webhook (all keyed endpoints short-circuit to 503).
Brain routing is checked with glasses_bridge._post_json stubbed out (captured, not sent).

  python3 bridge/smoke_test.py [port]
"""

from __future__ import annotations

import json
import os
import tempfile
import sys
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import glasses_bridge as gb  # noqa: E402

port = int(sys.argv[1]) if len(sys.argv) > 1 else 8799

# Force a secret-free configuration regardless of .env / environment.
gb.CONFIG.xai_api_key = ""
gb.CONFIG.webhook_secret = ""
gb.CONFIG.bridge_token = ""
gb.CONFIG.webhook_url = "http://127.0.0.1:9/never-called"
gb.CONFIG.port = port

server = ThreadingHTTPServer(("0.0.0.0", port), gb.BridgeHandler)
server.daemon_threads = True
t = threading.Thread(target=server.serve_forever, daemon=True)
t.start()

base = f"http://127.0.0.1:{port}"
failures = 0


def call(method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def check(name: str, cond: bool, detail: object) -> None:
    global failures
    print(f"[{'PASS' if cond else 'FAIL'}] {name}: {json.dumps(detail, ensure_ascii=False)}")
    if not cond:
        failures += 1


try:
    s, j = call("GET", "/health")
    check(
        "GET /health -> 200",
        s == 200 and j.get("ok") is True and j.get("has_xai_key") is False
        and j.get("has_webhook_secret") is False and j.get("port") == port,
        {"status": s, "json": j},
    )
    s, j = call("POST", "/session", {})
    check("POST /session (no key) -> 503", s == 503 and j.get("ok") is False, {"status": s, "json": j})
    s, j = call("POST", "/vision", {"image_base64": "AAAA", "question": "?"})
    check("POST /vision (no key) -> 503", s == 503 and j.get("ok") is False, {"status": s, "json": j})
    s, j = call("POST", "/grokbot", {"command": "teste", "context": "", "vision_summary": ""})
    check("POST /grokbot (no secret) -> 503", s == 503 and j.get("ok") is False, {"status": s, "json": j})

    # ---- Bridge Discovery: GET /brains + POST /grokbot {"brain": ...} ----
    tmpdir = tempfile.mkdtemp(prefix="glasshook-brains-")
    brains_file = os.path.join(tmpdir, "brains.json")
    old_brains_env = os.environ.get("BRAINS_CONFIG")
    os.environ["BRAINS_CONFIG"] = brains_file  # missing file -> fallback
    s, j = call("GET", "/brains")
    check(
        "GET /brains (no brains.json) -> fallback default",
        s == 200 and j.get("default_brain") == "default" and [b.get("id") for b in j.get("brains", [])] == ["default"],
        {"status": s, "json": j},
    )
    with open(brains_file, "w", encoding="utf-8") as f:
        json.dump({"brains": [
            {"id": "auto", "name": "Auto", "description": "Default routing", "default": True},
            {"id": "coding", "name": "Coding", "description": "Code"},
            {"id": "custom", "name": "Custom", "description": "Own webhook",
             "webhook_url": "http://127.0.0.1:9/custom", "webhook_secret_env": "SMOKE_CUSTOM_SECRET"},
        ]}, f)
    s, j = call("GET", "/brains")
    raw = json.dumps(j)
    check(
        "GET /brains -> configured brains, default_brain=auto",
        s == 200 and j.get("default_brain") == "auto"
        and [b.get("id") for b in j.get("brains", [])] == ["auto", "coding", "custom"]
        and all(set(b) == {"id", "name", "description", "default"} for b in j.get("brains", [])),
        {"status": s, "json": j},
    )
    check("GET /brains never exposes webhook_url / webhook_secret_env",
          "webhook_url" not in raw and "webhook_secret_env" not in raw and "SMOKE_CUSTOM_SECRET" not in raw and "127.0.0.1:9" not in raw, raw)

    captured: list = []

    def fake_post(url, payload, bearer, timeout):
        captured.append({"url": url, "payload": dict(payload), "bearer": bearer})
        return 200, {"ok": True}

    real_post = gb._post_json
    gb._post_json = fake_post
    gb.CONFIG.webhook_secret = "dummy-default-secret"
    os.environ["SMOKE_CUSTOM_SECRET"] = "dummy-custom-secret"
    try:
        s, j = call("POST", "/grokbot", {"command": "sem brain"})
        p0 = captured[-1] if captured else {}
        check("POST /grokbot without brain -> default webhook, no brain fields",
              s == 200 and p0.get("url") == gb.CONFIG.webhook_url and "brain" not in p0.get("payload", {}),
              {"status": s, "json": j, "captured": p0})
        s, j = call("POST", "/grokbot", {"command": "pergunta", "brain": "coding"})
        p1 = captured[-1] if captured else {}
        check("POST /grokbot brain=coding -> default webhook tagged brain/brain_name",
              s == 200 and p1.get("url") == gb.CONFIG.webhook_url
              and p1.get("payload", {}).get("brain") == "coding"
              and p1.get("payload", {}).get("brain_name") == "Coding" and j.get("brain") == "coding",
              {"status": s, "json": j, "captured": p1})
        s, j = call("POST", "/grokbot", {"command": "custom", "brain": "custom"})
        p2 = captured[-1] if captured else {}
        check("POST /grokbot brain=custom -> per-brain webhook_url + secret from webhook_secret_env",
              s == 200 and p2.get("url") == "http://127.0.0.1:9/custom"
              and p2.get("bearer") == "dummy-custom-secret" and p2.get("payload", {}).get("brain") == "custom",
              {"status": s, "json": j, "url": p2.get("url"), "brain": p2.get("payload", {}).get("brain")})
        s, j = call("POST", "/grokbot", {"command": "desconhecido", "brain": "nope"})
        p3 = captured[-1] if captured else {}
        check("POST /grokbot unknown brain -> default webhook, brain id forwarded",
              s == 200 and p3.get("url") == gb.CONFIG.webhook_url and p3.get("payload", {}).get("brain") == "nope",
              {"status": s, "json": j, "captured": p3})
    finally:
        gb._post_json = real_post
        gb.CONFIG.webhook_secret = ""
        os.environ.pop("SMOKE_CUSTOM_SECRET", None)
        if old_brains_env is None:
            os.environ.pop("BRAINS_CONFIG", None)
        else:
            os.environ["BRAINS_CONFIG"] = old_brains_env
        try:
            os.remove(brains_file)
            os.rmdir(tmpdir)
        except OSError:
            pass

    s, j = call("GET", "/nope")
    check("GET /nope -> 404", s == 404, {"status": s, "json": j})

    # BRIDGE_TOKEN enforcement (token value is a dummy, not a real secret).
    gb.CONFIG.bridge_token = "dummy-test-token"
    s, j = call("POST", "/session", {})
    check("POST /session without token -> 401", s == 401, {"status": s, "json": j})
    s, j = call("GET", "/health")
    check("GET /health stays open with token set", s == 200, {"status": s})
    gb.CONFIG.bridge_token = ""

    # Output-text extraction unit checks.
    check(
        "extract_output_text(output[].content[])",
        gb.extract_output_text(
            {"output": [{"type": "message", "content": [{"type": "output_text", "text": "olá"}]}]}
        ) == "olá",
        "ok",
    )
    check("extract_output_text(output_text)", gb.extract_output_text({"output_text": "oi"}) == "oi", "ok")
    check("strip_data_url", gb.strip_data_url("data:image/jpeg;base64,QUJD") == "QUJD", "ok")
finally:
    server.shutdown()
    server.server_close()

print("RESULT:", "ALL PASS" if failures == 0 else f"{failures} FAILURE(S)")
sys.exit(1 if failures else 0)
