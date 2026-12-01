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
  $SUDO apt-get -qq update && $SUDO apt-get -qq install -y ffmpeg sox libsndfile1 >/dev/null || \
    echo "warning: apt-get failed; ffmpeg/sox may be missing"
fi

if [[ -n "${VENV:-}" ]]; then
  [[ -d "$VENV" ]] || python3 -m venv "$VENV"
  # shellcheck disable=SC1091
  source "$VENV/bin/activate"
fi
PY=python3
$PY -m pip install -q -U pip wheel "setuptools<81" Cython packaging
$PY -m pip install -q -r train/requirements.txt
# yappy itself (tier1 data prep + manifests). --no-deps skips the Mac-only deps (mlx, coremltools,
# parakeet-mlx); --ignore-requires-python lets a 3.10/3.11 box install it (tier1 + train need only 3.10).
$PY -m pip install -q -e . --no-deps --ignore-requires-python

$PY train/check_env.py
echo "setup done. Smoke: python -m yappy.tier1 smoke-data --root data/smoke && \
python train/finetune_parakeet.py --data data/smoke --smoke"
