#!/usr/bin/env bash
# Build every Tier-1 source in parallel on the GPU box, each in the background with its own log.
# A job whose files and log stop growing for STALL seconds (default 600) is killed and skipped;
# `yappy.tier1 mix` then builds from whatever finished.
#
#   L2_URL=<signed zip url> SAA_URL=<signed zip url> [HF_TOKEN=...] bash train/fetch_tier1.sh [jobs...]
#   jobs: librispeech-pc voxpopuli l2arctic saa afrispeech   (default: all whose inputs are available)
#
# L2_URL / SAA_URL: Kaggle omzack/l2arctic-speech-corpus and rtatman/speech-accent-archive bundle
# links (kaggle datasets download, or a signed URL); they are fetched with aria2c, 16 connections.
# AfriSpeech-200 is gated on Hugging Face: accept the terms, then pass HF_TOKEN.
# Common Voice is not fetched: it needs a Mozilla Data Collective login (use `yappy.tier1 commonvoice`).
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=${ROOT:-data/tier1}
STALL=${STALL:-600}
PY=${PY:-.venv/bin/python}
LOGS=$ROOT/logs
mkdir -p "$ROOT/raw" "$LOGS"
export HF_HUB_ENABLE_HF_TRANSFER=1 PYTHONUNBUFFERED=1

jobs=("$@")
if [[ ${#jobs[@]} -eq 0 ]]; then
  jobs=(librispeech-pc voxpopuli)
  [[ -n "${L2_URL:-}" ]] && jobs+=(l2arctic)
  [[ -n "${SAA_URL:-}" ]] && jobs+=(saa)
  [[ -n "${HF_TOKEN:-}" ]] && jobs+=(afrispeech)
fi

fetch_zip() {  # url dest_dir
  local zip="$ROOT/raw/$(basename "$2").zip"
  if [[ ! -f "$2/.unzipped" ]]; then
    aria2c -q -x16 -s16 -k8M --file-allocation=none --console-log-level=warn -d "$(dirname "$zip")" \
      -o "$(basename "$zip")" "$1" && mkdir -p "$2" && unzip -q -o "$zip" -d "$2" && touch "$2/.unzipped" \
      && rm -f "$zip"
  fi
}

run() {  # name -> builds one source; output goes to $LOGS/<name>.log
  case $1 in
    # Replay is ~18% of the mix: train-clean-100 (100 h) covers it; add train-clean-360 for bigger mixes.
    librispeech-pc) $PY -m yappy.tier1 librispeech-pc --root "$ROOT" --train-subsets ${LS_SUBSETS:-train-clean-100} ;;
    voxpopuli)      $PY -m yappy.tier1 voxpopuli --root "$ROOT" ;;
    l2arctic)       fetch_zip "$L2_URL" "$ROOT/raw/l2arctic" \
                      && $PY -m yappy.tier1 l2arctic --root "$ROOT" --l2-dir "$ROOT/raw/l2arctic" --workers 8 ;;
    saa)            fetch_zip "$SAA_URL" "$ROOT/raw/saa" \
                      && $PY -m yappy.tier1 saa --root "$ROOT" --saa-dir "$ROOT/raw/saa" ;;
    afrispeech)     $PY -m yappy.tier1 afrispeech --root "$ROOT" --workers 8 ;;
    afrispeech-mirror) $PY -m yappy.tier1 afrispeech --root "$ROOT" --mirror --workers 20 ;;
    *) echo "unknown job $1"; return 2 ;;
  esac
}

size_of() {  # bytes under the job's raw + audio dirs, plus its log (progress signal)
  local s
  s=$(du -sb "$ROOT/raw/$1" "$ROOT/raw/${1//-/_}" "$ROOT/audio/afrispeech" "$ROOT/raw/LibriSpeech" "$ROOT/audio/${1//-/}" \
        "$ROOT/audio/${1//-/_}" "$LOGS/$1.log" ~/.cache/huggingface 2>/dev/null | awk '{t+=$1} END {print t+0}')
  echo "$s"
}

declare -A pid
for j in "${jobs[@]}"; do
  ( run "$j" ) >"$LOGS/$j.log" 2>&1 &
  pid[$j]=$!
  echo "started $j (pid ${pid[$j]}, log $LOGS/$j.log)"
done

declare -A last size status
for j in "${jobs[@]}"; do last[$j]=$SECONDS; size[$j]=-1; done
while :; do
  running=0
  for j in "${jobs[@]}"; do
    [[ -n "${status[$j]:-}" ]] && continue
    if ! kill -0 "${pid[$j]}" 2>/dev/null; then
      wait "${pid[$j]}"; rc=$?
      status[$j]=$([[ $rc -eq 0 ]] && echo ok || echo "failed ($rc)")
      echo "$(date +%T) $j: ${status[$j]}"
      [[ $rc -ne 0 ]] && tail -5 "$LOGS/$j.log" | sed "s/^/    $j| /"
      continue
    fi
    running=1
    s=$(size_of "$j")
    if [[ $s != "${size[$j]}" ]]; then size[$j]=$s; last[$j]=$SECONDS
    elif (( SECONDS - last[$j] > STALL )); then
      pkill -TERM -P "${pid[$j]}" 2>/dev/null; kill -TERM "${pid[$j]}" 2>/dev/null
      status[$j]="stalled (no progress for ${STALL}s), skipped"
      echo "$(date +%T) $j: ${status[$j]}"
    fi
  done
  (( running )) || break
  sleep 30
done
echo "== fetch summary"
for j in "${jobs[@]}"; do echo "  $j: ${status[$j]}"; done
ls -1 "$ROOT"/*_{train,dev,eval}.jsonl 2>/dev/null | sed 's/^/  built: /'
