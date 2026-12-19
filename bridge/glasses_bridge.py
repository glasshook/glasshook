#!/usr/bin/env python3
"""glasses-bridge — LAN bridge between the GlassHook iOS app and xAI / OpenAI / an agent webhook.

Stdlib only (http.server + urllib + json + threading).

Endpoints
  GET  /health   -> {"ok": true, "version": str, "has_xai_key": bool, "has_webhook_secret": bool, "port": int}
  POST /session  -> ephemeral realtime client secret (XAI_API_KEY stays on this machine)
  POST /vision   -> {"image_base64", "question"} -> grok-4.7 /v1/responses -> {"answer"}
  POST /grokbot  -> {"command", "context", "vision_summary", "brain"?} -> agent webhook (WEBHOOK_URL or per-brain)
  GET  /brains   -> {"brains": [{id, name, description, default, type}], "default_brain"} (from brains.json)
  GET  /runs     -> recent local CLI brain runs (ring buffer, newest first)
  GET  /runs/<id> -> one local CLI brain run (status, session_id, result, spoken)
  POST /log      -> {"text", "ts"?, "source"?} -> mirrored to bridge.log as "[ios-log] ..."
  POST /openai/session -> {"sdp", "voice"?, "with_video"?, "instructions"?} -> OpenAI Live
                    (gpt-live-1.2, WebRTC) SDP exchange; OPENAI_API_KEY stays on this machine

Proactive audio (iOS app speaks queued text via AVSpeechSynthesizer)
  GET  /events         -> SSE stream for the iOS app ("connected", "speak" events, ": ping")
  POST /client-status  -> iOS app reports its audio route (Bluetooth / glasses)
  GET  /status         -> [Bearer SPEAK_BEARER_TOKEN] app / audio route snapshot
  POST /speak          -> [Bearer SPEAK_BEARER_TOKEN] {"text", "only_if_bluetooth"?, "voice"?}
  POST /mcp            -> [Bearer SPEAK_BEARER_TOKEN] MCP Streamable HTTP (JSON-RPC 2.0)

Secrets are never printed, logged or echoed back to clients.
"""

from __future__ import annotations

import collections
import hmac
import json
import shutil
import signal
import subprocess
import tempfile
import os
import re
import queue
import select
import socket
import sys
import threading
import time
import uuid
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULT_VERSION = "1.0.0"


def _load_version() -> str:
    """Read VERSION from the repository root (parent of bridge/), or next to the bridge; fall back if missing."""
    for candidate in (HERE.parent / "VERSION", HERE / "VERSION"):
        try:
            value = candidate.read_text(encoding="utf-8").strip()
        except OSError:
            continue
        if value:
            return value
    return DEFAULT_VERSION


BRIDGE_VERSION = _load_version()
ENV_FILE = HERE / ".env"

XAI_BASE = "https://api.grok.com/v1"
CLIENT_SECRETS_URL = f"{XAI_BASE}/realtime/client_secrets"
RESPONSES_URL = f"{XAI_BASE}/responses"
REALTIME_WS_URL = "wss://api.grok.com/v1/realtime?model=grok-voice-latest"
VISION_MODEL = "grok-4.7"
DEFAULT_WEBHOOK_URL = ""  # set WEBHOOK_URL in .env to forward agent actions
SESSION_TTL_SECONDS = 600
MAX_BODY_BYTES = 26 * 1024 * 1024  # xAI image limit is 25 MiB; base64 adds overhead
USER_AGENT = "glasses-bridge/1.0"

OPENAI_LIVE_SESSIONS_URL = "https://api.openai.com/v1/live/sessions"
OPENAI_LIVE_MODEL = "gpt-live-1.2"
OPENAI_DEFAULT_VOICE = "bossa"
OPENAI_SESSION_MAX_BODY = 256 * 1024  # SDP offers are a few KiB
OPENAI_EXTRA_INSTRUCTIONS_MAX = 2000
# Default system prompt for GPT-Live sessions. Override it with ASSISTANT_INSTRUCTIONS
# (inline text) or ASSISTANT_INSTRUCTIONS_FILE (path to a UTF-8 text file) in .env,
# e.g. to change the language or persona.
DEFAULT_OPENAI_LIVE_INSTRUCTIONS = (
    "You are a voice assistant running on the user's smart glasses. "
    "Reply in the language the user speaks, briefly and naturally, as in a spoken conversation. "
    "When the glasses camera video is being shared, you see live what the user sees: "
    "describe what is visible when asked; if the image is blurry or ambiguous, say so "
    "and ask the user to look closer or hold still. "
    "For real-world actions and lookups (smart home, web search, news, messages, tasks), "
    "delegate to the backend/client. "
    "Never say an action was completed before the backend confirms it; until then, say you are working on it."
)


# --------------------------------------------------------------------------- config
def _parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return values
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        key, _, value = line.partition("=")
        key = key.strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        if key:
            values[key] = value
    return values


def _load_instructions(get) -> str:
    """ASSISTANT_INSTRUCTIONS_FILE > ASSISTANT_INSTRUCTIONS > built-in default."""
    path = get("ASSISTANT_INSTRUCTIONS_FILE")
    if path:
        try:
            text = Path(path).expanduser().read_text(encoding="utf-8").strip()
            if text:
                return text
        except OSError:
            print(f"warning: could not read ASSISTANT_INSTRUCTIONS_FILE {path!r}; using default", flush=True)
    return get("ASSISTANT_INSTRUCTIONS") or DEFAULT_OPENAI_LIVE_INSTRUCTIONS


class Config:
    def __init__(self) -> None:
        file_values = _parse_env_file(ENV_FILE)

        def get(name: str, default: str = "") -> str:
            v = file_values.get(name, "")
            if v:
                return v
            return os.environ.get(name, default) or default

        self.xai_api_key = get("XAI_API_KEY")
        self.webhook_url = get("WEBHOOK_URL") or get("GROKBOT_WEBHOOK_URL", DEFAULT_WEBHOOK_URL)
        self.assistant_instructions = _load_instructions(get)
        self.webhook_secret = get("WEBHOOK_SECRET") or get("GROKBOT_WEBHOOK_SECRET")
        self.bridge_token = get("BRIDGE_TOKEN")
        self.speak_bearer_token = get("SPEAK_BEARER_TOKEN")
        self.openai_api_key = get("OPENAI_API_KEY")
        try:
            self.port = int(get("BRIDGE_PORT") or get("PORT", "8799"))
        except ValueError:
            self.port = 8799
        self.host = get("HOST", "0.0.0.0")
        self.env_file_loaded = ENV_FILE.exists()


CONFIG = Config()


# --------------------------------------------------------------------------- brains (Bridge Discovery)
# brains.json lists the backend "brains" the iOS app can offer in a selector and describe to the
# voice models. Only id/name/description/default are ever exposed; webhook_url and
# webhook_secret_env (optional per-brain routing) stay on this machine.
DEFAULT_BRAINS_PATH = HERE / "brains.json"
FALLBACK_BRAINS = [{"id": "default", "name": "Default", "description": "Default webhook backend", "default": True}]
_BRAIN_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}$")


def _brains_path() -> Path:
    configured = os.environ.get("BRAINS_CONFIG", "").strip()
    if not configured:
        configured = _parse_env_file(ENV_FILE).get("BRAINS_CONFIG", "").strip()
    return Path(configured).expanduser() if configured else DEFAULT_BRAINS_PATH


def _clean_brain(item) -> dict | None:
    if not isinstance(item, dict):
        return None
    bid = item.get("id")
    if not isinstance(bid, str) or not _BRAIN_ID_RE.match(bid.strip()):
        return None
    bid = bid.strip()
    name = item.get("name")
    desc = item.get("description")
    out = {
        "id": bid,
        "name": name.strip()[:80] if isinstance(name, str) and name.strip() else bid,
        "description": " ".join(desc.split())[:300] if isinstance(desc, str) else "",
        "default": item.get("default") is True,
    }
    url = item.get("webhook_url")
    if isinstance(url, str) and url.strip().lower().startswith(("http://", "https://")):
        out["_webhook_url"] = url.strip()
        sec = item.get("webhook_secret_env")
        if isinstance(sec, str) and sec.strip():
            out["_webhook_secret_env"] = sec.strip()
    btype = item.get("type")
    btype = btype.strip().lower() if isinstance(btype, str) and btype.strip() else "webhook"
    out["_type"] = btype
    if btype in CLI_BRAIN_TYPES:
        cwd = item.get("cwd")
        out["_cwd"] = str(Path(cwd.strip()).expanduser()) if isinstance(cwd, str) and cwd.strip() else ""
        cli = item.get("cli_path")
        out["_cli_path"] = cli.strip() if isinstance(cli, str) else ""
        pm = item.get("permission_mode")
        out["_permission_mode"] = pm.strip() if isinstance(pm, str) and pm.strip() else "default"
        out["_max_turns"] = _pos_int(item.get("max_turns"), 8, 1, 200)
        tools = item.get("allowed_tools")
        out["_allowed_tools"] = [t.strip() for t in tools if isinstance(t, str) and t.strip()] if isinstance(tools, list) else []
        out["_speak_reply"] = item.get("speak_reply") is not False
        out["_timeout_sec"] = _pos_int(item.get("timeout_sec"), 180, 5, 3600)
    return out


def load_brains() -> list[dict]:
    """Load brains.json (a list, or {"brains": [...]}). Falls back to a single 'default' brain."""
    path = _brains_path()
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        data = None
    except (OSError, ValueError) as e:
        print(f"warning: could not read brains config {path.name}: {type(e).__name__}; using fallback", flush=True)
        data = None
    if isinstance(data, dict):
        data = data.get("brains")
    brains: list[dict] = []
    seen: set[str] = set()
    for item in data if isinstance(data, list) else []:
        b = _clean_brain(item)
        if b and b["id"] not in seen:
            seen.add(b["id"])
            brains.append(b)
    if not brains:
        brains = [dict(b) for b in FALLBACK_BRAINS]
    defaults = [b for b in brains if b["default"]]
    chosen = defaults[0] if defaults else brains[0]
    for b in brains:
        b["default"] = b is chosen
    return brains


def _public_brain(b: dict) -> dict:
    # Never expose cwd, cli_path, webhook_url, secret names or other private config.
    return {"id": b["id"], "name": b["name"], "description": b["description"], "default": b["default"],
            "type": b.get("_type", "webhook")}


def brains_payload() -> dict:
    brains = load_brains()
    default_id = next(b["id"] for b in brains if b["default"])
    return {"brains": [_public_brain(b) for b in brains], "default_brain": default_id}


def _env_secret(name: str) -> str:
    return _parse_env_file(ENV_FILE).get(name, "") or os.environ.get(name, "")


# --------------------------------------------------------------------------- upstream
class UpstreamError(Exception):
    def __init__(self, message: str, status: int = 502) -> None:
        super().__init__(message)
        self.status = status


def _post_json(url: str, payload: dict, bearer: str, timeout: float) -> tuple[int, dict | str]:
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Accept", "application/json")
    req.add_header("User-Agent", USER_AGENT)
    if bearer:
        req.add_header("Authorization", f"Bearer {bearer}")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            status = resp.status
            body = resp.read()
    except urllib.error.HTTPError as e:
        status = e.code
        try:
            body = e.read()
        except Exception:
            body = b""
    except urllib.error.URLError as e:
        raise UpstreamError(f"upstream unreachable: {type(e.reason).__name__}") from None
    except TimeoutError:
        raise UpstreamError("upstream timeout", 504) from None
    text = body.decode("utf-8", errors="replace")
    try:
        return status, json.loads(text) if text else {}
    except json.JSONDecodeError:
        return status, text


def _short_upstream_error(status: int, body: dict | str) -> str:
    msg = ""
    if isinstance(body, dict):
        err = body.get("error")
        if isinstance(err, dict):
            msg = str(err.get("message") or err.get("code") or "")
        elif err:
            msg = str(err)
        if not msg:
            msg = str(body.get("message") or body.get("detail") or "")
    else:
        msg = body
    msg = " ".join(msg.split())[:200]
    return f"upstream HTTP {status}" + (f": {msg}" if msg else "")


def _scrub(text: str) -> str:
    """Remove any configured secret from a string before it leaves the process."""
    for secret in (
        CONFIG.xai_api_key,
        CONFIG.webhook_secret,
        CONFIG.bridge_token,
        CONFIG.speak_bearer_token,
        CONFIG.openai_api_key,
    ):
        if secret and secret in text:
            text = text.replace(secret, "***")
    return text


def extract_output_text(body: dict) -> str:
    """Pull assistant text out of a Responses API payload (robust to shape variations)."""
    top = body.get("output_text")
    if isinstance(top, str) and top.strip():
        return top.strip()
    if isinstance(top, list):
        joined = "".join(t for t in top if isinstance(t, str)).strip()
        if joined:
            return joined
    parts: list[str] = []
    for item in body.get("output") or []:
        if not isinstance(item, dict):
            continue
        content = item.get("content")
        if isinstance(content, str):
            parts.append(content)
            continue
        for c in content or []:
            if isinstance(c, dict) and c.get("type") in ("output_text", "text"):
                t = c.get("text")
                if isinstance(t, str):
                    parts.append(t)
                elif isinstance(t, dict) and isinstance(t.get("value"), str):
                    parts.append(t["value"])
    if parts:
        return "".join(parts).strip()
    # chat.completions-style fallback
    for choice in body.get("choices") or []:
        msg = (choice or {}).get("message") or {}
        if isinstance(msg.get("content"), str):
            parts.append(msg["content"])
    return "".join(parts).strip()


def strip_data_url(b64: str) -> str:
    b64 = b64.strip()
    if b64.startswith("data:") and "," in b64:
        b64 = b64.split(",", 1)[1]
    return "".join(b64.split())


# --------------------------------------------------------------------------- handlers
def handle_session(_body: dict) -> tuple[int, dict]:
    if not CONFIG.xai_api_key:
        return 503, {"ok": False, "error": "XAI_API_KEY not configured"}
    status, body = _post_json(
        CLIENT_SECRETS_URL,
        {"expires_after": {"seconds": SESSION_TTL_SECONDS}},
        CONFIG.xai_api_key,
        timeout=15,
    )
    if status >= 300 or not isinstance(body, dict):
        return 502, {"ok": False, "error": _short_upstream_error(status, body)}
    value = body.get("value")
    if not value and isinstance(body.get("client_secret"), dict):  # tolerate nested shape
        value = body["client_secret"].get("value")
        body.setdefault("expires_at", body["client_secret"].get("expires_at"))
    if not value:
        return 502, {"ok": False, "error": "upstream response missing client secret"}
    return 200, {
        "ok": True,
        "client_secret": value,
        "ws_url": REALTIME_WS_URL,
        "expires_at": body.get("expires_at"),
    }


def handle_vision(body: dict) -> tuple[int, dict]:
    if not CONFIG.xai_api_key:
        return 503, {"ok": False, "error": "XAI_API_KEY not configured"}
    image_b64 = body.get("image_base64")
    if not isinstance(image_b64, str) or not image_b64.strip():
        return 400, {"ok": False, "error": "image_base64 is required"}
    question = body.get("question")
    if not isinstance(question, str) or not question.strip():
        question = "Descreva objetivamente o que aparece nesta imagem, em português do Brasil."
    image_b64 = strip_data_url(image_b64)
    payload = {
        "model": VISION_MODEL,
        "input": [
            {
                "role": "user",
                "content": [
                    {
                        "type": "input_image",
                        "image_url": f"data:image/jpeg;base64,{image_b64}",
                        "detail": "auto",
                    },
                    {"type": "input_text", "text": question.strip()},
                ],
            }
        ],
    }
    status, resp = _post_json(RESPONSES_URL, payload, CONFIG.xai_api_key, timeout=60)
    if status >= 300 or not isinstance(resp, dict):
        return 502, {"ok": False, "error": _short_upstream_error(status, resp)}
    answer = extract_output_text(resp)
    if not answer:
        return 502, {"ok": False, "error": "no text in upstream response"}
    return 200, {"ok": True, "answer": answer}



# --------------------------------------------------------------------------- local CLI brains (claude_code / codex)
# A brain may declare "type": "claude_code" or "codex" to run a local coding CLI in a project
# folder ("cwd") instead of forwarding to a webhook. Runs are asynchronous: POST /grokbot
# queues the run and returns immediately; progress/results are readable via GET /runs.
# Per-brain CLI session ids are kept in memory and in .brain_sessions.json next to the bridge.
CLI_BRAIN_TYPES = ("claude_code", "codex")
BRAIN_SESSIONS_PATH = HERE / ".brain_sessions.json"
RUNS_MAX = 30
CLI_RESULT_MAX_CHARS = 20000
SPOKEN_SUMMARY_MAX_CHARS = 320
_NEW_SESSION_RE = re.compile(
    r"\b(nova sess[aã]o|new session|reset session|resetar sess[aã]o|reiniciar sess[aã]o|sess[aã]o nova)\b",
    re.IGNORECASE,
)
_RUNS: "collections.OrderedDict[str, dict]" = collections.OrderedDict()
_RUNS_LOCK = threading.Lock()
_SESSIONS_LOCK = threading.Lock()
_BRAIN_LOCKS: dict[str, threading.Lock] = {}
_BRAIN_LOCKS_GUARD = threading.Lock()
_CLI_ENV_DROP = ("CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT")


def _brain_lock(brain_id: str) -> threading.Lock:
    with _BRAIN_LOCKS_GUARD:
        lock = _BRAIN_LOCKS.get(brain_id)
        if lock is None:
            lock = _BRAIN_LOCKS[brain_id] = threading.Lock()
        return lock


def _pos_int(value, default: int, lo: int = 1, hi: int = 3600) -> int:
    try:
        n = int(value)
    except (TypeError, ValueError):
        return default
    return n if lo <= n <= hi else default


def _load_sessions() -> dict:
    try:
        data = json.loads(BRAIN_SESSIONS_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _get_session(brain_id: str) -> str:
    with _SESSIONS_LOCK:
        sid = _load_sessions().get(brain_id)
    return sid if isinstance(sid, str) else ""


def _set_session(brain_id: str, sid: str) -> None:
    with _SESSIONS_LOCK:
        data = _load_sessions()
        if sid:
            data[brain_id] = sid
        else:
            data.pop(brain_id, None)
        tmp = BRAIN_SESSIONS_PATH.with_suffix(".json.tmp")
        try:
            tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
            os.replace(tmp, BRAIN_SESSIONS_PATH)
        except OSError as e:
            _log_line(f"[brain-run] could not persist sessions: {type(e).__name__}")


def _find_cli(kind: str, cli_path: str) -> str:
    if cli_path:
        return str(Path(cli_path).expanduser())
    found = shutil.which(kind)
    if found:
        return found
    for cand in (f"/opt/homebrew/bin/{kind}", Path.home() / ".local" / "bin" / kind,
                 f"/usr/local/bin/{kind}", Path.home() / ".npm-global" / "bin" / kind):
        if Path(cand).exists():
            return str(cand)
    return ""


def _cli_env() -> dict:
    env = dict(os.environ)
    for k in _CLI_ENV_DROP:
        env.pop(k, None)
    extra = [str(Path.home() / ".local" / "bin"), "/opt/homebrew/bin", "/usr/local/bin"]
    env["PATH"] = os.pathsep.join([env.get("PATH", "")] + extra).strip(os.pathsep)
    env.setdefault("NO_COLOR", "1")
    return env


def _run_proc(argv: list[str], cwd: str, timeout: float) -> tuple[int | None, str, str, bool]:
    """Run argv without a TTY. Returns (returncode, stdout, stderr, timed_out)."""
    try:
        proc = subprocess.Popen(
            argv, cwd=cwd, env=_cli_env(), stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            errors="replace", start_new_session=True,
        )
    except OSError as e:
        return None, "", f"could not start {Path(argv[0]).name}: {type(e).__name__}: {e}", False
    try:
        out, err = proc.communicate(timeout=timeout)
        return proc.returncode, out or "", err or "", False
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            proc.kill()
        out, err = proc.communicate()
        return proc.returncode, out or "", err or "", True


def _parse_json_objects(text: str) -> list[dict]:
    objs: list[dict] = []
    text = (text or "").strip()
    if not text:
        return objs
    try:
        whole = json.loads(text)
        if isinstance(whole, dict):
            return [whole]
        if isinstance(whole, list):
            return [o for o in whole if isinstance(o, dict)]
    except ValueError:
        pass
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict):
            objs.append(o)
    return objs


def _claude_argv(brain: dict, cli: str, prompt: str, resume: str) -> list[str]:
    argv = [cli, "-p", "--output-format", "json", "--max-turns", str(brain["_max_turns"])]
    mode = brain["_permission_mode"]
    if mode and mode != "default":
        argv += ["--permission-mode", mode]
    # Nobody answers permission prompts in headless mode: deny instead of hanging.
    argv += ["--permission-prompts", "none"]
    if brain["_allowed_tools"]:
        argv += ["--allowedTools", ",".join(brain["_allowed_tools"])]
    if resume:
        argv += ["--resume", resume]
    argv += ["--", prompt]
    return argv


def _codex_argv(brain: dict, cli: str, prompt: str, resume: str, last_msg_path: str) -> list[str]:
    argv = [cli, "exec"]
    if resume:
        argv += ["resume", resume]
    argv += ["--json", "--skip-git-repo-check", "-o", last_msg_path]
    mode = brain["_permission_mode"]
    if mode in ("read-only", "workspace-write", "danger-full-access"):
        argv += ["-s", mode]
    if not resume:
        argv += ["-C", brain["_cwd"]]
    argv += ["--", prompt]
    return argv


def _extract_claude(stdout: str) -> tuple[str, str, bool]:
    """Returns (session_id, result_text, is_error)."""
    objs = _parse_json_objects(stdout)
    for o in reversed(objs):
        if o.get("type") == "result" or "result" in o or "session_id" in o:
            sid = o.get("session_id") if isinstance(o.get("session_id"), str) else ""
            res = o.get("result")
            if not isinstance(res, str):
                res = "" if res is None else json.dumps(res, ensure_ascii=False)
            return sid, res, bool(o.get("is_error"))
    return "", "", False


def _extract_codex(stdout: str, last_msg_path: str) -> tuple[str, str, bool]:
    sid = ""
    messages: list[str] = []
    is_error = False
    for o in _parse_json_objects(stdout):
        t = str(o.get("type") or "")
        if t in ("thread.started", "session.created") or "thread_id" in o or "session_id" in o:
            cand = o.get("thread_id") or o.get("session_id")
            if isinstance(cand, str) and cand:
                sid = cand
        item = o.get("item") if isinstance(o.get("item"), dict) else {}
        if t == "item.completed" and item.get("type") == "agent_message" and isinstance(item.get("text"), str):
            messages.append(item["text"])
        msg = o.get("msg") if isinstance(o.get("msg"), dict) else {}
        if msg.get("type") == "agent_message" and isinstance(msg.get("message"), str):
            messages.append(msg["message"])
        if t in ("turn.failed", "error") or msg.get("type") == "error":
            is_error = True
    result = ""
    try:
        result = Path(last_msg_path).read_text(encoding="utf-8").strip()
    except OSError:
        pass
    if not result and messages:
        result = messages[-1]
    return sid, result, is_error


def _looks_like_stale_session(stdout: str, stderr: str) -> bool:
    blob = f"{stdout}\n{stderr}".lower()
    return any(k in blob for k in ("no conversation found", "session not found", "no session", "could not find session",
                                   "not found", "invalid session", "unknown session"))


def spoken_summary(text: str, limit: int = SPOKEN_SUMMARY_MAX_CHARS) -> str:
    """Plain text suitable for text-to-speech: no code blocks or markdown, at most ~limit chars."""
    t = text or ""
    t = re.sub(r"```.*?(```|$)", " ", t, flags=re.S)
    t = re.sub(r"`([^`]*)`", r"\1", t)
    t = re.sub(r"!\[[^\]]*\]\([^)]*\)", " ", t)
    t = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", t)
    t = re.sub(r"https?://\S+", " ", t)
    lines = []
    for line in t.splitlines():
        line = re.sub(r"^\s{0,3}(#{1,6}\s+|>\s?|[-*+]\s+|\d+[.)]\s+)", "", line)
        if re.match(r"^\s*\|?[\s:|-]+\|[\s:|-]*$", line):
            continue
        line = line.replace("|", " ")
        lines.append(line)
    t = " ".join(lines)
    t = re.sub(r"[*_~#]+", "", t)
    t = " ".join(t.split())
    if len(t) > limit:
        cut = t[:limit]
        end = max(cut.rfind(". "), cut.rfind("! "), cut.rfind("? "))
        if end >= limit // 3:
            t = cut[: end + 1]
        else:
            t = cut.rsplit(" ", 1)[0].rstrip(",;:") + "…"
    return t


def _run_public(run: dict) -> dict:
    return {k: v for k, v in run.items()}


def _update_run(run_id: str, **fields) -> None:
    with _RUNS_LOCK:
        run = _RUNS.get(run_id)
        if run is not None:
            run.update(fields)


def _build_prompt(command: str, context: str, vision_summary: str) -> str:
    parts = [command]
    if context:
        parts.append(f"Context from the conversation: {context}")
    if vision_summary:
        parts.append(f"What the glasses camera sees: {vision_summary}")
    parts.append(
        "(This request came by voice from smart glasses. Answer in the user's language, "
        "concisely, and start with a one- or two-sentence plain-text summary that can be read aloud.)"
    )
    return "\n\n".join(parts)


def _execute_cli_run(run_id: str, brain: dict, command: str, context: str, vision_summary: str) -> None:
    brain_id = brain["id"]
    kind = brain["_type"]
    lock = _brain_lock(brain_id)  # serialize runs per brain so session resume stays consistent
    with lock:
        started = time.time()
        _update_run(run_id, status="running", started_at=started)
        cwd = brain["_cwd"]
        cli = _find_cli("claude" if kind == "claude_code" else "codex", brain["_cli_path"])
        error = ""
        result = ""
        sid = ""
        resumed = False
        rc: int | None = None
        try:
            if not cwd or not Path(cwd).is_dir():
                raise RuntimeError("brain cwd is not configured or does not exist")
            if not cli or not Path(cli).exists():
                raise RuntimeError(f"{'claude' if kind == 'claude_code' else 'codex'} CLI not found")
            fresh = bool(_NEW_SESSION_RE.search(command))
            resume = "" if fresh else _get_session(brain_id)
            if fresh:
                _set_session(brain_id, "")
            prompt = _build_prompt(command, context, vision_summary)
            for attempt in (1, 2):
                last_msg = ""
                if kind == "claude_code":
                    argv = _claude_argv(brain, cli, prompt, resume)
                else:
                    fd, last_msg = tempfile.mkstemp(prefix="glasshook-codex-", suffix=".txt")
                    os.close(fd)
                    argv = _codex_argv(brain, cli, prompt, resume, last_msg)
                rc, out, err, timed_out = _run_proc(argv, cwd, brain["_timeout_sec"])
                if kind == "claude_code":
                    sid, result, is_error = _extract_claude(out)
                else:
                    sid, result, is_error = _extract_codex(out, last_msg)
                    try:
                        os.remove(last_msg)
                    except OSError:
                        pass
                if timed_out:
                    error = f"timed out after {brain['_timeout_sec']}s"
                    break
                failed = rc != 0 or is_error or (not result and not sid)
                if resume and attempt == 1 and failed and (_looks_like_stale_session(out, err) or not sid):
                    _log_line(f"[brain-run] {run_id} resume failed for brain={brain_id}; retrying with a fresh session")
                    _set_session(brain_id, "")
                    resume = ""
                    continue
                resumed = bool(resume)
                if failed:
                    detail = (err or out or "").strip().splitlines()
                    error = f"{kind} exited with code {rc}" + (f": {' '.join(detail)[:300]}" if detail else "")
                    if result and is_error:
                        error += f" ({result[:200]})"
                break
        except Exception as e:  # noqa: BLE001 - report in the run record
            error = str(e) if isinstance(e, RuntimeError) else f"internal error: {type(e).__name__}"
        if sid and not error:
            _set_session(brain_id, sid)
        status = "failed" if error else "completed"
        finished = time.time()
        spoken = ""
        speak_info = None
        if brain["_speak_reply"]:
            if status == "completed":
                spoken = spoken_summary(result) or f"{brain['name']} terminou, sem resposta em texto."
            else:
                spoken = spoken_summary(f"{brain['name']} falhou: {error}", 200)
            try:
                speak_info = speak(spoken, only_if_bluetooth=False)
            except Exception as e:  # noqa: BLE001
                speak_info = {"delivered": False, "reason": f"error: {type(e).__name__}"}
        _update_run(
            run_id, status=status, finished_at=finished, duration_sec=round(finished - started, 2),
            exit_code=rc, session_id=sid or None, resumed=resumed, new_session_requested=fresh if 'fresh' in locals() else False,
            result=result[:CLI_RESULT_MAX_CHARS], error=error or None, spoken=spoken or None,
            speak_delivery=speak_info,
        )
        _log_line(f"[brain-run] {run_id} brain={brain_id} type={kind} status={status} "
                  f"session={'yes' if sid else 'no'} resumed={resumed} in {finished - started:.1f}s")


def queue_cli_run(brain: dict, command: str, context: str, vision_summary: str) -> dict:
    run_id = uuid.uuid4().hex[:12]
    run = {
        "run_id": run_id,
        "brain": brain["id"],
        "brain_name": brain["name"],
        "type": brain["_type"],
        "status": "queued",
        "command": command[:2000],
        "created_at": time.time(),
        "session_id": None,
        "result": None,
        "error": None,
    }
    with _RUNS_LOCK:
        _RUNS[run_id] = run
        while len(_RUNS) > RUNS_MAX:
            oldest = next(iter(_RUNS))
            if _RUNS[oldest]["status"] in ("queued", "running") and len(_RUNS) > RUNS_MAX:
                # keep in-flight runs; drop the oldest finished one if possible
                finished = next((k for k, v in _RUNS.items() if v["status"] not in ("queued", "running")), None)
                del _RUNS[finished or oldest]
            else:
                del _RUNS[oldest]
    threading.Thread(target=_execute_cli_run, args=(run_id, dict(brain), command, context, vision_summary),
                     daemon=True, name=f"brain-run-{run_id}").start()
    return {"ok": True, "queued": True, "brain": brain["id"], "brain_name": brain["name"],
            "type": brain["_type"], "run_id": run_id}


def runs_payload(run_id: str | None = None) -> tuple[int, dict]:
    with _RUNS_LOCK:
        if run_id is None:
            runs = [_run_public(r) for r in reversed(_RUNS.values())]
            return 200, {"ok": True, "runs": runs}
        run = _RUNS.get(run_id)
        if run is None:
            return 404, {"ok": False, "error": "run not found"}
        return 200, {"ok": True, "run": _run_public(run)}


def handle_grokbot(body: dict) -> tuple[int, dict]:
    command = body.get("command")
    if not isinstance(command, str) or not command.strip():
        return 400, {"ok": False, "error": "command is required"}
    payload = {
        "command": command.strip(),
        "context": str(body.get("context") or ""),
        "vision_summary": str(body.get("vision_summary") or ""),
        "source": "glasshook-ios",
    }
    target_url = CONFIG.webhook_url
    target_secret = CONFIG.webhook_secret
    brain_id = body.get("brain")
    routed_brain = None
    if isinstance(brain_id, str) and brain_id.strip():
        brain_id = brain_id.strip()[:64]
        brains = load_brains()
        match = next((b for b in brains if b["id"] == brain_id), None)
        if match is None:
            # tolerate the display name (voice models may pass it instead of the id)
            match = next((b for b in brains if b["name"].lower() == brain_id.lower()), None)
        if match is not None and match.get("_type") in CLI_BRAIN_TYPES:
            return 200, queue_cli_run(
                match, command.strip(), str(body.get("context") or ""), str(body.get("vision_summary") or "")
            )
        if match is not None and match.get("_webhook_url"):
            target_url = match["_webhook_url"]
            env_name = match.get("_webhook_secret_env")
            if env_name:
                target_secret = _env_secret(env_name)
            routed_brain = match
        # Brains without their own webhook go to the default webhook, tagged with the brain.
        payload["brain"] = match["id"] if match else brain_id
        payload["brain_name"] = match["name"] if match else ""
    if not target_secret:
        return 503, {"ok": False, "error": "WEBHOOK_SECRET not configured" if routed_brain is None else "brain webhook secret not configured"}
    if not target_url:
        return 503, {"ok": False, "error": "WEBHOOK_URL not configured"}
    status, _resp = _post_json(target_url, payload, target_secret, timeout=15)
    ok = 200 <= status < 300
    out: dict = {"ok": ok, "status_code": status}
    if "brain" in payload:
        out["brain"] = payload["brain"]
    if not ok:
        out["error"] = f"webhook HTTP {status}"
    return 200 if ok else 502, out


def handle_log(body: dict) -> tuple[int, dict]:
    text = body.get("text", "")
    if not isinstance(text, str):
        text = json.dumps(text, ensure_ascii=False)
    text = " ".join(text.splitlines())[:2000]
    source = body.get("source", "")
    ts = body.get("ts", "")
    prefix = "[ios-log]"
    if isinstance(source, str) and source and source != "glasshook-ios":
        prefix += f" ({source[:40]})"
    stamp = f" {ts[:40]}" if isinstance(ts, str) and ts else ""
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {prefix}{stamp} {_scrub(text)}", flush=True)
    return 200, {"ok": True}


_VOICE_ALLOWED = set("abcdefghijklmnopqrstuvwxyz0123456789_-")


def _openai_voice(value) -> str:
    if isinstance(value, str):
        v = value.strip().lower()
        if 0 < len(v) <= 40 and set(v) <= _VOICE_ALLOWED:
            return v
    return OPENAI_DEFAULT_VOICE


def handle_openai_session(body: dict) -> tuple[int, dict]:
    if not CONFIG.openai_api_key:
        return 503, {"ok": False, "error": "OPENAI_API_KEY not configured"}
    sdp = body.get("sdp")
    if not isinstance(sdp, str) or not sdp.strip():
        return 400, {"ok": False, "error": "sdp is required (WebRTC offer)"}
    if not sdp.lstrip().startswith("v=0"):
        return 400, {"ok": False, "error": "sdp does not look like an SDP offer"}
    with_video = _coerce_bool(body.get("with_video"), False)
    voice = _openai_voice(body.get("voice"))
    instructions = CONFIG.assistant_instructions
    extra = body.get("instructions")
    if isinstance(extra, str) and extra.strip():
        instructions += "\n\n" + extra.strip()[:OPENAI_EXTRA_INSTRUCTIONS_MAX]
    payload = {
        "session": {
            "model": OPENAI_LIVE_MODEL,
            "instructions": instructions,
            "delegation": {"type": "client"},
            "audio": {"output": {"voice": voice}},
        },
        "transport": {"type": "webrtc", "sdp": sdp},
    }
    has_video_m = "\nm=video" in sdp.replace("\r\n", "\n")
    status, resp = _post_json(OPENAI_LIVE_SESSIONS_URL, payload, CONFIG.openai_api_key, timeout=20)
    if status >= 300 or not isinstance(resp, dict):
        err = _short_upstream_error(status, resp)
        _log_line(f"[openai] live session failed: {err}")
        out_status = status if 400 <= status < 600 and status not in (401, 403) else 502
        return out_status, {"ok": False, "error": err, "upstream_status": status}
    transport = resp.get("transport") if isinstance(resp.get("transport"), dict) else {}
    session = resp.get("session") if isinstance(resp.get("session"), dict) else {}
    answer = transport.get("sdp")
    session_id = session.get("id") or resp.get("id") or ""
    if not isinstance(answer, str) or not answer.strip():
        _log_line("[openai] live session failed: upstream response missing answer SDP")
        return 502, {"ok": False, "error": "upstream response missing answer SDP"}
    _log_line(
        f"[openai] live session created id={str(session_id)[:64]} model={OPENAI_LIVE_MODEL} "
        f"voice={voice} video={'yes' if with_video else 'no'} offer_m_video={'yes' if has_video_m else 'no'}"
    )
    return 200, {"ok": True, "sdp": answer, "session_id": session_id}


ROUTES = {
    "/session": handle_session,
    "/vision": handle_vision,
    "/grokbot": handle_grokbot,
    "/log": handle_log,
}


# --------------------------------------------------------------------------- proactive audio
SSE_PING_SECONDS = 15
SPEAK_MAX_CHARS = 2000
ROUTE_NAME_MAX = 120
SMALL_BODY_MAX = 1024 * 1024
DEFAULT_VOICE = "pt-BR"
MCP_DEFAULT_PROTOCOL = "2025-03-26"


def _log_line(text: str) -> None:
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {_scrub(text)}", flush=True)


def _coerce_bool(value, default: bool) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    if isinstance(value, str):
        v = value.strip().lower()
        if v in ("1", "true", "yes", "on", "sim"):
            return True
        if v in ("0", "false", "no", "off", "nao", "não"):
            return False
    return default


def _preview(text: str, n: int = 60) -> str:
    t = " ".join(text.split())
    return t if len(t) <= n else t[: n - 1] + "…"


class SSEClient:
    def __init__(self, remote: str) -> None:
        self.client_id = uuid.uuid4().hex
        self.queue: queue.Queue = queue.Queue()
        self.remote = remote
        self.connected_at = time.time()
        self.last_seen = self.connected_at
        self.status_at = 0.0  # last POST /client-status
        self.bluetooth_connected = False
        self.glasses_connected = False
        self.route_name = ""
        self.only_if_bluetooth = True

    def public(self, now: float) -> dict:
        return {
            "client_id": self.client_id,
            "bluetooth_connected": self.bluetooth_connected,
            "glasses_connected": self.glasses_connected,
            "route_name": self.route_name or None,
            "only_if_bluetooth": self.only_if_bluetooth,
            "connected_seconds": int(now - self.connected_at),
            "last_seen_seconds": int(now - self.last_seen),
        }


class ClientRegistry:
    """Thread-safe registry of active SSE connections (one entry per connection)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._clients: dict[str, SSEClient] = {}

    def add(self, remote: str) -> SSEClient:
        client = SSEClient(remote)
        with self._lock:
            self._clients[client.client_id] = client
        return client

    def remove(self, client_id: str) -> None:
        with self._lock:
            self._clients.pop(client_id, None)

    def touch(self, client_id: str) -> None:
        with self._lock:
            c = self._clients.get(client_id)
            if c:
                c.last_seen = time.time()

    def update_status(self, client_id: str, body: dict) -> bool:
        with self._lock:
            c = self._clients.get(client_id)
            if c is None:
                return False
            c.bluetooth_connected = _coerce_bool(body.get("bluetooth_connected"), c.bluetooth_connected)
            c.glasses_connected = _coerce_bool(body.get("glasses_connected"), c.glasses_connected)
            c.only_if_bluetooth = _coerce_bool(body.get("only_if_bluetooth"), c.only_if_bluetooth)
            if "route_name" in body:
                rn = body.get("route_name")
                rn = "" if rn is None else str(rn)
                c.route_name = " ".join(rn.split())[:ROUTE_NAME_MAX]
            c.status_at = c.last_seen = time.time()
            return True

    def snapshot(self) -> list[SSEClient]:
        """Copies of the client objects' state (queues are shared, which is fine)."""
        with self._lock:
            return list(self._clients.values())


REGISTRY = ClientRegistry()


def _pick_primary(clients: list[SSEClient]) -> SSEClient | None:
    """Prefer the most recently updated client with Bluetooth audio, else the most recent one."""
    if not clients:
        return None
    key = lambda c: (c.status_at, c.connected_at)  # noqa: E731
    bt = [c for c in clients if c.bluetooth_connected]
    return max(bt or clients, key=key)


def status_snapshot() -> dict:
    now = time.time()
    clients = REGISTRY.snapshot()
    primary = _pick_primary(clients)
    return {
        "ok": True,
        "app_online": bool(clients),
        "connected_clients": len(clients),
        "bluetooth_connected": bool(primary and primary.bluetooth_connected),
        "glasses_connected": bool(primary and primary.glasses_connected),
        "route_name": (primary.route_name or None) if primary else None,
        "clients": [c.public(now) for c in sorted(clients, key=lambda c: c.connected_at)],
    }


class SpeakInputError(ValueError):
    pass


def validate_speak_args(args: dict) -> tuple[str, bool, str]:
    text = args.get("text")
    if not isinstance(text, str) or not text.strip():
        raise SpeakInputError("text is required (non-empty string)")
    text = text.strip()
    if len(text) > SPEAK_MAX_CHARS:
        raise SpeakInputError(f"text too long (max {SPEAK_MAX_CHARS} chars)")
    only_bt = _coerce_bool(args.get("only_if_bluetooth"), True)
    voice = args.get("voice")
    if not isinstance(voice, str) or not voice.strip():
        voice = DEFAULT_VOICE
    voice = voice.strip()[:32]
    return text, only_bt, voice


def speak(text: str, only_if_bluetooth: bool = True, voice: str = DEFAULT_VOICE) -> dict:
    clients = REGISTRY.snapshot()
    if not clients:
        _log_line(f"[speak] not delivered: app_offline ({_preview(text)!r})")
        return {"delivered": False, "reason": "app_offline", "connected_clients": 0}
    eligible = [c for c in clients if c.bluetooth_connected] if only_if_bluetooth else clients
    if not eligible:
        primary = _pick_primary(clients)
        _log_line(f"[speak] not delivered: no_bluetooth_audio ({_preview(text)!r})")
        return {
            "delivered": False,
            "reason": "no_bluetooth_audio",
            "connected_clients": len(clients),
            "route_name": (primary.route_name or None) if primary else None,
        }
    event = {
        "id": uuid.uuid4().hex,
        "text": text,
        "voice": voice,
        "only_if_bluetooth": only_if_bluetooth,
    }
    for c in eligible:
        c.queue.put(("speak", event))
    primary = _pick_primary(eligible)
    _log_line(f"[speak] queued to {len(eligible)} client(s): {_preview(text)!r}")
    return {
        "delivered": True,
        "clients": len(eligible),
        "route_name": (primary.route_name or None) if primary else None,
        "glasses_connected": any(c.glasses_connected for c in eligible),
    }


def handle_speak(body: dict) -> tuple[int, dict]:
    try:
        text, only_bt, voice = validate_speak_args(body)
    except SpeakInputError as e:
        return 400, {"delivered": False, "error": str(e)}
    return 200, speak(text, only_bt, voice)


# ---- MCP (Streamable HTTP, JSON-RPC 2.0) ----
MCP_TOOLS = [
    {
        "name": "glasses_status",
        "description": (
            "Check whether the GlassHook iOS app is connected and whether the user's "
            "smart glasses / Bluetooth audio are active."
        ),
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "glasses_speak",
        "description": "Speak a short message aloud into the user's smart glasses via the GlassHook iPhone app.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "text": {"type": "string", "description": "Message to speak (max 2000 chars)."},
                "only_if_bluetooth": {
                    "type": "boolean",
                    "default": True,
                    "description": "Only speak if Bluetooth audio (glasses/headphones) is active.",
                },
                "voice": {
                    "type": "string",
                    "default": DEFAULT_VOICE,
                    "description": "BCP-47 voice language, e.g. pt-BR.",
                },
            },
            "required": ["text"],
        },
    },
]


def _rpc_result(req_id, result: dict) -> dict:
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def _rpc_error(req_id, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


def _tool_text(payload: dict, is_error: bool = False) -> dict:
    return {
        "content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False)}],
        "isError": is_error,
    }


def mcp_dispatch(msg) -> dict | None:
    """Handle one JSON-RPC message. Returns a response dict, or None for notifications."""
    if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0" or not isinstance(msg.get("method"), str):
        req_id = msg.get("id") if isinstance(msg, dict) else None
        return _rpc_error(req_id, -32600, "Invalid Request")
    method = msg["method"]
    if "id" not in msg:  # notification (e.g. notifications/initialized)
        return None
    req_id = msg.get("id")
    params = msg.get("params") if isinstance(msg.get("params"), dict) else {}

    if method == "initialize":
        pv = params.get("protocolVersion")
        return _rpc_result(
            req_id,
            {
                "protocolVersion": pv if isinstance(pv, str) and pv else MCP_DEFAULT_PROTOCOL,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "glasshook-bridge", "version": "0.1.0"},
            },
        )
    if method == "ping":
        return _rpc_result(req_id, {})
    if method == "tools/list":
        return _rpc_result(req_id, {"tools": MCP_TOOLS})
    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
        if name == "glasses_status":
            return _rpc_result(req_id, _tool_text(status_snapshot()))
        if name == "glasses_speak":
            try:
                text, only_bt, voice = validate_speak_args(args)
            except SpeakInputError as e:
                return _rpc_result(req_id, _tool_text({"delivered": False, "error": str(e)}, True))
            return _rpc_result(req_id, _tool_text(speak(text, only_bt, voice)))
        return _rpc_error(req_id, -32602, f"Unknown tool: {str(name)[:80]}")
    return _rpc_error(req_id, -32601, f"Method not found: {method[:80]}")


class BridgeHandler(BaseHTTPRequestHandler):
    server_version = "glasses-bridge/1.0"
    protocol_version = "HTTP/1.1"

    # Log only method, path and status; never headers or bodies.
    def log_message(self, fmt: str, *args) -> None:  # noqa: A003
        sys.stderr.write(
            "%s %s %s\n"
            % (time.strftime("%Y-%m-%d %H:%M:%S"), self.address_string(), _scrub(fmt % args))
        )

    def _send_json(self, status: int, payload, headers: dict | None = None) -> None:
        data = _scrub(json.dumps(payload, ensure_ascii=False)).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _send_empty(self, status: int) -> None:
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _speak_authorized(self) -> bool:
        """Bearer SPEAK_BEARER_TOKEN for /speak, /status, /mcp. Never fails open."""
        token = CONFIG.speak_bearer_token
        if not token:
            return False
        auth = self.headers.get("Authorization", "")
        if not auth.lower().startswith("bearer "):
            return False
        supplied = auth[7:].strip()
        return bool(supplied) and hmac.compare_digest(supplied.encode(), token.encode())

    def _send_unauthorized(self) -> None:
        self._send_json(401, {"error": "unauthorized"}, {"WWW-Authenticate": 'Bearer realm="glasshook"'})

    def _read_raw_body(self, limit: int) -> bytes | None:
        """Read the request body; on invalid/oversized length send 413 and return None."""
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = -1
        if length < 0 or length > limit:
            self.close_connection = True
            self._send_json(413, {"ok": False, "error": "body too large or invalid length"})
            return None
        return self.rfile.read(length) if length else b""

    # ---- SSE ----
    def _peer_closed(self) -> bool:
        """True if the SSE client hung up (socket readable with EOF; clients never send after the request)."""
        try:
            readable, _, _ = select.select([self.connection], [], [], 0)
            if not readable:
                return False
            return self.connection.recv(1, socket.MSG_PEEK) == b""
        except (OSError, ValueError):
            return True

    def _sse_write(self, chunk: str) -> None:
        self.wfile.write(chunk.encode("utf-8"))
        self.wfile.flush()

    def _handle_events(self) -> None:
        if not self._authorized():
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return
        remote = self.client_address[0] if self.client_address else "?"
        client = REGISTRY.add(remote)
        cid = client.client_id
        # Close-delimited stream: no Content-Length, connection closes when we stop.
        self.close_connection = True
        _log_line(f"[sse] client connected id={cid[:8]} from {remote}")
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.send_header("X-Accel-Buffering", "no")
            self.end_headers()
            self._sse_write(f"event: connected\ndata: {json.dumps({'client_id': cid})}\n\n")
            last_write = time.monotonic()
            while True:
                try:
                    item = client.queue.get(timeout=1.0)
                except queue.Empty:
                    if self._peer_closed():
                        break
                    if time.monotonic() - last_write >= SSE_PING_SECONDS:
                        self._sse_write(": ping\n\n")
                        last_write = time.monotonic()
                        REGISTRY.touch(cid)
                    continue
                if item is None:
                    break
                event, data = item
                payload = _scrub(json.dumps(data, ensure_ascii=False))
                self._sse_write(f"event: {event}\ndata: {payload}\n\n")
                last_write = time.monotonic()
                REGISTRY.touch(cid)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            REGISTRY.remove(cid)
            alive = int(time.time() - client.connected_at)
            _log_line(f"[sse] client disconnected id={cid[:8]} from {remote} after {alive}s")

    def _handle_client_status(self) -> None:
        if not self._authorized():
            self._drain_body()
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return
        raw = self._read_raw_body(SMALL_BODY_MAX)
        if raw is None:
            return
        try:
            body = json.loads(raw.decode("utf-8")) if raw.strip() else {}
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"ok": False, "error": "invalid JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"ok": False, "error": "JSON object expected"})
            return
        cid = body.get("client_id")
        if not isinstance(cid, str) or not REGISTRY.update_status(cid, body):
            self._send_json(404, {"ok": False, "error": "unknown client"})
            return
        self._send_json(200, {"ok": True})

    def _handle_speak_post(self) -> None:
        if not self._speak_authorized():
            self._drain_body()
            self._send_unauthorized()
            return
        raw = self._read_raw_body(SMALL_BODY_MAX)
        if raw is None:
            return
        try:
            body = json.loads(raw.decode("utf-8")) if raw.strip() else {}
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"delivered": False, "error": "invalid JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"delivered": False, "error": "JSON object expected"})
            return
        status, payload = handle_speak(body)
        self._send_json(status, payload)

    def _handle_mcp_post(self) -> None:
        if not self._speak_authorized():
            self._drain_body()
            self._send_unauthorized()
            return
        raw = self._read_raw_body(SMALL_BODY_MAX)
        if raw is None:
            return
        try:
            msg = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, _rpc_error(None, -32700, "Parse error"))
            return
        extra: dict = {}
        if isinstance(msg, list):
            if not msg:
                self._send_json(400, _rpc_error(None, -32600, "Invalid Request"))
                return
            responses = [r for r in (mcp_dispatch(m) for m in msg) if r is not None]
            if not responses:
                self._send_empty(202)
                return
            self._send_json(200, responses)
            return
        response = mcp_dispatch(msg)
        if response is None:
            self._send_empty(202)
            return
        if isinstance(msg, dict) and msg.get("method") == "initialize":
            extra["Mcp-Session-Id"] = uuid.uuid4().hex
        self._send_json(200, response, extra)

    def _handle_openai_session_post(self) -> None:
        if not self._authorized():
            self._drain_body()
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return
        raw = self._read_raw_body(OPENAI_SESSION_MAX_BODY)
        if raw is None:
            return
        try:
            body = json.loads(raw.decode("utf-8")) if raw.strip() else {}
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"ok": False, "error": "invalid JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"ok": False, "error": "JSON object expected"})
            return
        try:
            status, payload = handle_openai_session(body)
        except UpstreamError as e:
            _log_line(f"[openai] live session failed: {e}")
            status, payload = e.status, {"ok": False, "error": str(e)}
        except Exception as e:  # pragma: no cover - defensive
            status, payload = 500, {"ok": False, "error": f"internal error: {type(e).__name__}"}
        self._send_json(status, payload)

    def _authorized(self) -> bool:
        token = CONFIG.bridge_token
        if not token:
            return True
        supplied = self.headers.get("X-Bridge-Token", "")
        if not supplied:
            auth = self.headers.get("Authorization", "")
            if auth.lower().startswith("bearer "):
                supplied = auth[7:].strip()
        return bool(supplied) and hmac.compare_digest(supplied.encode(), token.encode())

    def _path(self) -> str:
        return self.path.split("?", 1)[0].rstrip("/") or "/"

    def do_GET(self) -> None:  # noqa: N802
        path = self._path()
        if path in ("/health", "/"):
            self._send_json(
                200,
                {
                    "ok": True,
                    "version": BRIDGE_VERSION,
                    "has_xai_key": bool(CONFIG.xai_api_key),
                    "has_webhook_secret": bool(CONFIG.webhook_secret),
                    "has_openai_key": bool(CONFIG.openai_api_key),
                    "port": CONFIG.port,
                },
            )
            return
        if path == "/brains":
            if not self._authorized():
                self._send_json(401, {"ok": False, "error": "unauthorized"})
                return
            self._send_json(200, brains_payload())
            return
        if path == "/runs" or path.startswith("/runs/"):
            if not self._authorized():
                self._send_json(401, {"ok": False, "error": "unauthorized"})
                return
            run_id = path[len("/runs/"):] if path.startswith("/runs/") else None
            if run_id is not None and (not run_id or "/" in run_id):
                self._send_json(404, {"ok": False, "error": "run not found"})
                return
            self._send_json(*runs_payload(run_id))
            return
        if path == "/events":
            self._handle_events()
            return
        if path == "/status":
            if not self._speak_authorized():
                self._send_unauthorized()
                return
            self._send_json(200, status_snapshot())
            return
        if path == "/mcp":
            self._send_json(405, {"error": "method not allowed; use POST"}, {"Allow": "POST"})
            return
        if path in ROUTES or path in ("/speak", "/client-status", "/openai/session"):
            self._send_json(405, {"ok": False, "error": "use POST"})
            return
        self._send_json(404, {"ok": False, "error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        path = self._path()
        if path == "/speak":
            self._handle_speak_post()
            return
        if path == "/mcp":
            self._handle_mcp_post()
            return
        if path == "/client-status":
            self._handle_client_status()
            return
        if path == "/openai/session":
            self._handle_openai_session_post()
            return
        handler = ROUTES.get(path)
        if handler is None:
            self._drain_body()
            self._send_json(404, {"ok": False, "error": "not found"})
            return
        if not self._authorized():
            self._drain_body()
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = -1
        if length < 0 or length > MAX_BODY_BYTES:
            self.close_connection = True
            self._send_json(413, {"ok": False, "error": "body too large or invalid length"})
            return
        raw = self.rfile.read(length) if length else b""
        body: dict = {}
        if raw.strip():
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError):
                self._send_json(400, {"ok": False, "error": "invalid JSON"})
                return
            if not isinstance(parsed, dict):
                self._send_json(400, {"ok": False, "error": "JSON object expected"})
                return
            body = parsed
        try:
            status, payload = handler(body)
        except UpstreamError as e:
            status, payload = e.status, {"ok": False, "error": str(e)}
        except Exception as e:  # pragma: no cover - defensive
            status, payload = 500, {"ok": False, "error": f"internal error: {type(e).__name__}"}
        self._send_json(status, payload)

    def _drain_body(self) -> None:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if 0 < length <= MAX_BODY_BYTES:
            self.rfile.read(length)
        elif length:
            self.close_connection = True


def main() -> None:
    server = ThreadingHTTPServer((CONFIG.host, CONFIG.port), BridgeHandler)
    server.daemon_threads = True
    print(
        f"glasses-bridge listening on http://{CONFIG.host}:{CONFIG.port} "
        f"(env_file={'yes' if CONFIG.env_file_loaded else 'no'}, "
        f"xai_key={'set' if CONFIG.xai_api_key else 'missing'}, "
        f"openai_key={'set' if CONFIG.openai_api_key else 'missing'}, "
        f"webhook_secret={'set' if CONFIG.webhook_secret else 'missing'}, "
        f"bridge_token={'set' if CONFIG.bridge_token else 'off'}, "
        f"speak_token={'set' if CONFIG.speak_bearer_token else 'missing'})",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
