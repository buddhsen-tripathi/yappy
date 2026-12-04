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
    $SUDO apt-get -qq install -y ffmpeg sox libsndfile1 aria2 pigz unzip file python3-venv python3-dev build-essential >/dev/null || \
    echo "warning: apt-get failed; ffmpeg/sox may be missing"
fi
# rclone moves the staging and curated sets (Cloudflare R2) between Colab, the GPU box and the Mac.
command -v rclone >/dev/null || curl -fsSL https://rclone.org/install.sh | $SUDO bash >/dev/null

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
# yappy itself (the trainset pipeline + manifests). --no-deps skips the Mac-only deps (mlx, coremltools,
# parakeet-mlx); --ignore-requires-python lets a 3.10/3.11 box install it (trainset + train need only 3.10).
$PY -m pip install -q -e . --no-deps --ignore-requires-python

# Kokoro-82M (Apache-2.0) renders the release's command clips (`yappy.trainset commands`). Installed into
# this env with everything already here pinned, so it can't move NeMo's stack; if that conflicts, into
# its own venv (.venv-tts) instead, which train/phase2.sh picks up. misaki needs spaCy's small English
# model and would otherwise try to pip-download it at run time. TTS=0 skips this.
SPACY_EN="en_core_web_sm @ https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/en_core_web_sm-3.8.0-py3-none-any.whl"
if [[ ${TTS:-1} == 1 ]]; then
  PINS=$(mktemp)
  $PY -m pip freeze --exclude-editable | grep -v ' @ ' >"$PINS"
  # kokoro / misaki support Python <= 3.12; on a newer Python (Colab is 3.13) go straight to .venv-tts.
  if $PY -c "import sys; sys.exit(sys.version_info >= (3, 13))" \
      && $PY -m pip install -q -c "$PINS" "kokoro>=0.9.4" "$SPACY_EN" && $PY -c "import kokoro, en_core_web_sm"; then
    echo "kokoro: installed alongside NeMo"
  else
    # Its own Python 3.12, made by uv (no ensurepip needed), with torch built for the same CUDA as the box's.
    echo "kokoro: installing into .venv-tts (Python 3.12)"
    $PY -m pip install -q uv
    $PY -m uv venv -q --python 3.12 --allow-existing .venv-tts
    CU=$($PY -c "import torch; print((torch.version.cuda or '12.8').replace('.', ''))" 2>/dev/null || echo 128)
    UVP=($PY -m uv pip install -q --python .venv-tts/bin/python)
    "${UVP[@]}" torch --index-url "${TTS_TORCH_INDEX:-https://download.pytorch.org/whl/cu$CU}"
    "${UVP[@]}" "kokoro>=0.9.4" "$SPACY_EN" numpy soundfile soxr pyarrow huggingface_hub
    "${UVP[@]}" -e . --no-deps
    .venv-tts/bin/python -c "import kokoro, en_core_web_sm, torch; print('kokoro venv ok, cuda', torch.cuda.is_available())"
  fi
  rm -f "$PINS"
fi

# CHECK=0 skips the training-environment check (Colab curation on a T4, which has no bf16).
[[ ${CHECK:-1} == 1 ]] && $PY train/check_env.py
echo "setup done. Train the release: CURATED=<rclone remote:path to the curated set> bash train/phase2.sh"
