# Yappy

Tiny, private dictation for non-native English speakers on macOS, with voice commands
("press enter", "scratch that", "Yappy search this", "Yappy answer"). Everything runs on
the Mac.

This repo is the **lab**: benchmarks and training in Python. The macOS app comes later, in
Swift. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the limits, model choices and
plan.

## Setup

```bash
uv sync
# Evaluation data (~7 GB, eval only, never trained on)
hf download edinburghcstr/edacc --repo-type dataset --local-dir data/edacc
```

## ASR bake-off

```bash
uv run yappy-bench                     # full roster: one model per subprocess, one at a time
uv run yappy-bench --models whisper-base --per-group 8 --short-per-group 5 --run smoke
uv run yappy-bench report results/<run>   # rebuild report.md from saved results
uv run yappy-bench --models parakeet-coreml:exports/tier1-coreml --boost-wer \
    --eval-manifest data/tier1/eval_*.jsonl      # a fine-tuned export + the expanded held-out sets
```

Default roster: Parakeet TDT v3 on CoreML, which ships (int8 encoder on the Neural Engine), and on MLX
as the accuracy reference. Results: `results/bakeoff_v1` (base model choice) and `results/bakeoff_v2`
(CoreML vs MLX, phrase boosting).

Writes `results/<run>/<model>.json` (every clip's reference and output) and
`results/<run>/report.md` with:

1. WER per accent group on held-out EdAcc speakers (Nigerian, Spanish, Arabic,
   Eastern European, native US/UK reference)
2. short-clip (1–4 words) WER and exact-match rate
3. command accuracy, wake-word recall and false triggers, with and without decoding-time boosting. These use synthetic macOS
   `say` voices, so they test the parser and wake word, not real accents.
4. p50/p99 latency on ~1 s / 5 s / 15 s clips, and peak memory

## Code

| file | what |
|---|---|
| `src/yappy/asr.py` | ASR backends returning `Transcript(text, words=[Word(text, start, end)])`: Parakeet v3 CoreML (int8 / 6-bit / int4 encoder, TDT greedy + boosting), Parakeet v3 MLX, whisper-base; Moonshine (retired). Local Tier-1 exports via `parakeet-coreml:<dir>` / `parakeet-mlx:<dir>`. Refuses models too big for 16 GB. |
| `src/yappy/boosting.py` | Decoding-time English-only guard and phrase boosting ("Yappy" + command phrases). |
| `src/yappy/memstat.py` | Physical footprint / lifetime peak via `proc_pid_rusage` (what Activity Monitor shows). |
| `src/yappy/commands.py` | Command router. Trailing commands ("press enter") count only after a pause or as the whole utterance. "Yappy …" commands use a two-level wake-word match and sound-alike matching for command words. |
| `src/yappy/pauses.py` | Silence before each word, measured from audio energy (Parakeet timings have no gaps). |
| `src/yappy/data/edacc.py` | EdAcc loader (eval only): accent groups, balanced across speakers. |
| `src/yappy/data/commands_synth.py` | 19 command / non-command phrases × 11 macOS voices (eval). |
| `src/yappy/data/manifest_eval.py` | Tier-1 held-out manifests as bench eval sets. |
| `src/yappy/bench.py` | Bake-off runner and report. |
| `src/yappy/tier1/` | Tier-1 data: source builders (AfriSpeech, Common Voice, L2-ARCTIC, VoxPopuli, LibriSpeech-PC, Speech Accent Archive), synthetic command clips, the mix builder with speaker-disjoint / no-EdAcc / no-shared-sentence checks. |
| `train/` | NeMo fine-tune (`--smoke` for a Colab A100 dry run), export to MLX and CoreML, runbook. GPU box only, never the Mac. |

```bash
uv run pytest -q
```
