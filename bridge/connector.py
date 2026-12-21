#!/usr/bin/env python3
"""Publish the bridge's MCP endpoint for Claude custom connectors via Tailscale Funnel.

Stdlib only. Usually run through the launcher:

  ./run.sh connector           -> set up (idempotent) and print the connector URL
  ./run.sh connector url       -> print the connector URL
  ./run.sh connector status    -> show what is published
  ./run.sh connector rotate    -> new secret, republish, print the new URL
  ./run.sh connector off       -> stop publishing (the bridge keeps running)

What "on" does:
  1. Creates MCP_URL_SECRET in bridge/.env if it is missing (random, 43 chars).
  2. Starts the bridge, or restarts it so it picks up the secret.
  3. Checks that Tailscale is running and that HTTPS port 443 is free on this device.
     Port 443 because Claude's connector backend did not reach Funnel's other ports in testing.
  4. Publishes ONLY /mcp/<secret> with Tailscale Funnel. Nothing else of the bridge
     becomes public. If Funnel is not enabled on the tailnet yet, Tailscale prints an
     approval link and waits until you open it.
  5. Calls glasses_status through the published URL and prints the URL to paste into
     Claude > Settings > Connectors > Add custom connector.

The URL contains the secret: treat it like a password. `rotate` replaces it.

Environment:
  TAILSCALE         path to the tailscale CLI (default: from PATH, or the macOS app)
  TAILSCALE_SOCKET  tailscaled socket to use, for a second tailscaled dedicated to the
                    connector when port 443 is taken on the main node (see README)
"""

from __future__ import annotations

import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ENV_FILE = HERE / ".env"
RUN_SH = HERE / "run.sh"
SECRET_KEY = "MCP_URL_SECRET"
SECRET_MIN_LEN = 32
HTTPS_PORT = 443  # Claude's connector backend did not reach Funnel ports 8443/10000 in testing
MAC_APP_CLI = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"


class ConnectorError(Exception):
    pass


# --------------------------------------------------------------------------- .env

def _env_lines() -> list[str]:
    if not ENV_FILE.exists():
        raise ConnectorError(
            f"{ENV_FILE} not found. Copy .env.example to .env first (and set SPEAK_BEARER_TOKEN if you use /speak)."
        )
    return ENV_FILE.read_text(encoding="utf-8").splitlines()


def env_get(name: str) -> str:
    value = ""
    for line in _env_lines():
        m = re.match(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$", line)
        if m and m.group(1) == name:
            value = m.group(2).strip().strip('"').strip("'")
    return value or os.environ.get(name, "")


def env_set(name: str, value: str) -> None:
    lines = _env_lines()
    out, done = [], False
    for line in lines:
        if re.match(rf"^\s*(?:export\s+)?{re.escape(name)}\s*=", line):
            if not done:
                out.append(f"{name}={value}")
                done = True
            continue
        out.append(line)
    if not done:
        out += ["", "# Secret path for the public MCP endpoint (Claude custom connector). Managed by ./run.sh connector.",
                f"{name}={value}"]
    tmp = ENV_FILE.with_name(".env.tmp")
    tmp.write_text("\n".join(out) + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, ENV_FILE)


def bridge_port() -> int:
    raw = env_get("BRIDGE_PORT") or env_get("PORT") or "8799"
    try:
        return int(raw)
    except ValueError:
        return 8799


# --------------------------------------------------------------------------- bridge

def _rpc(url: str, method: str, params: dict | None = None, timeout: float = 15) -> tuple[int, dict]:
    body = {"jsonrpc": "2.0", "id": 1, "method": method}
    if params is not None:
        body["params"] = params
    req = urllib.request.Request(
        url,
        data=json.dumps(body).encode(),
        method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json, text/event-stream"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, {}


def _local_ok(port: int, secret: str) -> bool:
    try:
        status, _ = _rpc(f"http://127.0.0.1:{port}/mcp/{secret}", "tools/list", timeout=3)
    except (urllib.error.URLError, OSError):
        return False
    return status == 200


def _run_sh(*args: str) -> None:
    subprocess.run(["bash", str(RUN_SH), *args], check=True)


def ensure_bridge(port: int, secret: str) -> None:
    if _local_ok(port, secret):
        return
    running = subprocess.run(["bash", str(RUN_SH), "status"], capture_output=True).returncode == 0
    print("Restarting the bridge so it loads the connector secret..." if running else "Starting the bridge...")
    if running:
        _run_sh("stop")
    _run_sh("bg")
    for _ in range(20):
        if _local_ok(port, secret):
            return
        time.sleep(0.5)
    raise ConnectorError(
        f"The bridge does not answer on http://127.0.0.1:{port}/mcp/<secret>. "
        "If it was started some other way (not ./run.sh bg), restart it yourself and run this again. "
        f"Check {HERE / 'bridge.log'}."
    )


# --------------------------------------------------------------------------- tailscale

def tailscale_cli() -> list[str]:
    found = os.environ.get("TAILSCALE") or shutil.which("tailscale")
    if not found and Path(MAC_APP_CLI).exists():
        found = MAC_APP_CLI
    if not found:
        raise ConnectorError("Tailscale is not installed. Install it from https://tailscale.com/download and sign in.")
    sock = os.environ.get("TAILSCALE_SOCKET", "").strip()
    return [found, f"--socket={sock}"] if sock else [found]


def ts_json(cli: list[str], *args: str) -> dict:
    p = subprocess.run([*cli, *args, "--json"], capture_output=True, text=True)
    if p.returncode != 0:
        raise ConnectorError(f"`tailscale {' '.join(args)}` failed: {p.stderr.strip() or p.stdout.strip()}")
    return json.loads(p.stdout or "{}")


def ts_hostname(cli: list[str]) -> str:
    st = ts_json(cli, "status")
    if st.get("BackendState") != "Running":
        raise ConnectorError(f"Tailscale is not connected (state: {st.get('BackendState')}). Run `tailscale up`.")
    name = ((st.get("Self") or {}).get("DNSName") or "").rstrip(".")
    if not name:
        raise ConnectorError("Could not read this device's Tailscale DNS name. Enable MagicDNS and HTTPS certificates in the Tailscale admin console.")
    return name


def _ours(handler: dict, port: int) -> bool:
    proxy = (handler or {}).get("Proxy", "")
    return proxy.startswith(f"http://127.0.0.1:{port}/mcp/")


def our_handlers(serve: dict, host: str, port: int) -> list[str]:
    handlers = ((serve.get("Web") or {}).get(f"{host}:{HTTPS_PORT}") or {}).get("Handlers") or {}
    return [path for path, h in handlers.items() if path.startswith("/mcp/") and _ours(h, port)]


def check_port_free(serve: dict, host: str, port: int) -> None:
    """Raise if HTTPS 443 on this device serves anything that is not ours."""
    for session in (serve.get("Foreground") or {}).values():
        if str(HTTPS_PORT) in (session.get("TCP") or {}):
            raise ConnectorError(_port_busy_msg(host, "another program is running `tailscale serve` on it in the foreground"))
    tcp = (serve.get("TCP") or {}).get(str(HTTPS_PORT)) or {}
    if tcp.get("TCPForward"):
        raise ConnectorError(_port_busy_msg(host, f"it forwards raw TCP to {tcp['TCPForward']}"))
    handlers = ((serve.get("Web") or {}).get(f"{host}:{HTTPS_PORT}") or {}).get("Handlers") or {}
    others = [path for path, h in handlers.items() if not (path.startswith("/mcp/") and _ours(h, port))]
    if others:
        raise ConnectorError(_port_busy_msg(
            host, f"it already serves {', '.join(sorted(others))}, which Funnel would also make public"))


def _port_busy_msg(host: str, why: str) -> str:
    return (
        f"HTTPS port {HTTPS_PORT} on {host} is in use: {why}.\n"
        "The Claude connector needs port 443, and Funnel publishes a whole port, "
        "so the connector cannot share it.\n"
        "Fix: move the other service to another port (for example `tailscale serve --https=8443 ...`) "
        "and run this again, or see 'Port 443 is taken' in the README."
    )


def funnel_on(cli: list[str], host: str, port: int, secret: str) -> None:
    serve = ts_json(cli, "serve", "status")
    check_port_free(serve, host, port)
    target = f"/mcp/{secret}"
    for stale in our_handlers(serve, host, port):
        if stale != target:  # an older secret after `rotate`
            subprocess.run([*cli, "funnel", f"--https={HTTPS_PORT}", f"--set-path={stale}", "off"],
                           capture_output=True)
    funnel_hosts = serve.get("AllowFunnel") or {}
    if target in our_handlers(serve, host, port) and funnel_hosts.get(f"{host}:{HTTPS_PORT}"):
        return
    print("Publishing only the MCP path with Tailscale Funnel.")
    print("If Tailscale prints a link, open it to enable Funnel on your tailnet; this waits until you do.")
    p = subprocess.run(
        [*cli, "funnel", "--bg", f"--https={HTTPS_PORT}", f"--set-path={target}",
         f"http://127.0.0.1:{port}{target}"],
        capture_output=True, text=True,
    )
    out = (p.stdout + p.stderr).replace(secret, "<secret>")
    if p.returncode != 0:
        raise ConnectorError(f"tailscale funnel failed:\n{out.strip()}")


def funnel_off(cli: list[str], host: str, port: int) -> int:
    serve = ts_json(cli, "serve", "status")
    paths = our_handlers(serve, host, port)
    for path in paths:
        subprocess.run([*cli, "funnel", f"--https={HTTPS_PORT}", f"--set-path={path}", "off"],
                       capture_output=True, check=False)
    return len(paths)


def verify_public(url: str) -> dict | None:
    """Call glasses_status through the published URL (retries while the certificate is issued).

    Returns None when only this machine cannot resolve the name yet (a brand-new node name can
    take a few minutes to reach the local resolver even though public DNS already has it).
    """
    last, unresolved = "", False
    for _ in range(12):
        try:
            status, body = _rpc(url, "tools/call", {"name": "glasses_status", "arguments": {}}, timeout=20)
            if status == 200 and "result" in body:
                text = body["result"]["content"][0]["text"]
                return json.loads(text)
            last = f"HTTP {status}"
        except (urllib.error.URLError, OSError) as e:
            unresolved = isinstance(getattr(e, "reason", None), socket.gaierror)
            last = "name not resolvable from this machine yet" if unresolved else type(e).__name__
        time.sleep(5)
    if unresolved:
        return None
    raise ConnectorError(f"The published URL did not answer ({last}). Run `./run.sh connector status` and try again in a minute.")


# --------------------------------------------------------------------------- commands

def ensure_secret(rotate: bool = False) -> str:
    secret = env_get(SECRET_KEY)
    if rotate or len(secret) < SECRET_MIN_LEN or not re.fullmatch(r"[A-Za-z0-9_-]+", secret):
        secret = secrets.token_urlsafe(32)
        env_set(SECRET_KEY, secret)
        print(("Rotated" if rotate else "Created") + f" {SECRET_KEY} in {ENV_FILE}.")
    return secret


def cmd_on(rotate: bool = False) -> int:
    cli = tailscale_cli()
    host = ts_hostname(cli)
    port = bridge_port()
    secret = ensure_secret(rotate)
    ensure_bridge(port, secret)
    funnel_on(cli, host, port, secret)
    url = f"https://{host}/mcp/{secret}"
    status = verify_public(url)
    if status is None:
        print("\nwarning: this machine cannot resolve the new name yet, so the self-check was skipped. "
              "Funnel is set up; check again later with `./run.sh connector status`.")
    else:
        print(f"\nglasses_status through the published URL: app_online={status.get('app_online')}, "
              f"glasses_connected={status.get('glasses_connected')}")
    print("\nPaste this into Claude > Settings > Connectors > Add custom connector (leave OAuth fields empty):\n")
    print(f"  {url}\n")
    print("This URL is a password. Rotate it with `./run.sh connector rotate`; stop with `./run.sh connector off`.")
    print("A brand-new Funnel name can take a few minutes to resolve on the public internet.")
    return 0


def cmd_url() -> int:
    secret = env_get(SECRET_KEY)
    if len(secret) < SECRET_MIN_LEN:
        raise ConnectorError("No connector secret yet. Run `./run.sh connector` first.")
    print(f"https://{ts_hostname(tailscale_cli())}/mcp/{secret}")
    return 0


def cmd_status() -> int:
    cli = tailscale_cli()
    host = ts_hostname(cli)
    port = bridge_port()
    serve = ts_json(cli, "serve", "status")
    paths = our_handlers(serve, host, port)
    public = bool((serve.get("AllowFunnel") or {}).get(f"{host}:{HTTPS_PORT}"))
    secret = env_get(SECRET_KEY)
    current = f"/mcp/{secret}" in paths if secret else False
    print(f"device:       {host}")
    print(f"published:    {'yes' if paths else 'no'}{' (public via Funnel)' if paths and public else ''}")
    print(f"secret path:  {'current' if current else ('stale - run ./run.sh connector' if paths else '-')}")
    print(f"bridge local: {'ok' if secret and _local_ok(port, secret) else 'not answering on the secret path'}")
    try:
        check_port_free(serve, host, port)
        print(f"port {HTTPS_PORT}:     free for the connector")
    except ConnectorError as e:
        print(f"port {HTTPS_PORT}:     BLOCKED - {str(e).splitlines()[0]}")
    return 0


def cmd_off() -> int:
    cli = tailscale_cli()
    n = funnel_off(cli, ts_hostname(cli), bridge_port())
    print("Stopped publishing the MCP endpoint." if n else "Nothing was published.")
    return 0


def main(argv: list[str]) -> int:
    cmd = argv[0] if argv else "on"
    commands = {
        "on": cmd_on,
        "rotate": lambda: cmd_on(rotate=True),
        "url": cmd_url,
        "status": cmd_status,
        "off": cmd_off,
    }
    if cmd not in commands:
        print("usage: ./run.sh connector [on|url|status|rotate|off]", file=sys.stderr)
        return 2
    try:
        return commands[cmd]()
    except ConnectorError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as e:
        print(f"error: command failed: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
