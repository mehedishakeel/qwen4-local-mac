#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Ensure Homebrew binaries are discoverable
if [[ -x "/opt/homebrew/bin/llama-server" ]] && [[ ":$PATH:" != *":/opt/homebrew/bin:"* ]]; then
  export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"
elif [[ -x "/usr/local/bin/llama-server" ]] && [[ ":$PATH:" != *":/usr/local/bin:"* ]]; then
  export PATH="/usr/local/bin:$PATH"
fi

# Load .env if present
if [[ -f "$SCRIPT_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/.env"
  set +a
fi

QUANT="${QWEN4_QUANT:-UD-IQ2_XXS}"
MODELS_DIR_RAW="${QWEN4_MODELS_DIR:-./models}"
HOST="${QWEN4_HOST:-127.0.0.1}"
PORT="${QWEN4_PORT:-8080}"
CTX_SIZE="${QWEN4_CTX:-8192}"
CACHE_RAM="${QWEN4_CACHE_RAM:-512}"
KV_TYPE="${QWEN4_KV_TYPE:-q8_0}"
NGL="${QWEN4_NGL:-999}"
USE_MTP="${QWEN4_MTP:-1}"
MTP_MAX="${QWEN4_MTP_MAX:-1}"
MODE="server"
FAST_MODE=0
USE_VISION=1
EXTRA_ARGS=()

usage() {
  cat <<'EOF'
Usage: ./run.sh [options] [-- extra_llama_args...]

Runs Qwen4-35B-A3B locally via llama.cpp with Engram SSD streaming
(optimized for 16 GB+ Apple Silicon Macs).

Options:
  --cli                Start interactive terminal chat (llama-cli) instead of Web UI/API server
  --fast               Disable thinking (--reasoning off) with non-thinking sampling
  --thinking           Use thinking sampling (default: --temp 1.0 --top-p 0.95 --presence-penalty 0.0)
  --quant <NAME>       Quantization variant to load (default: UD-IQ2_XXS)
  --models-dir <PATH>  Directory containing GGUF files (default: ./models)
  --host <ADDR>        Server bind address (default: 127.0.0.1)
  --port <PORT>        Server port (default: 8080)
  --ctx <TOKENS>       Context window size (default: 8192)
  --no-mtp             Disable Multi-Token Prediction speculative decoding
  --no-vision          Do not load mmproj vision projector even if present
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cli)
      MODE="cli"
      shift
      ;;
    --fast)
      FAST_MODE=1
      shift
      ;;
    --thinking)
      FAST_MODE=0
      shift
      ;;
    --quant)
      QUANT="${2:?Missing value for --quant}"
      shift 2
      ;;
    --models-dir)
      MODELS_DIR_RAW="${2:?Missing value for --models-dir}"
      shift 2
      ;;
    --host)
      HOST="${2:?Missing value for --host}"
      shift 2
      ;;
    --port)
      PORT="${2:?Missing value for --port}"
      shift 2
      ;;
    --ctx)
      CTX_SIZE="${2:?Missing value for --ctx}"
      shift 2
      ;;
    --no-mtp)
      USE_MTP=0
      shift
      ;;
    --no-vision)
      USE_VISION=0
      shift
      ;;
    --)
      shift
      EXTRA_ARGS+=("$@")
      break
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

resolve_path() {
  local p="$1"
  if [[ "$p" == /* ]]; then
    printf '%s\n' "$p"
  else
    printf '%s\n' "$SCRIPT_DIR/${p#./}"
  fi
}

MODELS_BASE="$(resolve_path "$MODELS_DIR_RAW")"

find_model_entry() {
  local dir
  for dir in "$MODELS_BASE/$QUANT" "$MODELS_BASE"; do
    [[ -d "$dir" ]] || continue
    local matches=()
    shopt -s nullglob
    matches=("$dir"/Qwen4-35B-A3B-"$QUANT"-00001-of-*.gguf)
    if [[ ${#matches[@]} -eq 0 ]]; then
      matches=("$dir"/Qwen4-35B-A3B-"$QUANT".gguf)
    fi
    shopt -u nullglob
    if [[ ${#matches[@]} -gt 0 ]]; then
      printf '%s\n' "${matches[0]}"
      return 0
    fi
  done
  return 1
}

MODEL_PATH="$(find_model_entry || true)"
if [[ -z "$MODEL_PATH" ]]; then
  echo "Error: Model files for '$QUANT' not found under '$MODELS_BASE'." >&2
  echo "Run ./setup.sh --quant $QUANT first to download and prepare the model." >&2
  exit 1
fi

MODEL_DIR="$(dirname "$MODEL_PATH")"

if [[ "$MODE" == "cli" ]]; then
  BIN="llama-cli"
else
  BIN="llama-server"
fi

if ! command -v "$BIN" >/dev/null 2>&1; then
  echo "Error: '$BIN' not found. Run ./setup.sh first." >&2
  exit 1
fi

ARGS=(
  -m "$MODEL_PATH"
  -c "$CTX_SIZE"
  -ngl "$NGL"
  -fa on
  -ctk "$KV_TYPE"
  -ctv "$KV_TYPE"
  -lm mmap
  -lzm on
  -ot per_layer_token_embd=CPU
  --jinja
  --top-k 20
  --min-p 0.0
)

if [[ "$FAST_MODE" -eq 1 ]]; then
  ARGS+=(--reasoning off --temp 0.7 --top-p 0.80 --presence-penalty 1.5)
  SAMPLING_LABEL="fast (thinking off)"
else
  ARGS+=(--temp 1.0 --top-p 0.95 --presence-penalty 0.0)
  SAMPLING_LABEL="thinking (default)"
fi

if [[ "$USE_MTP" -eq 1 ]]; then
  ARGS+=(--spec-type draft-mtp --spec-draft-n-max "$MTP_MAX")
  MTP_LABEL="enabled (max=$MTP_MAX)"
else
  MTP_LABEL="disabled"
fi

MMPROJ_PATH=""
if [[ "$USE_VISION" -eq 1 ]]; then
  if [[ -f "$MODEL_DIR/mmproj-BF16.gguf" ]]; then
    MMPROJ_PATH="$MODEL_DIR/mmproj-BF16.gguf"
  elif [[ -f "$MODEL_DIR/mmproj-F16.gguf" ]]; then
    MMPROJ_PATH="$MODEL_DIR/mmproj-F16.gguf"
  fi
  if [[ -n "$MMPROJ_PATH" ]]; then
    ARGS+=(--mmproj "$MMPROJ_PATH")
  fi
fi

if [[ "$MODE" == "server" ]]; then
  ARGS+=(
    -a "qwen4-35b-a3b-${QUANT}"
    --host "$HOST"
    --port "$PORT"
    -np 1
    -cram "$CACHE_RAM"
  )
  echo "============================================================"
  echo " Qwen4-35B-A3B Local AI Server"
  echo " Quant      : $QUANT"
  echo " Model      : $MODEL_PATH"
  echo " Web UI     : http://${HOST}:${PORT}"
  echo " OpenAI API : http://${HOST}:${PORT}/v1"
  echo " Context    : ${CTX_SIZE} | KV Cache: ${KV_TYPE} | Prompt RAM Cap: ${CACHE_RAM} MiB"
  echo " Engram     : lazy-mode mmap on disk (per_layer_token_embd=CPU)"
  echo " MTP Draft  : $MTP_LABEL | Sampling: $SAMPLING_LABEL"
  echo "============================================================"
else
  echo "============================================================"
  echo " Qwen4-35B-A3B Local AI CLI"
  echo " Quant      : $QUANT"
  echo " Model      : $MODEL_PATH"
  echo " Context    : ${CTX_SIZE} | KV Cache: ${KV_TYPE}"
  echo " MTP Draft  : $MTP_LABEL | Sampling: $SAMPLING_LABEL"
  echo "============================================================"
fi

exec "$BIN" "${ARGS[@]}" "${EXTRA_ARGS[@]}"
