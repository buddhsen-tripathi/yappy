#!/usr/bin/env bash
# yappy-0.1-beta on the GPU box, from the curated set to the trained model. Run from the repo root
# after train/setup_gpu.sh, with an rclone remote that can read the curated set:
#
#   CURATED=r2:yappy-data/yappy/curated bash train/phase2.sh
#   STAGES="check smoke" bash train/phase2.sh          # re-run some stages (each one is resumable)
#
# Stages, in order:
#   pull   copy the curated set (yappy.trainset.curate, built on Colab by train/curate_colab.ipynb)
#          and unpack it into ROOT; every manifest's audio is checked to be on disk
#   check  mix_report.json: licences, leaks, dev sets. Stops the run on any error.
#   smoke  60-step dry run of the trainer on this mix (catches a broken stack before the long run)
#   train  --preset yappy-0.1-beta (lr 2.5e-5, frozen BatchNorm, top-3 / top-5 averaging)
#
# Env: CURATED (rclone path or local folder of the curated set), ROOT (data/trainset), EPOCHS (3),
#      WANDB (project, optional), PY (.venv/bin/python if present, else python3), STAGES (all of the above).
# While training: python train/curves.py runs/yappy-0.1-beta
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=${ROOT:-data/trainset}
CURATED=${CURATED:-r2:yappy-data/yappy/curated}
RUN=yappy-0.1-beta
if [[ -z "${PY:-}" ]]; then [[ -x .venv/bin/python ]] && PY=.venv/bin/python || PY=python3; fi
STAGES=${STAGES:-pull check smoke train}
mkdir -p "$ROOT/logs"
exec > >(tee -a "$ROOT/logs/phase2.log") 2>&1

stage() {  # name command...
  local name=$1; shift
  [[ " $STAGES " == *" $name "* ]] || return 0
  echo "== $(date +%T) $name"
  local t=$SECONDS
  "$@"
  echo "== $(date +%T) $name done in $(( (SECONDS - t) / 60 )) min"
}

pull() {
  local dir=$CURATED
  if [[ ! -d $CURATED ]]; then  # an rclone remote: mirror it (stale files from an older set go too),
    dir=data/curated          # then check every file arrived
    rclone sync "$CURATED" "$dir" --transfers 8 --multi-thread-streams 8 --retries 5
    rclone check "$CURATED" "$dir" --size-only
  fi
  $PY -m yappy.trainset.curate unpack --curated "$dir" --root "$ROOT"
}

train() {
  $PY train/finetune_parakeet.py --data "$ROOT" --preset $RUN --epochs "${EPOCHS:-3}" ${WANDB:+--wandb "$WANDB"}
  local best; best=$(ls -t runs/$RUN/*/best.json runs/$RUN/best.json 2>/dev/null | head -1 || true)
  [[ -n $best ]] || { echo "no best.json under runs/$RUN"; return 1; }
  local dir; dir=$(dirname "$best")
  cp "$ROOT/mix_report.json" "$dir/"
  echo "artifacts in $dir:"; ls -la "$dir"/{"$RUN"_best.nemo,best.json,val_history.json,mix_report.json}
}

stage pull pull
stage check $PY -m yappy.trainset check-report --root "$ROOT"
stage smoke $PY train/finetune_parakeet.py --data "$ROOT" --smoke
stage train train
python3 train/curves.py "runs/$RUN" || true
