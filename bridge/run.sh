#!/usr/bin/env bash
# glasses-bridge launcher.
#   ./run.sh          -> foreground
#   ./run.sh bg       -> background (bridge.pid + bridge.log)
#   ./run.sh stop     -> stop background instance
#   ./run.sh status   -> show status (+ /health)
#   ./run.sh connector [on|url|status|rotate|off]
#                     -> publish /mcp for Claude custom connectors (Tailscale Funnel, port 443)
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="${PYTHON:-python3}"
SCRIPT="$DIR/glasses_bridge.py"
PID_FILE="$DIR/bridge.pid"
LOG_FILE="$DIR/bridge.log"

port() {
  local p=""
  if [[ -f "$DIR/.env" ]]; then
    p="$(grep -E '^[[:space:]]*(BRIDGE_)?PORT=' "$DIR/.env" | tail -n1 | cut -d= -f2- | tr -d '[:space:]"'"'" || true)"
  fi
  echo "${p:-${BRIDGE_PORT:-${PORT:-8799}}}"
}

running_pid() {
  if [[ -f "$PID_FILE" ]]; then
    local pid
    pid="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      echo "$pid"
      return 0
    fi
  fi
  return 1
}

case "${1:-fg}" in
  fg|foreground)
    exec "$PY" -u "$SCRIPT"
    ;;
  bg|background|start)
    if pid="$(running_pid)"; then
      echo "glasses-bridge already running (pid $pid)"
      exit 0
    fi
    nohup "$PY" -u "$SCRIPT" >>"$LOG_FILE" 2>&1 &
    echo $! >"$PID_FILE"
    sleep 1
    if pid="$(running_pid)"; then
      echo "glasses-bridge started (pid $pid, port $(port), log $LOG_FILE)"
    else
      echo "glasses-bridge failed to start; see $LOG_FILE" >&2
      rm -f "$PID_FILE"
      exit 1
    fi
    ;;
  stop)
    if pid="$(running_pid)"; then
      kill "$pid"
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.3
      done
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid" || true
      echo "glasses-bridge stopped (pid $pid)"
    else
      echo "glasses-bridge not running"
    fi
    rm -f "$PID_FILE"
    ;;
  status)
    if pid="$(running_pid)"; then
      echo "glasses-bridge running (pid $pid, port $(port))"
      curl -s -m 3 "http://127.0.0.1:$(port)/health" || true
      echo
    else
      echo "glasses-bridge not running"
      exit 1
    fi
    ;;
  connector)
    shift
    exec "$PY" "$DIR/connector.py" "$@"
    ;;
  *)
    echo "usage: $0 [fg|bg|stop|status|connector]" >&2
    exit 2
    ;;
esac
