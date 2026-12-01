#!/usr/bin/env bash
# One-shot setup for a GPU box (Colab A100, B300, any Linux + NVIDIA). Run from the repo root:
#   bash train/setup_gpu.sh            # system / Colab python
#   VENV=.venv bash train/setup_gpu.sh # or into a fresh venv (bare-metal boxes)
# Installs the pinned NeMo / lightning / lhotse stack (train/requirements.txt), the yappy package
# without its Mac-only deps, then runs train/check_env.py (GPU, bf16, TDT loss kernel).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname)" != Linux ]]; then
  echo "setup_gpu.sh is for the Linux GPU box; nothing is trained on the Mac." >&2
  exit 1
fi

# Audio tools (decode mp3/ogg corpora). Colab runs as root; elsewhere use sudo if available.
SUDO=""; [[ $EUID -ne 0 ]] && command -v sudo >/dev/null && SUDO=sudo
if command -v apt-get >/dev/null; then
  $SUDO apt-get -qq update && \
    $SUDO apt-get -qq install -y ffmpeg sox libsndfile1 python3-venv python3-dev build-essential >/dev/null || \
    echo "warning: apt-get failed; ffmpeg/sox may be missing"
fi

if [[ -n "${VENV:-}" ]]; then
  [[ -d "$VENV" ]] || python3 -m venv "$VENV"
  # shellcheck disable=SC1091
  source "$VENV/bin/activate"
fi
PY=python3
$PY -m pip install -q -U pip wheel "setuptools<81" Cython packaging
# Colab ships torch; a bare box (B300) doesn't. Blackwell (sm_100/sm_103) needs a CUDA >= 12.9 build;
# cu130 needs driver >= 580. Override with TORCH_INDEX=https://download.pytorch.org/whl/cu129 etc.
if ! $PY -c "import torch" 2>/dev/null; then
  $PY -m pip install -q torch torchaudio --index-url "${TORCH_INDEX:-https://download.pytorch.org/whl/cu130}"
fi
$PY -m pip install -q -r train/requirements.txt
# NeMo's RNNT/TDT loss is a numba CUDA kernel. numba's built-in CUDA target is deprecated and fails to
# compile the TDT grad kernel on new stacks; the maintained numba-cuda package (matching the torch CUDA
# major) fixes it. cuda.core refuses to load with cuda-bindings < 13.5 on CUDA 13 (seen on B300, Dec 2026).
CU_MAJOR=$($PY -c "import torch; print((torch.version.cuda or '12').split('.')[0])")
EXTRA=(); [[ $CU_MAJOR == 13 ]] && EXTRA=("cuda-bindings>=13.5,<14")
$PY -m pip install -q "numba-cuda[cu${CU_MAJOR}]" "numpy<2.4" "${EXTRA[@]}"
# yappy itself (tier1 data prep + manifests). --no-deps skips the Mac-only deps (mlx, coremltools,
# parakeet-mlx); --ignore-requires-python lets a 3.10/3.11 box install it (tier1 + train need only 3.10).
$PY -m pip install -q -e . --no-deps --ignore-requires-python

$PY train/check_env.py
echo "setup done. Smoke: python -m yappy.tier1 smoke-data --root data/smoke && \
python train/finetune_parakeet.py --data data/smoke --smoke"
