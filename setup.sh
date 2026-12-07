#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ID="unsloth/Qwen4-35B-A3B-GGUF"
MIN_LLAMA_BUILD=12969

# Ensure Homebrew binaries are discoverable even in non-interactive shells
if [[ -x "/opt/homebrew/bin/brew" ]] && [[ ":$PATH:" != *":/opt/homebrew/bin:"* ]]; then
  export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"
elif [[ -x "/usr/local/bin/brew" ]] && [[ ":$PATH:" != *":/usr/local/bin:"* ]]; then
  export PATH="/usr/local/bin:$PATH"
fi

# Load .env if present before applying CLI overrides
if [[ -f "$SCRIPT_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/.env"
  set +a
fi

QUANT="${QWEN4_QUANT:-UD-IQ2_XXS}"
MODELS_DIR_RAW="${QWEN4_MODELS_DIR:-./models}"
WITH_VISION=0
SKIP_MODEL=0
CHECK_ONLY=0

usage() {
  cat <<'EOF'
Usage: ./setup.sh [options]

Prepares your system to run Qwen4-35B-A3B locally via llama.cpp:
  1. Checks OS, architecture, unified memory / RAM, and disk space
  2. Installs or upgrades llama.cpp (>= 1.1.1 / build 12969) via Homebrew on macOS
  3. Downloads and verifies the selected Qwen4 GGUF shards from Hugging Face

Options:
  --quant <NAME>       Quantization folder in unsloth/Qwen4-35B-A3B-GGUF
                       (default: UD-IQ2_XXS; others: UD-IQ3_XXS, UD-IQ4_XS, UD-Q4_K_XL)
  --models-dir <PATH>  Directory to store GGUF files (default: ./models)
  --with-vision        Also download mmproj-BF16.gguf (~900 MB) for image inputs
  --skip-model         Only check/install llama.cpp; skip downloading model files
  --check              Verify dependencies and local model files without downloading
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --quant)
      QUANT="${2:?Missing value for --quant}"
      shift 2
      ;;
    --models-dir)
      MODELS_DIR_RAW="${2:?Missing value for --models-dir}"
      shift 2
      ;;
    --with-vision)
      WITH_VISION=1
      shift
      ;;
    --skip-model)
      SKIP_MODEL=1
      shift
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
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

file_size_bytes() {
  local f="$1"
  if stat -f "%z" "$f" >/dev/null 2>&1; then
    stat -f "%z" "$f"
  else
    stat -c "%s" "$f"
  fi
}

format_gb() {
  python3 -c "print(f'{int(\"$1\") / 1e9:.2f} GB')"
}

MODELS_BASE="$(resolve_path "$MODELS_DIR_RAW")"
if [[ -d "$MODELS_BASE/$QUANT" ]] || [[ "$(basename "$MODELS_BASE")" == "models" ]]; then
  TARGET_DIR="$MODELS_BASE/$QUANT"
else
  TARGET_DIR="$MODELS_BASE"
fi

echo "==> Qwen4 Local Setup"
echo "    Quant      : $QUANT"
echo "    Models dir : $TARGET_DIR"

# --- System check ---
OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"
RAM_GB="unknown"
if [[ "$OS_NAME" == "Darwin" ]]; then
  MEM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  if [[ "$MEM_BYTES" -gt 0 ]]; then
    RAM_GB="$(python3 -c "print(round($MEM_BYTES / (1024**3)))")"
  fi
elif [[ -r /proc/meminfo ]]; then
  MEM_KB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
  if [[ -n "$MEM_KB" ]]; then
    RAM_GB="$(python3 -c "print(round($MEM_KB / (1024**2)))")"
  fi
fi

echo "    System     : $OS_NAME ($ARCH_NAME), ${RAM_GB} GB RAM"

if [[ "$OS_NAME" == "Darwin" ]] && [[ "$ARCH_NAME" != "arm64" ]]; then
  echo "Warning: Apple Silicon (arm64) is strongly recommended for Metal GPU acceleration." >&2
fi

if [[ "$RAM_GB" != "unknown" ]] && [[ "$RAM_GB" -le 16 ]] && [[ "$QUANT" != "UD-IQ2_XXS" ]] && [[ "$QUANT" != "UD-IQ1_M" ]] && [[ "$QUANT" != "UD-IQ1_S" ]]; then
  echo "Warning: You have ${RAM_GB} GB RAM. '$QUANT' may trigger heavy swapping; UD-IQ2_XXS is recommended for 16 GB." >&2
fi

# --- Check required CLI tools ---
for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' is required but not installed." >&2
    exit 1
  fi
done

# --- Check / install / upgrade llama.cpp ---
extract_llama_build() {
  local ver_out
  ver_out="$(llama-server --version 2>&1 || true)"
  python3 -c "import re,sys; m=re.search(r'build\s+(\d+)', sys.argv[1]); print(m.group(1) if m else 0)" "$ver_out"
}

CURRENT_BUILD=0
if command -v llama-server >/dev/null 2>&1 && command -v llama-cli >/dev/null 2>&1; then
  CURRENT_BUILD="$(extract_llama_build)"
fi

echo "==> Checking llama.cpp (need build >= $MIN_LLAMA_BUILD / v1.1.1+)"
if [[ "$CURRENT_BUILD" -ge "$MIN_LLAMA_BUILD" ]]; then
  echo "    [OK] llama-server found (build $CURRENT_BUILD)"
else
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    if [[ "$CURRENT_BUILD" -eq 0 ]]; then
      echo "    [MISSING] llama.cpp is not installed." >&2
    else
      echo "    [OUTDATED] llama.cpp build $CURRENT_BUILD is older than $MIN_LLAMA_BUILD." >&2
    fi
    exit 1
  fi

  if [[ "$OS_NAME" == "Darwin" ]] && command -v brew >/dev/null 2>&1; then
    echo "    Updating Homebrew and installing/upgrading llama.cpp..."
    export HOMEBREW_NO_ASK=1
    brew update
    if brew list --formula llama.cpp >/dev/null 2>&1; then
      brew upgrade llama.cpp
    else
      brew install llama.cpp
    fi
    CURRENT_BUILD="$(extract_llama_build)"
    if [[ "$CURRENT_BUILD" -lt "$MIN_LLAMA_BUILD" ]]; then
      echo "Error: llama.cpp build ($CURRENT_BUILD) is still below $MIN_LLAMA_BUILD. Try 'brew upgrade llama.cpp --fetch-HEAD' or build from source." >&2
      exit 1
    fi
    echo "    [OK] llama.cpp ready (build $CURRENT_BUILD)"
  else
    echo "Error: llama.cpp >= v1.1.1 (build $MIN_LLAMA_BUILD) is required." >&2
    if [[ "$OS_NAME" == "Darwin" ]]; then
      echo "Install Homebrew (https://brew.sh) and run: brew install llama.cpp" >&2
    else
      echo "Build or install from https://github.com/ggml-org/llama.cpp (release >= 1.1.1)" >&2
    fi
    exit 1
  fi
fi

if [[ "$SKIP_MODEL" -eq 1 ]]; then
  echo "==> Skipping model download (--skip-model)."
  exit 0
fi

# --- Check local model shards or fetch manifest from Hugging Face ---
echo "==> Checking model files for $REPO_ID ($QUANT)"

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  shopt -s nullglob
  found_first=("$TARGET_DIR"/Qwen4-35B-A3B-"$QUANT"-00001-of-*.gguf)
  shopt -u nullglob
  if [[ ${#found_first[@]} -eq 0 ]] && [[ "$TARGET_DIR" != "$MODELS_BASE" ]]; then
    shopt -s nullglob
    found_first=("$MODELS_BASE"/Qwen4-35B-A3B-"$QUANT"-00001-of-*.gguf)
    shopt -u nullglob
  fi
  if [[ ${#found_first[@]} -eq 0 ]]; then
    echo "    [MISSING] No GGUF shards found for '$QUANT' in $TARGET_DIR" >&2
    exit 1
  fi
  for f in "$(dirname "${found_first[0]}")"/Qwen4-35B-A3B-"$QUANT"-*.gguf; do
    sz="$(file_size_bytes "$f")"
    echo "    [OK] $(basename "$f") ($(format_gb "$sz"))"
  done
  echo "==> Check passed. Run ./run.sh to start."
  exit 0
fi

# Resolve existing directory if shards already live directly inside MODELS_BASE
if [[ "$TARGET_DIR" != "$MODELS_BASE" ]]; then
  shopt -s nullglob
  existing_in_base=("$MODELS_BASE"/Qwen4-35B-A3B-"$QUANT"-*.gguf)
  shopt -u nullglob
  if [[ ${#existing_in_base[@]} -gt 0 ]]; then
    TARGET_DIR="$MODELS_BASE"
  fi
fi

mkdir -p "$TARGET_DIR"

TREE_JSON="$(curl -fsSL --max-time 30 "https://huggingface.co/api/models/${REPO_ID}/tree/main/${QUANT}")"
FILE_LIST="$(python3 -c '
import json, sys
items = json.loads(sys.argv[1])
ggufs = [x for x in items if x.get("type") == "file" and x.get("path", "").endswith(".gguf")]
if not ggufs:
    sys.exit(1)
for x in sorted(ggufs, key=lambda d: d["path"]):
    print(x["path"], x["size"], sep="\t")
' "$TREE_JSON")" || {
  echo "Error: Could not find .gguf files for quant '$QUANT' in $REPO_ID." >&2
  exit 1
}

if [[ "$WITH_VISION" -eq 1 ]]; then
  ROOT_JSON="$(curl -fsSL --max-time 30 "https://huggingface.co/api/models/${REPO_ID}/tree/main")"
  MMPROJ_LINE="$(python3 -c '
import json, sys
items = json.loads(sys.argv[1])
for x in items:
    if x.get("path") == "mmproj-BF16.gguf":
        print(x["path"], x["size"], sep="\t")
        sys.exit(0)
sys.exit(1)
' "$ROOT_JSON" || true)"
  if [[ -n "$MMPROJ_LINE" ]]; then
    FILE_LIST="${FILE_LIST}"$'\n'"${MMPROJ_LINE}"
  fi
fi

# Check free disk space for remaining bytes
REMAINING_BYTES=0
while IFS=$'\t' read -r remote_path expected_size; do
  [[ -z "$remote_path" ]] && continue
  local_file="$TARGET_DIR/$(basename "$remote_path")"
  if [[ -f "$local_file" ]]; then
    cur_size="$(file_size_bytes "$local_file")"
    if [[ "$cur_size" -lt "$expected_size" ]]; then
      REMAINING_BYTES=$((REMAINING_BYTES + expected_size - cur_size))
    fi
  else
    REMAINING_BYTES=$((REMAINING_BYTES + expected_size))
  fi
done <<< "$FILE_LIST"

if [[ "$REMAINING_BYTES" -gt 0 ]]; then
  AVAIL_KB="$(df -k "$TARGET_DIR" | awk 'NR==2 {print $4}')"
  NEED_KB=$((REMAINING_BYTES / 1024 + 524288)) # +512 MiB buffer
  if [[ "$AVAIL_KB" -lt "$NEED_KB" ]]; then
    echo "Error: Not enough disk space in $TARGET_DIR. Need ~$(format_gb "$REMAINING_BYTES") more." >&2
    exit 1
  fi
fi

# Download and verify each file with resume support
while IFS=$'\t' read -r remote_path expected_size; do
  [[ -z "$remote_path" ]] && continue
  filename="$(basename "$remote_path")"
  local_file="$TARGET_DIR/$filename"
  url="https://huggingface.co/${REPO_ID}/resolve/main/${remote_path}"

  if [[ -f "$local_file" ]]; then
    cur_size="$(file_size_bytes "$local_file")"
    if [[ "$cur_size" -eq "$expected_size" ]]; then
      echo "    [OK] $filename already complete ($(format_gb "$expected_size"))"
      continue
    elif [[ "$cur_size" -gt "$expected_size" ]]; then
      echo "    [WARN] $filename is larger than expected ($cur_size > $expected_size), re-downloading..."
      rm -f "$local_file"
    else
      echo "    [RESUME] $filename from $cur_size / $expected_size bytes ($(format_gb "$expected_size"))..."
    fi
  else
    echo "    [DOWNLOAD] $filename ($(format_gb "$expected_size"))..."
  fi

  curl -fL -C - \
    --speed-limit 10000 --speed-time 30 \
    --retry 15 --retry-delay 5 --retry-all-errors \
    -o "$local_file" "$url"

  final_size="$(file_size_bytes "$local_file")"
  if [[ "$final_size" -ne "$expected_size" ]]; then
    echo "Error: Size mismatch for $filename (got $final_size, expected $expected_size)." >&2
    exit 1
  fi
  echo "    [OK] $filename verified ($(format_gb "$final_size"))"
done <<< "$FILE_LIST"

if [[ ! -f "$SCRIPT_DIR/.env" ]] && { [[ "$QUANT" != "UD-IQ2_XXS" ]] || [[ "$MODELS_DIR_RAW" != "./models" ]]; }; then
  cat > "$SCRIPT_DIR/.env" <<EOF
QWEN4_QUANT=$QUANT
QWEN4_MODELS_DIR=$MODELS_DIR_RAW
EOF
  echo "    [OK] Saved settings to .env for ./run.sh"
fi

echo ""
echo "==> Setup complete! Start your local Qwen4 AI with:"
echo "    ./run.sh"
