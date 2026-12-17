.PHONY: help check up start stop restart status logs sync sync-offline unsync

help: ## Show available commands
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  make %-14s %s\n", $$1, $$2}'

check: ## Verify llama-server, pi, python3, and local models folder
	@echo "Checking prerequisites..."
	@command -v llama-server >/dev/null && echo "  ok: llama-server ($$(command -v llama-server))" || (echo "  MISSING: llama-server (brew install llama.cpp)" && exit 1)
	@command -v python3 >/dev/null && echo "  ok: python3 ($$(python3 --version))" || (echo "  MISSING: python3" && exit 1)
	@command -v pi >/dev/null && echo "  ok: pi ($$(pi --version 2>/dev/null || echo installed))" || echo "  note: pi not found in PATH (optional if only serving OpenAI API)"
	@echo "Models in ./models:"
	@find -L models -maxdepth 2 -type f -name '*.gguf' ! -iname '*mmproj*' 2>/dev/null | sed 's/^/  - /' || true

up: ## Start llama-server router in background and sync Pi models.json
	@./scripts/start.sh --daemon

start: ## Start llama-server router in foreground (Ctrl+C to stop) and sync Pi
	@./scripts/start.sh

stop: ## Stop background llama-server daemon
	@./scripts/stop.sh

restart: stop up ## Restart background llama-server daemon and re-sync Pi

status: ## Show server health, discovered models, and Pi registration
	@./scripts/status.sh

logs: ## Follow background llama-server logs
	@tail -f .run/llama-server.log

sync: ## Re-sync ~/.pi/agent/models.json from the running llama-server
	@python3 ./scripts/sync-pi.py

sync-offline: ## Sync ~/.pi/agent/models.json by scanning models/ directly
	@python3 ./scripts/sync-pi.py --offline

unsync: ## Remove the local-llama provider from ~/.pi/agent/models.json
	@python3 ./scripts/sync-pi.py --remove
