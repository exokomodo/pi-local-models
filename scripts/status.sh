#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -f "$REPO_ROOT/.env" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
    key="${line%%=*}"
    val="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ "$val" =~ ^\"(.*)\"$ || "$val" =~ ^\'(.*)\'$ ]]; then
      val="${BASH_REMATCH[1]}"
    fi
    if [[ -z "${!key+x}" ]]; then
      export "$key=$val"
    fi
  done < "$REPO_ROOT/.env"
fi

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8080}"
PROVIDER_ID="${PROVIDER_ID:-local-llama}"
PID_FILE="$REPO_ROOT/.run/llama-server.pid"

echo "=== llama-server router (http://$HOST:$PORT) ==="
if [[ -f "$PID_FILE" ]]; then
  PID="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [[ -n "$PID" ]] && kill -0 "$PID" 2>/dev/null; then
    echo "Daemon PID : $PID (running)"
  else
    echo "Daemon PID : stale ($PID)"
  fi
fi

if curl -sf "http://$HOST:$PORT/health" >/dev/null 2>&1; then
  echo "Health     : ok"
  MODELS_JSON="$(curl -sf "http://$HOST:$PORT/v1/models")"
  python3 - "$MODELS_JSON" <<'PY'
import json, sys
data = json.loads(sys.argv[1]).get("data", [])
print(f"Models     : {len(data)}")
for m in data:
    status = (m.get("status") or {}).get("value", "unknown")
    mods = ",".join((m.get("architecture") or {}).get("input_modalities") or ["text"])
    ctx = m.get("context_length", "?")
    print(f"  - {m.get('id')}  [{status}]  input={mods}  native_ctx={ctx}")
PY
else
  echo "Health     : unreachable (run 'make up' or 'make start')"
fi

echo ""
echo "=== Pi configuration ==="
if command -v pi >/dev/null 2>&1; then
  echo "pi binary  : $(command -v pi) ($(pi --version 2>/dev/null || echo 'unknown'))"
else
  echo "pi binary  : not installed (npm i -g @earendil-works/pi-coding-agent)"
fi

PI_JSON="${PI_MODELS_JSON:-${PI_CODING_AGENT_DIR:+$PI_CODING_AGENT_DIR/models.json}}"
PI_JSON="${PI_JSON:-$HOME/.pi/agent/models.json}"
if [[ -f "$PI_JSON" ]]; then
  python3 - "$PI_JSON" "$PROVIDER_ID" <<'PY'
import json, sys
path, pid = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
prov = (data.get("providers") or {}).get(pid)
if not prov:
    print(f"models.json: {path} (provider '{pid}' not registered; run 'make sync')")
else:
    ms = prov.get("models") or []
    print(f"models.json: {path} -> '{pid}' ({prov.get('baseUrl')}, {len(ms)} model(s))")
    for m in ms:
        print(f"  - {pid}/{m.get('id')}  (ctx={m.get('contextWindow')})")
PY
else
  echo "models.json: $PI_JSON (not created yet; run 'make sync')"
fi
