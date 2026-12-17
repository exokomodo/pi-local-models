# Drop Your GGUF Models Here

`llama-server` router mode automatically discovers any `.gguf` files placed in this folder (git-ignored):

```text
models/
├── my-small-model-Q4_K_M.gguf            # Single-file model
├── Qwen3.5-9B/                           # Multimodal model (keep weights + mmproj together)
│   ├── Qwen3.5-9B-UD-Q5_K_XL.gguf
│   └── mmproj-F16.gguf
└── DeepSeek-V4.1-Flash/                  # Multi-shard model in its own folder
    ├── model-00001-of-00005.gguf
    └── ...
```

Symlinks to external drives or existing archives work too—or set `MODELS_DIR=/path/to/archive` in `.env`.
