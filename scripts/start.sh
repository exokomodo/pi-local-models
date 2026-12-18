#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Load optional .env without clobbering explicitly passed env vars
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
MODELS_DIR="${MODELS_DIR:-$REPO_ROOT/models}"
CTX_SIZE="${CTX_SIZE:-40960}"
GPU_LAYERS="${GPU_LAYERS:-999}"
MODELS_MAX="${MODELS_MAX:-1}"
PARALLEL="${PARALLEL:-1}"
FLASH_ATTN="${FLASH_ATTN:-on}"
KV_CACHE_TYPE="${KV_CACHE_TYPE:-q8_0}"
SLEEP_IDLE_SECONDS="${SLEEP_IDLE_SECONDS:-0}"
PRESET_FILE="${PRESET_FILE:-}"
PROVIDER_ID="${PROVIDER_ID:-local-llama}"
API_KEY="${API_KEY:-llama-local}"
REQUIRE_API_KEY="${REQUIRE_API_KEY:-0}"
EXTRA_LLAMA_ARGS="${EXTRA_LLAMA_ARGS:-}"

DAEMON=0
ALLOW_EMPTY=0
NO_SYNC=0

for arg in "$@"; do
  case "$arg" in
    -d|--daemon) DAEMON=1 ;;
    --allow-empty) ALLOW_EMPTY=1 ;;
    --no-sync) NO_SYNC=1 ;;
    -h|--help)
      cat <<EOF
Usage: $(basename "$0") [--daemon] [--allow-empty] [--no-sync]

Starts llama-server in multi-model router mode serving all GGUF models in
MODELS_DIR (default: ./models) and syncs them into Pi's models.json.
EOF
      exit 0
      ;;
    *)
      echo "error: unknown option '$arg'" >&2
      exit 1
      ;;
  esac
done

if ! command -v llama-server >/dev/null 2>&1; then
  cat >&2 <<EOF
error: llama-server not found in PATH.
Install llama.cpp first:
  macOS (Homebrew): brew install llama.cpp
  Other platforms:  https://github.com/ggml-org/llama.cpp/releases
EOF
  exit 1
fi

if [[ ! -d "$MODELS_DIR" ]]; then
  echo "error: MODELS_DIR does not exist: $MODELS_DIR" >&2
  exit 1
fi

if [[ "$ALLOW_EMPTY" -eq 0 ]]; then
  if ! find -L "$MODELS_DIR" -maxdepth 2 -type f -name '*.gguf' ! -iname '*mmproj*' -print -quit | grep -q .; then
    cat >&2 <<EOF
error: no .gguf model files found in $MODELS_DIR

Place single .gguf files or per-model subdirectories (for multimodal/multi-shard
models) in $MODELS_DIR, or set MODELS_DIR=/path/to/models in .env.
(Pass --allow-empty to start the router anyway.)
EOF
    exit 1
  fi
fi

RUN_DIR="$REPO_ROOT/.run"
PID_FILE="$RUN_DIR/llama-server.pid"
LOG_FILE="$RUN_DIR/llama-server.log"
mkdir -p "$RUN_DIR"

if [[ -f "$PID_FILE" ]]; then
  EXISTING_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [[ -n "$EXISTING_PID" ]] && kill -0 "$EXISTING_PID" 2>/dev/null; then
    echo "llama-server is already running (PID $EXISTING_PID) on http://$HOST:$PORT"
    if [[ "$NO_SYNC" -eq 0 ]]; then
      python3 "$SCRIPT_DIR/sync-pi.py"
    fi
    exit 0
  fi
  rm -f "$PID_FILE"
fi

CMD=(
  llama-server
  --models-dir "$MODELS_DIR"
  --models-max "$MODELS_MAX"
  --jinja
  --host "$HOST"
  --port "$PORT"
  -ngl "$GPU_LAYERS"
  -np "$PARALLEL"
)

if [[ -n "$FLASH_ATTN" ]]; then
  CMD+=(-fa "$FLASH_ATTN")
fi

if [[ -n "$KV_CACHE_TYPE" ]]; then
  CMD+=(-ctk "$KV_CACHE_TYPE" -ctv "$KV_CACHE_TYPE")
fi

if [[ "$CTX_SIZE" != "0" ]]; then
  CMD+=(-c "$CTX_SIZE")
fi

if [[ -n "$PRESET_FILE" ]]; then
  CMD+=(--models-preset "$PRESET_FILE")
fi

if [[ "$SLEEP_IDLE_SECONDS" != "0" ]]; then
  CMD+=(--sleep-idle-seconds "$SLEEP_IDLE_SECONDS")
fi

if [[ "$REQUIRE_API_KEY" == "1" && -n "$API_KEY" ]]; then
  CMD+=(--api-key "$API_KEY")
fi

if [[ -n "$EXTRA_LLAMA_ARGS" ]]; then
  # shellcheck disable=SC2206
  EXTRA_ARR=($EXTRA_LLAMA_ARGS)
  CMD+=("${EXTRA_ARR[@]}")
fi

wait_for_health() {
  local health_url="http://$HOST:$PORT/health"
  for _ in $(seq 1 60); do
    if curl -sf "$health_url" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

echo "Starting llama-server router on http://$HOST:$PORT"
echo "  MODELS_DIR : $MODELS_DIR"
echo "  CTX_SIZE   : $CTX_SIZE (GPU_LAYERS=$GPU_LAYERS, MODELS_MAX=$MODELS_MAX, NP=$PARALLEL, FA=$FLASH_ATTN, KV=$KV_CACHE_TYPE)"

if [[ "$DAEMON" -eq 1 ]]; then
  nohup "${CMD[@]}" > "$LOG_FILE" 2>&1 &
  SERVER_PID=$!
  echo "$SERVER_PID" > "$PID_FILE"

  if ! wait_for_health; then
    echo "error: llama-server did not become healthy. Recent logs ($LOG_FILE):" >&2
    tail -n 30 "$LOG_FILE" >&2 || true
    kill "$SERVER_PID" 2>/dev/null || true
    rm -f "$PID_FILE"
    exit 1
  fi

  echo "llama-server is up (PID $SERVER_PID). Logs: $LOG_FILE"
  if [[ "$NO_SYNC" -eq 0 ]]; then
    python3 "$SCRIPT_DIR/sync-pi.py"
  fi
  echo ""
  echo "Ready for Pi & T3 Code:"
  echo "  - In T3 Code: enable the Pi provider in Settings, then pick a '$PROVIDER_ID' model."
  echo "  - In CLI:     pi --provider $PROVIDER_ID"
  echo "  - Stop later: make stop"
else
  "${CMD[@]}" &
  SERVER_PID=$!
  trap 'kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true' INT TERM EXIT

  if wait_for_health; then
    if [[ "$NO_SYNC" -eq 0 ]]; then
      python3 "$SCRIPT_DIR/sync-pi.py" || true
    fi
    echo "Router ready at http://$HOST:$PORT (Ctrl+C to stop)"
  fi

  wait "$SERVER_PID"
fi
