#!/usr/bin/env bash
# Convert a fine-tuned Parakeet-TDT .nemo to the CoreML bundle the Yappy runner (and FluidAudio) loads:
#   Preprocessor.mlmodelc  Encoder_v2.mlmodelc (int8)  Decoder.mlmodelc  JointDecisionv3.mlmodelc
#   parakeet_v3_vocab.json
#
#   train/export_coreml.sh runs/yappy-0.1-beta/.../yappy-0.1-beta_best.nemo exports/yappy-0.1-beta-int8-coreml
#   uv run yappy-bench --models parakeet-coreml:exports/yappy-0.1-beta-coreml ...
#
# macOS only (xcrun coremlcompiler). Uses FluidInference/mobius's converter at a pinned commit, in its own
# env built from mobius's exact pins (coremltools 9.0b1, NeMo 2.3.1, torch 2.7.0), so the lab env is untouched.
# One deviation: Python 3.11 + scipy 1.16.3 instead of 3.10.12 + scipy 1.15.3, whose macOS wheel no longer
# loads on macOS 27 ("__DATA/__thread_bss has a zero-fill section type" from dyld).
# HEAVY: traces the 0.6B model in torch (~5-6 GB RAM, several minutes). Run it alone on the 16 GB Mac:
# no bake-off, no other model loaded.
set -euo pipefail

NEMO="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUT="$(mkdir -p "$2" && cd "$2" && pwd)"
MOBIUS_COMMIT=1582afa3e67eca73240cf06df8aad1c63aa8d46c
WORK="${YAPPY_MOBIUS_DIR:-$HOME/.cache/yappy/mobius}"
VENV="${WORK}-venv311"
PY="$VENV/bin/python"
CONV="$WORK/models/stt/parakeet-tdt-v3-0.6b/coreml"
HERE="$(cd "$(dirname "$0")" && pwd)"

[[ "$(uname)" == Darwin ]] || { echo "CoreML export needs macOS (xcrun coremlcompiler)"; exit 1; }
xcrun --find coremlcompiler >/dev/null

# 1. Converter at the pinned commit.
if [[ ! -d "$WORK/.git" ]]; then
  git clone --filter=blob:none https://github.com/FluidInference/mobius.git "$WORK"
fi
git -C "$WORK" fetch --quiet origin "$MOBIUS_COMMIT" || true
git -C "$WORK" checkout --quiet "$MOBIUS_COMMIT"
if ! "$PY" -c "import nemo.collections.asr, coremltools, scipy.sparse.linalg" 2>/dev/null; then
  REQS="$(mktemp)"
  (cd "$CONV" && uv export --frozen --no-hashes --no-emit-project --no-header) \
    | sed -E 's/^scipy==.*/scipy==1.16.3/' > "$REQS"
  rm -rf "$VENV" && uv venv -q -p 3.11 "$VENV"
  uv pip install -q --python "$PY" -r "$REQS"
  uv pip install -q --python "$PY" kmeans1d==0.5.1  # deterministic palettes (train/compact_encoder.py)
  rm -f "$REQS"
fi

# 2. NeMo -> fp32 .mlpackage (15 s window; I/O names match yappy.asr.ParakeetCoreML).
PKG="$OUT/mlpackage"
(cd "$CONV" && "$PY" convert-parakeet.py --nemo-path "$NEMO" --output-dir "$PKG")

# 3. int8 encoder (= FluidAudio's Encoder_v2: per-channel symmetric linear int8 weights).
("$PY" "$HERE/quantize_encoder.py" "$PKG/parakeet_encoder.mlpackage" "$PKG/encoder_int8.mlpackage")

# 4. Compile and lay out under the names the runner loads.
compile() { # <mlpackage> <name>
  rm -rf "$OUT/$2.mlmodelc" "$OUT/.tmp_compile"
  mkdir -p "$OUT/.tmp_compile"
  xcrun coremlcompiler compile "$1" "$OUT/.tmp_compile" >/dev/null
  mv "$OUT/.tmp_compile/$(basename "$1" .mlpackage).mlmodelc" "$OUT/$2.mlmodelc"
  rm -rf "$OUT/.tmp_compile"
}
compile "$PKG/parakeet_preprocessor.mlpackage" Preprocessor
compile "$PKG/encoder_int8.mlpackage" Encoder_v2
compile "$PKG/parakeet_decoder.mlpackage" Decoder
compile "$PKG/parakeet_joint_decision_single_step.mlpackage" JointDecisionv3

# 5. Vocabulary (id -> piece), from the checkpoint's tokenizer.
("$PY" - "$NEMO" "$OUT/parakeet_v3_vocab.json" <<'EOF'
import json, sys, tarfile, tempfile
from pathlib import Path
import sentencepiece as spm
with tempfile.TemporaryDirectory() as d:
    with tarfile.open(sys.argv[1]) as tf:
        tf.extractall(d)
    sp = spm.SentencePieceProcessor(model_file=str(next(Path(d).rglob("*tokenizer.model"))))
    Path(sys.argv[2]).write_text(json.dumps({str(i): sp.id_to_piece(i) for i in range(sp.get_piece_size())},
                                            ensure_ascii=False))
EOF
)
# 6. Decoding profile. A fine-tuned model knows "Yappy" without the +15 wake boost, which then only adds
# phantom "yappy" (tier1_v1: 139/1038 EdAcc clips); default to wake +0, commands +3.
# Override: YAPPY_WAKE_WEIGHT=15 train/export_coreml.sh ...
printf '{"wake_weight": %s, "command_weight": %s}\n' "${YAPPY_WAKE_WEIGHT:-0}" "${YAPPY_COMMAND_WEIGHT:-3}" \
  > "$OUT/decoding.json"
du -sh "$OUT"/*.mlmodelc
echo "done: $OUT  (bench it with: uv run yappy-bench --models parakeet-coreml:$OUT)"
