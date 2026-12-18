# pi-local-models

Drop open-weight `.gguf` models into `./models/`, run one command, and use them locally through **Pi** and **T3 Code** (or any OpenAI-compatible client).

Powered by `llama-server` in **multi-model router mode** (`--models-dir`), which discovers models automatically, pairs vision projectors (`mmproj*.gguf`) when present, and loads/unloads models on demand so your laptop stays within RAM/VRAM limits.

## Prerequisites

- **`llama.cpp`** (`llama-server` with router support):
  ```bash
  brew install llama.cpp
  ```
  *(Or grab a prebuilt binary from [ggml-org/llama.cpp releases](https://github.com/ggml-org/llama.cpp/releases).)*
- **Python 3** (stdlib only—no `pip install` required)
- **Pi** (`@earendil-works/pi-coding-agent`) if using Pi / T3 Code

## Quickstart

### 1. Clone and add your `.gguf` models

```bash
git clone https://github.com/exokomodo/pi-local-models.git
cd pi-local-models
```

Drop `.gguf` models into `models/` (git-ignored). Single-file models go directly inside `models/`; multimodal or multi-shard models go in their own subdirectory:

```text
models/
├── my-model-Q4_K_M.gguf
├── Qwen3.5-9B/
│   ├── Qwen3.5-9B-UD-Q5_K_XL.gguf
│   └── mmproj-F16.gguf
└── DeepSeek-R1-0528-Qwen3-8B/
    └── DeepSeek-R1-0528-Qwen3-8B-UD-Q5_K_XL.gguf
```

> **Tip:** Already have models stored on an external drive or archive folder? Either symlink them into `models/` or copy `.env.example` to `.env` and set `MODELS_DIR=/path/to/your/models`.

### 2. Start the router and sync Pi

```bash
make up        # Starts llama-server in the background and registers all models in ~/.pi/agent/models.json
# or: make start  (runs in the foreground; Ctrl+C to stop)
```

Verify everything is discovered and registered:

```bash
make status
```

### 3. Use in T3 Code or Pi

- **T3 Code:**
  1. Open **Settings → Providers** and enable **Pi**.
  2. Pick any model under **`local-llama`** (for example `local-llama/Qwen3.5-9B`).
  3. Send a message—`llama-server` automatically loads the requested model onto GPU (and with `MODELS_MAX=1`, unloads the previous model first).
- **Pi CLI:**
  ```bash
  pi --provider local-llama
  # Or inside Pi, run /model to switch between any local model
  ```
- **Native Pi `/llama` manager (optional):** You can also point Pi's built-in llama.cpp manager at the exact same router:
  ```bash
  export LLAMA_BASE_URL=http://127.0.0.1:8080
  pi
  ```

## How It Works

1. **`scripts/start.sh`** launches `llama-server --models-dir ./models --models-max 1 --jinja --host 127.0.0.1 --port 8080 -ngl 999 -np 1 -fa on -ctk q8_0 -ctv q8_0 -c 40960`.
   - `--jinja` enables chat templates and tool calling for coding agents.
   - `-fa on -ctk q8_0 -ctv q8_0 -np 1` enables Flash Attention and 8-bit KV cache quantization on a single slot so **40K context** (enough for T3 Code's system prompt, MCP tools, and multi-turn threads) fits comfortably in 16 GB RAM.
   - `--models-max 1` keeps at most one model resident in memory at a time (safe for 16 GB laptops).
   - No `-m` flag is passed, so `llama-server` runs in router mode and exposes every discovered model via `GET /v1/models`.
2. **`scripts/sync-pi.py`** queries `http://127.0.0.1:8080/v1/models` and safely merges a `local-llama` provider entry into `~/.pi/agent/models.json` **without touching any of your other providers**.
   - Automatically detects vision support (`["text", "image"]`) when `mmproj` is present.
   - Caps `contextWindow` to your configured `CTX_SIZE` so Pi/T3 compacts context before overflowing the server.
   - Sets local OpenAI-compat flags (`supportsDeveloperRole: false`, `supportsReasoningEffort: false`, zero cost).

## Commands

| Command | Description |
| --- | --- |
| `make up` | Start `llama-server` as a background daemon and sync `~/.pi/agent/models.json` |
| `make start` | Start `llama-server` in the foreground (Ctrl+C to stop) and sync Pi |
| `make status` | Check server health, loaded/unloaded models, and Pi registration |
| `make sync` | Re-sync `~/.pi/agent/models.json` after adding models and restarting |
| `make restart` | Restart the daemon (e.g. after dropping new `.gguf` files into `models/`) |
| `make logs` | Tail `.run/llama-server.log` |
| `make stop` | Stop the background daemon |
| `make unsync` | Remove the `local-llama` provider from `~/.pi/agent/models.json` |
| `make check` | Verify `llama-server`, `python3`, `pi`, and `models/` contents |

## Configuration

Copy `.env.example` to `.env` to customize:

- `MODELS_DIR` — Point at an external SSD or existing archive folder instead of `./models`.
- `CTX_SIZE` — Context window per model (default `40960` for agent/T3 Code prompts; `65536` works well for hybrid models like `Qwen3.5-9B` or 24–32 GB+ machines; `0` uses each model's native context).
- `FLASH_ATTN` / `KV_CACHE_TYPE` — Defaults to `on` / `q8_0` to halve KV cache RAM usage.
- `PARALLEL` — Parallel request slots (default `1` so the full `CTX_SIZE` goes to your active session).
- `MODELS_MAX` — Number of models kept loaded simultaneously (default `1`).
- `PORT` / `HOST` — Defaults to `127.0.0.1:8080` (local-only).
- `PRESET_FILE` — Optional `llama.cpp` INI presets for per-model context sizes and sampling defaults (see [`presets.example.ini`](./presets.example.ini)).
- `SLEEP_IDLE_SECONDS` — Auto-unload idle models after N seconds (default `0` = disabled).

## Recommended Starter Models (16 GB Apple Silicon / 12–16 GB VRAM)

- **Best daily driver for Pi / T3 Code:** `unsloth/Qwen3.5-9B-GGUF` (`UD-Q5_K_XL` or `UD-Q4_K_XL` + optional `mmproj-F16.gguf`) — strong tool calling, coding, long context, and ~24 tok/s on Apple M2 Pro.
- **Compact reasoning specialist:** `unsloth/DeepSeek-R1-0528-Qwen3-8B-GGUF` (`UD-Q5_K_XL` or `UD-Q4_K_XL`) — strong step-by-step math/algorithmic reasoning (~26.5 tok/s on Apple M2 Pro).

## License

[MIT-0](./LICENSE) — Copyright 2026 ExoKomodo.
