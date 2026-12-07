# Qwen4 Local AI for Apple Silicon (2-Bit `UD-IQ2_XXS`)

Run **Alibaba's Qwen4-35B-A3B** (35B MoE backbone, ~3.8B active parameters per token, native 1M architecture) locally on a **16 GB Apple Silicon Mac** (M1/M2/M3/M4) using **Unsloth's 2-bit Dynamic GGUF (`UD-IQ2_XXS`)** and **`llama.cpp`**.

> **Note for GitHub:** Model weights (`23.4 GB`) are **not** stored inside this git repository. Running `./setup.sh` automatically installs/upgrades `llama.cpp`, downloads and verifies the quantized GGUF shards from [`unsloth/Qwen4-35B-A3B-GGUF`](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF), and gets your machine ready to go.

---

## How Qwen4 Fits on a 16 GB Mac

Qwen4-35B-A3B splits its weights into two components:
1. **Core MoE Backbone (`00001-of-00002.gguf`, ~11.88 GB):** Quantized with Unsloth Dynamic 2-bit (`UD-IQ2_XXS`) and offloaded to Apple Metal GPU (`-ngl 999`).
2. **Per-Layer N-gram Embedding / Engram Table (`00002-of-00002.gguf`, ~11.52 GB):** Memory-mapped and read on demand from your SSD (`--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU`) rather than occupying RAM upfront.

Combined with **Q8_0 KV cache** (`-ctk q8_0 -ctv q8_0`), **Flash Attention** (`-fa on`), a bounded prompt RAM cache (`-cram 512`), and built-in **Multi-Token Prediction (MTP)** speculative decoding (`--spec-type draft-mtp`), the model runs smoothly inside a 16 GB Unified Memory budget.

---

## Requirements

- **Mac:** Apple Silicon (`arm64`) with **16 GB+ Unified Memory** (tested on Apple M4 16 GB, macOS)
- **Disk:** **~24 GB free SSD space** (internal NVMe SSD strongly recommended for fast lazy Engram reads)
- **Tools:** [Homebrew](https://brew.sh), `curl`, `python3` (built into macOS/Xcode CLT or Homebrew)
- **`llama.cpp`:** `>= 1.1.1` (build `12969+`, automatically installed/upgraded by `./setup.sh`)

---

## Quick Start

### 1. Clone and run setup
```bash
git clone https://github.com/mehedishakeel/qwen4-local-mac.git
cd qwen4-local-mac
./setup.sh
```
`./setup.sh` will:
- Check your system RAM and disk space
- Install or upgrade `llama.cpp` to `1.1.1+` via Homebrew
- Download both `UD-IQ2_XXS` GGUF shards (`23.40 GB` total) with resume & exact byte-size verification

### 2. Start your local Qwen4 AI
```bash
./run.sh
```
Then open **http://127.0.0.1:8080** in your browser for the built-in Web UI, or connect any OpenAI-compatible client to `http://127.0.0.1:8080/v1`.

---

## Usage Modes & Options

```bash
# Default: Local Web UI + OpenAI API on http://127.0.0.1:8080
./run.sh

# Interactive terminal chat
./run.sh --cli

# Faster direct replies (disables thinking mode)
./run.sh --fast

# Custom port and context window
./run.sh --port 8081 --ctx 4096

# Test via the included zero-dependency Python helper
python3 examples/ask.py "Write a Python one-liner to reverse a string."
```

### OpenAI-Compatible API (`curl`)
```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen4-35b-a3b-UD-IQ2_XXS",
    "messages": [{"role": "user", "content": "Hello Qwen4!"}]
  }'
```

---

## Choosing a Quantization for Larger Macs

If you run this project on a Mac with more unified memory, pass `--quant` to `./setup.sh` and `./run.sh` (or set `QWEN4_QUANT` in `.env`):

| Mac Unified Memory | Recommended `--quant` | Command |
| :--- | :--- | :--- |
| **16 GB** (default) | `UD-IQ2_XXS` | `./setup.sh --quant UD-IQ2_XXS` |
| **18–24 GB** | `UD-IQ3_XXS` | `./setup.sh --quant UD-IQ3_XXS` |
| **24–32 GB+** | `UD-IQ4_XS` / `UD-Q4_K_XL` | `./setup.sh --quant UD-IQ4_XS` |

### Optional: Keep Model Files on Internal NVMe SSD
If you clone this repository onto an external drive, copy `.env.example` to `.env` and point `QWEN4_MODELS_DIR` to a folder on your internal NVMe SSD (for example `/Users/Shared/Models/Qwen4-35B-A3B-GGUF`) so Engram lazy reads stay fast:

```bash
cp .env.example .env
# Edit QWEN4_MODELS_DIR in .env, then run ./setup.sh
```

---

## Project Structure

```text
qwen4-local-mac/
├── .env.example      # Optional environment configuration template
├── .gitignore        # Excludes models/, *.gguf, and .env from git
├── LICENSE           # MIT License (scripts & docs)
├── README.md         # Documentation
├── setup.sh          # Dependency & model downloader/verifier
├── run.sh            # One-command launcher (Web UI / API / CLI)
└── examples/
    └── ask.py        # Zero-dependency API test client
```

---

## Measured Baseline (Apple M4 16 GB, `UD-IQ2_XXS`)

- **Model Load / GPU:** `42/42` layers on Metal (`11,373 MiB` of `12,124 MiB` Metal budget), process `RSS` ~`5.3–6.9 GiB`
- **Prompt Processing:** `~28–33.5 tokens/s`
- **Token Generation:** `~7.8–9.6 tokens/s` average (up to `~11.9 tokens/s` warm) with `~69–91%` MTP draft acceptance
- **Tip for 16 GB Macs:** Close heavy memory apps (browsers with dozens of tabs, Docker, etc.) while running at `-c 8192`.

---

## Credits & Licenses

- **Scripts & Project Setup:** MIT License ([`LICENSE`](LICENSE))
- **Model Weights:** [`Qwen/Qwen4-35B-A3B`](https://huggingface.co/Qwen/Qwen4-35B-A3B) (Apache-2.0), quantized by [`unsloth/Qwen4-35B-A3B-GGUF`](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF)
- **Inference Engine:** [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) (MIT)
