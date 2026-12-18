#!/usr/bin/env python3
"""Sync discovered llama-server router models into Pi's models.json.

Preserves all other providers in ~/.pi/agent/models.json and only updates
the configured provider entry (default: "local-llama").
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

REASONING_PATTERNS = (
    "r1",
    "qwq",
    "qwen3",
    "deepseek",
    "thinking",
    "reason",
    "gemma-4",
    "gemma4",
    "o1",
    "o3",
    "o4",
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def load_dotenv(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        values[key] = val
    return values


def get_cfg(key: str, default: str, dotenv: dict[str, str]) -> str:
    return os.environ.get(key, dotenv.get(key, default))


def resolve_pi_models_json(dotenv: dict[str, str]) -> Path:
    explicit = get_cfg("PI_MODELS_JSON", "", dotenv)
    if explicit:
        return Path(explicit).expanduser()
    agent_dir = get_cfg("PI_CODING_AGENT_DIR", "", dotenv)
    if agent_dir:
        return Path(agent_dir).expanduser() / "models.json"
    return Path.home() / ".pi" / "agent" / "models.json"


def infer_reasoning(model_id: str) -> bool:
    low = model_id.lower()
    return any(tok in low for tok in REASONING_PATTERNS)


def fetch_models_from_server(
    base_url: str,
    api_key: str,
    require_api_key: bool,
    ctx_limit: int,
) -> list[dict[str, Any]]:
    url = f"{base_url.rstrip('/')}/models"
    headers = {"Accept": "application/json"}
    if require_api_key and api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=10) as resp:
        payload = json.loads(resp.read().decode("utf-8"))

    raw_models = payload.get("data", [])
    models: list[dict[str, Any]] = []
    for item in raw_models:
        model_id = item.get("id")
        if not model_id:
            continue
        arch = item.get("architecture") or {}
        raw_inputs = arch.get("input_modalities") or ["text"]
        inputs = [m for m in raw_inputs if m in ("text", "image")] or ["text"]

        native_ctx = int(item.get("context_length") or 0)
        arg_ctx = 0
        status_args = (item.get("status") or {}).get("args") or []
        for idx, arg in enumerate(status_args):
            if arg in ("-c", "--ctx-size") and idx + 1 < len(status_args):
                try:
                    arg_ctx = int(status_args[idx + 1])
                except ValueError:
                    pass
                break

        effective_limit = arg_ctx if arg_ctx > 0 else ctx_limit
        if effective_limit > 0 and native_ctx > 0:
            context_window = min(native_ctx, effective_limit)
        elif effective_limit > 0:
            context_window = effective_limit
        elif native_ctx > 0:
            context_window = native_ctx
        else:
            context_window = 40960

        max_tokens = min(8192, max(1024, context_window // 2))
        models.append(
            {
                "id": model_id,
                "name": f"{model_id} (local)",
                "reasoning": infer_reasoning(model_id),
                "input": inputs,
                "contextWindow": context_window,
                "maxTokens": max_tokens,
                "cost": {
                    "input": 0,
                    "output": 0,
                    "cacheRead": 0,
                    "cacheWrite": 0,
                },
            }
        )
    models.sort(key=lambda m: m["id"].lower())
    return models


def scan_models_offline(models_dir: Path, ctx_limit: int) -> list[dict[str, Any]]:
    """Fallback model discovery directly from MODELS_DIR when server isn't running."""
    if not models_dir.exists():
        return []

    context_window = ctx_limit if ctx_limit > 0 else 40960
    max_tokens = min(8192, max(1024, context_window // 2))
    discovered: list[dict[str, Any]] = []

    for entry in sorted(models_dir.iterdir(), key=lambda p: p.name.lower()):
        if entry.name.startswith("."):
            continue
        if entry.is_file() and entry.suffix.lower() == ".gguf":
            if "mmproj" in entry.name.lower():
                continue
            model_id = entry.stem
            inputs = ["text"]
        elif entry.is_dir():
            ggufs = [p for p in entry.iterdir() if p.is_file() and p.suffix.lower() == ".gguf"]
            weight_files = [p for p in ggufs if "mmproj" not in p.name.lower()]
            if not weight_files:
                continue
            has_mmproj = any("mmproj" in p.name.lower() for p in ggufs)
            model_id = entry.name
            inputs = ["text", "image"] if has_mmproj else ["text"]
        else:
            continue

        discovered.append(
            {
                "id": model_id,
                "name": f"{model_id} (local)",
                "reasoning": infer_reasoning(model_id),
                "input": inputs,
                "contextWindow": context_window,
                "maxTokens": max_tokens,
                "cost": {
                    "input": 0,
                    "output": 0,
                    "cacheRead": 0,
                    "cacheWrite": 0,
                },
            }
        )

    return discovered


def strip_jsonc(text: str) -> str:
    """Minimal JSONC comment stripper (matches Pi's models.json loader)."""
    text = text.lstrip("\ufeff")
    out: list[str] = []
    in_str = False
    esc = False
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] not in ("\r", "\n"):
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    # Remove trailing commas before } or ]
    return re.sub(r",(\s*[}\]])", r"\1", "".join(out))


def load_existing_models_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {"providers": {}}
    raw = path.read_text(encoding="utf-8")
    data = json.loads(strip_jsonc(raw))
    if not isinstance(data, dict):
        raise ValueError(f"{path} must contain a JSON object")
    providers = data.get("providers")
    if providers is None:
        data["providers"] = {}
    elif not isinstance(providers, dict):
        raise ValueError(f"{path} 'providers' field must be an object")
    return data


def atomic_write_json(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Sync local llama-server models into Pi's models.json"
    )
    parser.add_argument(
        "--offline",
        action="store_true",
        help="Scan MODELS_DIR directly instead of querying running llama-server",
    )
    parser.add_argument(
        "--remove",
        action="store_true",
        help="Remove the managed provider entry from Pi's models.json",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print the resulting provider config without writing models.json",
    )
    args = parser.parse_args()

    root = repo_root()
    dotenv = load_dotenv(root / ".env")

    host = get_cfg("HOST", "127.0.0.1", dotenv)
    port = get_cfg("PORT", "8080", dotenv)
    ctx_size = int(get_cfg("CTX_SIZE", "40960", dotenv) or "0")
    provider_id = get_cfg("PROVIDER_ID", "local-llama", dotenv)
    provider_name = get_cfg("PROVIDER_NAME", "Local llama.cpp", dotenv)
    api_key = get_cfg("API_KEY", "llama-local", dotenv)
    require_api_key = get_cfg("REQUIRE_API_KEY", "0", dotenv) == "1"
    models_dir = Path(get_cfg("MODELS_DIR", str(root / "models"), dotenv)).expanduser()
    pi_models_json = resolve_pi_models_json(dotenv)

    base_url = f"http://{host}:{port}/v1"

    try:
        config = load_existing_models_json(pi_models_json)
    except Exception as exc:
        print(f"error: failed to read {pi_models_json}: {exc}", file=sys.stderr)
        return 1

    if args.remove:
        removed = config["providers"].pop(provider_id, None)
        if args.dry_run:
            print(json.dumps(config, indent=2))
            return 0
        if removed is not None:
            atomic_write_json(pi_models_json, config)
            print(f"Removed provider '{provider_id}' from {pi_models_json}")
        else:
            print(f"Provider '{provider_id}' was not present in {pi_models_json}")
        return 0

    if args.offline:
        models = scan_models_offline(models_dir, ctx_size)
    else:
        try:
            models = fetch_models_from_server(base_url, api_key, require_api_key, ctx_size)
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            print(
                f"error: could not reach llama-server at {base_url}/models ({exc}).\n"
                "Start the server first (make up / make start) or pass --offline.",
                file=sys.stderr,
            )
            return 1

    if not models:
        print(
            f"warning: no GGUF models found (MODELS_DIR={models_dir}). "
            "Drop .gguf files or model subdirectories into models/ and re-run.",
            file=sys.stderr,
        )

    provider_entry: dict[str, Any] = {
        "name": provider_name,
        "baseUrl": base_url,
        "api": "openai-completions",
        "apiKey": api_key,
        "compat": {
            "supportsStore": False,
            "supportsDeveloperRole": False,
            "supportsReasoningEffort": False,
            "maxTokensField": "max_tokens",
        },
        "models": models,
    }

    if args.dry_run:
        print(json.dumps({"providers": {provider_id: provider_entry}}, indent=2))
        return 0

    config["providers"][provider_id] = provider_entry
    atomic_write_json(pi_models_json, config)

    print(f"Synced {len(models)} model(s) under provider '{provider_id}' -> {pi_models_json}")
    for m in models:
        mods = ",".join(m["input"])
        print(f"  - {provider_id}/{m['id']}  (ctx={m['contextWindow']}, input={mods})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
