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
        and all(set(b) == {"id", "name", "description", "default", "type"} for b in j.get("brains", [])),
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

    # ---- Local CLI brains: type "claude_code" with a mock CLI (offline) ----
    import stat
    import time as _time

    cli_dir = tempfile.mkdtemp(prefix="glasshook-cli-")
    mock_cli = os.path.join(cli_dir, "mock_claude")
    calls_log = os.path.join(cli_dir, "calls.log")
    proj_dir = os.path.join(cli_dir, "project")
    os.mkdir(proj_dir)
    with open(mock_cli, "w", encoding="utf-8") as f:
        f.write(
            "#!/usr/bin/env python3\n"
            "import json, os, sys, time\n"
            "args = sys.argv[1:]\n"
            f"open({calls_log!r}, 'a').write(json.dumps({{'args': args, 'cwd': os.getcwd()}}) + '\\n')\n"
            "prompt = args[-1] if args else ''\n"
            "if '--resume' in args:\n"
            "    sid = args[args.index('--resume') + 1]\n"
            "    if sid == 'stale':\n"
            "        sys.stderr.write('No conversation found with session ID: stale\\n'); sys.exit(1)\n"
            "    out_sid = sid\n"
            "else:\n"
            "    out_sid = 'sess-1'\n"
            "if 'slow' in prompt:\n"
            "    time.sleep(1.0)\n"
            "print(json.dumps({'type': 'result', 'subtype': 'success', 'is_error': False,\n"
            "                  'session_id': out_sid, 'result': 'Hello from mock claude **ok**\\n\\n```py\\nprint(1)\\n```'}))\n"
        )
    os.chmod(mock_cli, os.stat(mock_cli).st_mode | stat.S_IEXEC)
    cli_brains = os.path.join(cli_dir, "brains.json")
    with open(cli_brains, "w", encoding="utf-8") as f:
        json.dump({"brains": [
            {"id": "auto", "name": "Auto", "default": True},
            {"id": "claude-mock", "name": "Claude Mock", "description": "mock", "type": "claude_code",
             "cwd": proj_dir, "cli_path": mock_cli, "max_turns": 3, "speak_reply": True, "timeout_sec": 20},
        ]}, f)
    old_brains_env = os.environ.get("BRAINS_CONFIG")
    os.environ["BRAINS_CONFIG"] = cli_brains
    old_sessions_path = gb.BRAIN_SESSIONS_PATH
    gb.BRAIN_SESSIONS_PATH = Path(cli_dir) / ".brain_sessions.json"

    def read_calls() -> list:
        try:
            with open(calls_log, encoding="utf-8") as fh:
                return [json.loads(line) for line in fh if line.strip()]
        except FileNotFoundError:
            return []

    def wait_run(run_id: str, timeout: float = 10.0) -> dict:
        deadline = _time.time() + timeout
        run: dict = {}
        while _time.time() < deadline:
            _s, jj = call("GET", f"/runs/{run_id}")
            run = jj.get("run", {})
            if run.get("status") in ("completed", "failed"):
                return run
            _time.sleep(0.05)
        return run

    # SSE listener to capture the spoken reply
    sse_events: list = []

    def sse_listener() -> None:
        try:
            with urllib.request.urlopen(base + "/events", timeout=15) as resp:
                event = None
                for raw_line in resp:
                    line = raw_line.decode("utf-8").rstrip("\n")
                    if line.startswith("event: "):
                        event = line[7:]
                    elif line.startswith("data: ") and event == "speak":
                        sse_events.append(json.loads(line[6:]))
                        return
        except Exception:
            pass

    sse_thread = threading.Thread(target=sse_listener, daemon=True)
    sse_thread.start()
    _time.sleep(0.3)
    try:
        s, j = call("GET", "/brains")
        raw = json.dumps(j)
        mock_brain = next((b for b in j.get("brains", []) if b.get("id") == "claude-mock"), {})
        check("GET /brains -> claude_code brain has type, webhook brains type=webhook",
              s == 200 and mock_brain.get("type") == "claude_code"
              and all(b.get("type") == "webhook" for b in j.get("brains", []) if b.get("id") == "auto"),
              {"status": s, "json": j})
        check("GET /brains never exposes cwd / cli_path",
              "cwd" not in raw and "cli_path" not in raw and "mock_claude" not in raw and proj_dir not in raw, raw)

        t0 = _time.time()
        s, j = call("POST", "/grokbot", {"command": "slow: say hello", "brain": "claude-mock"})
        elapsed = _time.time() - t0
        run_id = j.get("run_id", "")
        check("POST /grokbot brain=claude-mock -> 200 queued immediately (async)",
              s == 200 and j.get("ok") is True and j.get("queued") is True and j.get("brain") == "claude-mock"
              and j.get("brain_name") == "Claude Mock" and j.get("type") == "claude_code" and bool(run_id)
              and elapsed < 0.9,
              {"status": s, "json": j, "elapsed": round(elapsed, 3)})
        run = wait_run(run_id)
        check("GET /runs/<id> -> completed, session_id captured, result from mock",
              run.get("status") == "completed" and run.get("session_id") == "sess-1"
              and "Hello from mock claude" in (run.get("result") or ""),
              run)
        check("spoken summary strips markdown / code blocks",
              run.get("spoken") == "Hello from mock claude ok", run.get("spoken"))
        calls = read_calls()
        c0 = calls[-1] if calls else {}
        a0 = c0.get("args", [])
        check("mock claude invoked with -p --output-format json --max-turns 3, no --resume, cwd=project",
              "-p" in a0 and "json" in a0 and "--max-turns" in a0 and a0[a0.index("--max-turns") + 1] == "3"
              and "--resume" not in a0 and os.path.realpath(c0.get("cwd", "/")) == os.path.realpath(proj_dir),
              c0)
        sse_thread.join(timeout=5)
        check("SSE /events received speak event with the summary",
              bool(sse_events) and sse_events[0].get("text") == "Hello from mock claude ok", sse_events)
        sessions = json.loads(gb.BRAIN_SESSIONS_PATH.read_text(encoding="utf-8")) if gb.BRAIN_SESSIONS_PATH.exists() else {}
        check("session persisted in .brain_sessions.json",
              sessions.get("claude-mock") == "sess-1", sessions)

        s, j = call("POST", "/grokbot", {"command": "and now?", "brain": "Claude Mock"})
        run2 = wait_run(j.get("run_id", ""))
        a1 = (read_calls() or [{}])[-1].get("args", [])
        check("second command (by brain name) resumes the saved session",
              run2.get("status") == "completed" and run2.get("resumed") is True
              and "--resume" in a1 and a1[a1.index("--resume") + 1] == "sess-1", {"run": run2, "args": a1})

        s, j = call("POST", "/grokbot", {"command": "nova sessão: comece de novo", "brain": "claude-mock"})
        run3 = wait_run(j.get("run_id", ""))
        a2 = (read_calls() or [{}])[-1].get("args", [])
        check("'nova sessão' starts a fresh session (no --resume)",
              run3.get("status") == "completed" and "--resume" not in a2 and run3.get("new_session_requested") is True,
              {"run": run3, "args": a2})

        gb.BRAIN_SESSIONS_PATH.write_text(json.dumps({"claude-mock": "stale"}), encoding="utf-8")
        n_before = len(read_calls())
        s, j = call("POST", "/grokbot", {"command": "continue", "brain": "claude-mock"})
        run4 = wait_run(j.get("run_id", ""))
        new_calls = read_calls()[n_before:]
        check("stale --resume falls back once to a fresh session",
              run4.get("status") == "completed" and len(new_calls) == 2
              and "--resume" in new_calls[0]["args"] and "--resume" not in new_calls[1]["args"]
              and run4.get("session_id") == "sess-1",
              {"run": run4, "calls": new_calls})

        s, j = call("GET", "/runs")
        ids = [x.get("run_id") for x in j.get("runs", [])]
        check("GET /runs lists recent runs newest first", s == 200 and ids[:1] == [run4.get("run_id")] and run_id in ids,
              {"status": s, "ids": ids})
        s, j = call("GET", "/runs/doesnotexist")
        check("GET /runs/<unknown> -> 404", s == 404, {"status": s, "json": j})
        gb.CONFIG.bridge_token = "dummy-test-token"
        s, j = call("GET", "/runs")
        check("GET /runs without BRIDGE_TOKEN -> 401 when token set", s == 401, {"status": s})
        gb.CONFIG.bridge_token = ""
    finally:
        gb.BRAIN_SESSIONS_PATH = old_sessions_path
        if old_brains_env is None:
            os.environ.pop("BRAINS_CONFIG", None)
        else:
            os.environ["BRAINS_CONFIG"] = old_brains_env
        import shutil as _shutil
        _shutil.rmtree(cli_dir, ignore_errors=True)

    # ---- Home Assistant brains (local fake Home Assistant, dummy token, no outbound calls) ----
    from http.server import BaseHTTPRequestHandler

    ha_calls: list = []

    class FakeHA(BaseHTTPRequestHandler):
        def log_message(self, *args):  # quiet
            pass

        def _reply(self, status, obj):
            raw = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            if self.headers.get("Authorization") != "Bearer dummy-ha-token":
                return self._reply(401, {"message": "unauthorized"})
            if self.path == "/api/config":
                return self._reply(200, {"version": "2026.12.1", "location_name": "Casa", "language": "pt-BR"})
            self._reply(404, {})

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(n) or b"{}")
            ha_calls.append({"path": self.path, "auth": self.headers.get("Authorization"), "body": body})
            if self.headers.get("Authorization") != "Bearer dummy-ha-token":
                return self._reply(401, {"message": "unauthorized"})
            if self.path == "/api/mcp/assist":
                method = body.get("method")
                if "id" not in body:
                    self.send_response(202); self.send_header("Content-Length", "0"); self.end_headers(); return
                if method == "initialize":
                    result = {"protocolVersion": "2025-03-26", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake-ha"}}
                elif method == "tools/list":
                    result = {"tools": [{"name": "GetLiveContext", "description": "States of exposed entities",
                                         "inputSchema": {"type": "object", "properties": {}}}]}
                elif method == "tools/call":
                    result = {"content": [{"type": "text", "text": "TV 75 (media_player): off"}], "isError": False}
                else:
                    result = {}
                # answer as SSE to exercise the event-stream parser
                raw = ("event: message\ndata: " + json.dumps({"jsonrpc": "2.0", "id": body["id"], "result": result}) + "\n\n").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Mcp-Session-Id", "sess-1")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
                return
            text = body.get("text", "")
            if "liga" in text or "turn on" in text:
                return self._reply(200, {"conversation_id": "conv-1", "continue_conversation": False, "response": {
                    "response_type": "action_done", "language": "pt-BR",
                    "data": {"success": [{"name": "Luz da sala", "type": "entity", "id": "light.sala"}], "failed": []},
                    "speech": {"plain": {"speech": "Luz da sala ligada", "extra_data": None}}}})
            return self._reply(200, {"conversation_id": "conv-2", "continue_conversation": False, "response": {
                "response_type": "error", "language": "pt-BR", "data": {"code": "no_intent_match"},
                "speech": {"plain": {"speech": "Desculpe, não entendi", "extra_data": None}}}})

    ha_server = ThreadingHTTPServer(("127.0.0.1", 0), FakeHA)
    ha_server.daemon_threads = True
    threading.Thread(target=ha_server.serve_forever, daemon=True).start()
    ha_tmp = tempfile.mkdtemp(prefix="glasshook-ha-")
    ha_brains = os.path.join(ha_tmp, "brains.json")
    with open(ha_brains, "w", encoding="utf-8") as f:
        json.dump({"brains": [
            {"id": "auto", "name": "Auto", "description": "Default", "default": True},
            {"id": "home", "name": "Casa", "description": "Home Assistant", "type": "home_assistant",
             "language": "pt-BR", "auto_route": True},
        ]}, f)
    saved_env = {k: os.environ.get(k) for k in ("BRAINS_CONFIG", "HA_URL", "HA_TOKEN")}
    real_ha_setting = gb._ha_setting
    os.environ["BRAINS_CONFIG"] = ha_brains
    gb._ha_setting = lambda name: {"HA_URL": f"http://127.0.0.1:{ha_server.server_address[1]}/api/",
                                   "HA_TOKEN": "dummy-ha-token"}.get(name, "")
    spoken: list = []
    real_speak = gb.speak
    gb.speak = lambda text, only_if_bluetooth=True, voice=gb.DEFAULT_VOICE: spoken.append(text) or {"delivered": True}
    hook_calls: list = []
    real_post2 = gb._post_json

    def post_spy(url, payload, bearer, timeout):
        if "/api/conversation/process" in url:
            return real_post2(url, payload, bearer, timeout)
        hook_calls.append(url)
        return 200, {"ok": True}

    gb._post_json = post_spy
    gb.CONFIG.webhook_secret = "dummy-default-secret"
    try:
        s, j = call("GET", "/health")
        check("GET /health has_home_assistant", s == 200 and j.get("has_home_assistant") is True, j)
        s, j = call("GET", "/brains")
        check("GET /brains lists type home_assistant, no HA settings exposed",
              s == 200 and any(b.get("type") == "home_assistant" for b in j.get("brains", []))
              and "dummy-ha-token" not in json.dumps(j) and "auto_route" not in json.dumps(j), j)
        s, j = call("GET", "/home-assistant/check")
        check("GET /home-assistant/check -> ok with version", s == 200 and j.get("ok") is True
              and j.get("version") == "2026.12.1" and j.get("brains") == ["home"], j)
        s, j = call("POST", "/grokbot", {"command": "liga a luz da sala", "brain": "home", "reply_inline": True})
        c0 = ha_calls[-1] if ha_calls else {}
        check("POST /grokbot brain=home -> HA reply inline, no SSE speak",
              s == 200 and j.get("ok") is True and j.get("reply") == "Luz da sala ligada"
              and j.get("response_type") == "action_done" and j.get("success") == ["Luz da sala"]
              and c0.get("path") == "/api/conversation/process" and c0.get("auth") == "Bearer dummy-ha-token"
              and c0.get("body", {}).get("language") == "pt-BR" and not spoken,
              {"status": s, "json": j, "call": c0})
        s, j = call("POST", "/grokbot", {"command": "liga a luz de novo", "brain": "Casa"})
        c1 = ha_calls[-1] if ha_calls else {}
        check("POST /grokbot brain=Casa (name) -> continues conversation, legacy app gets SSE speak",
              s == 200 and c1.get("body", {}).get("conversation_id") == "conv-1" and spoken == ["Luz da sala ligada"],
              {"status": s, "call": c1, "spoken": spoken})
        s, j = call("POST", "/grokbot", {"command": "nova sessão, liga a luz", "brain": "home", "reply_inline": True})
        c2 = ha_calls[-1] if ha_calls else {}
        check("'nova sessão' starts a fresh HA conversation", "conversation_id" not in c2.get("body", {}), c2)
        n_hook = len(hook_calls)
        s, j = call("POST", "/grokbot", {"command": "turn on the kitchen lights", "brain": "auto", "reply_inline": True})
        check("auto_route: default brain + home words -> Home Assistant, webhook not called",
              s == 200 and j.get("auto_routed") is True and len(hook_calls) == n_hook, {"status": s, "json": j})
        s, j = call("POST", "/grokbot", {"command": "turn off the lights in narnia", "reply_inline": True})
        check("auto_route: HA no_intent_match -> falls back to default webhook",
              s == 200 and len(hook_calls) == n_hook + 1 and "reply" not in j, {"status": s, "json": j})
        s, j = call("POST", "/grokbot", {"command": "write a poem", "brain": "auto"})
        check("auto_route: non-home request never reaches HA", len(hook_calls) == n_hook + 2
              and all("poem" not in c.get("body", {}).get("text", "") for c in ha_calls), {"status": s})
        s, j = call("POST", "/grokbot", {"command": "o que é isso", "brain": "home", "reply_inline": True})
        check("POST /grokbot brain=home, HA error -> ok with handled=false + error_code",
              s == 200 and j.get("handled") is False and j.get("error_code") == "no_intent_match"
              and j.get("reply") == "Desculpe, não entendi", j)
        # Tool fallback: Assist misses, an LLM (stubbed, no outbound call) reads state via HA's MCP tools.
        llm_calls: list = []

        def fake_llm(url, key, model, messages, tools, timeout):
            llm_calls.append({"model": model, "tools": [t["function"]["name"] for t in tools], "n": len(messages)})
            if not any(m.get("role") == "tool" for m in messages):
                return {"content": "", "tool_calls": [{"id": "c1", "type": "function",
                                                       "function": {"name": "GetLiveContext", "arguments": "{}"}}]}
            tool_text = [m["content"] for m in messages if m.get("role") == "tool"][-1]
            return {"content": "Não, a TV 75 está desligada." if "off" in tool_text else "?"}

        real_llm = gb._llm_chat
        gb._llm_chat = fake_llm
        gb.CONFIG.openai_api_key = "dummy-openai"
        try:
            s, j = call("POST", "/grokbot", {"command": "a TV 75 está on?", "brain": "home", "reply_inline": True})
            mcp_methods = [c["body"].get("method") for c in ha_calls if c["path"] == "/api/mcp/assist"]
            check("Assist miss -> tool fallback reads state via HA MCP, answers in pt-BR",
                  s == 200 and j.get("handled") is True and j.get("reply") == "Não, a TV 75 está desligada."
                  and j.get("response_type") == "tools" and j.get("assist_error_code") == "no_intent_match"
                  and j.get("tools_fallback", {}).get("tools") == ["GetLiveContext"]
                  and "tools/call" in mcp_methods and "initialize" in mcp_methods
                  and llm_calls and llm_calls[0]["tools"] == ["GetLiveContext"],
                  {"status": s, "json": j, "mcp": mcp_methods})
            with open(ha_brains, "w", encoding="utf-8") as f:
                json.dump({"brains": [{"id": "home", "name": "Casa", "type": "home_assistant", "tools_fallback": False}]}, f)
            s, j = call("POST", "/grokbot", {"command": "a TV 75 está on?", "brain": "home", "reply_inline": True})
            check("tools_fallback: false keeps Assist's answer", j.get("handled") is False and "tools_fallback" not in j, j)
        finally:
            gb._llm_chat = real_llm
            gb.CONFIG.openai_api_key = ""
        gb._ha_setting = lambda name: {"HA_URL": f"http://127.0.0.1:{ha_server.server_address[1]}",
                                       "HA_TOKEN": "wrong"}.get(name, "")
        s, j = call("POST", "/grokbot", {"command": "liga a luz", "brain": "home"})
        check("POST /grokbot brain=home, bad token -> 502 with clear error",
              s == 502 and j.get("ok") is False and "token" in j.get("error", ""), {"status": s, "json": j})
        gb._ha_setting = lambda name: ""
        s, j = call("POST", "/grokbot", {"command": "liga a luz", "brain": "home"})
        check("POST /grokbot brain=home, not configured -> 503", s == 503 and "HA_URL" in j.get("error", ""), j)
        s, j = call("GET", "/home-assistant/check")
        check("GET /home-assistant/check not configured", s == 200 and j.get("configured") is False, j)
    finally:
        gb._ha_setting = real_ha_setting
        gb.speak = real_speak
        gb._post_json = real_post2
        gb.CONFIG.webhook_secret = ""
        for k, v in saved_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        ha_server.shutdown()
        ha_server.server_close()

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
