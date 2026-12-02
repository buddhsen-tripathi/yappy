<p align="center">
  <img src="docs/assets/yappy-mark.svg" width="96" alt="Yappy">
</p>

<h1 align="center">Yappy</h1>

<p align="center">
  Private, on-device dictation for macOS, tuned for English spoken with an accent.<br>
  Hold a key, speak, let go: the text lands where your cursor is.
</p>

---

Yappy is a menu bar app for Apple Silicon Macs. Speech recognition runs on the Neural Engine, so
nothing you say leaves your Mac. It is built for people whose English isn't the accent most
speech models were trained on, and it gets better at your names and words as you correct it.

This repository holds both halves:

- **`app/`**: the native macOS app (Swift 6, SwiftUI + AppKit, no third-party dependencies).
- **the lab** (`src/yappy/`, `train/`): data, benchmarks, training and CoreML export for the
  speech model, **`yappy-0.1-beta`**, a fine-tune of NVIDIA Parakeet TDT 0.6B v3.

## The app

- **Push to talk.** Hold Left ⌥ (or another key) and speak. Tap it instead for hands-free, and
  tap again to finish.
- **Types where you are.** Text goes into the focused field with a clipboard-preserving paste. If
  nothing is focused, it stays on the clipboard and the pill says so.
- **Voice commands at the end of a sentence:** "… press enter", "new paragraph", "scratch that",
  plus your own custom commands (shortcuts, snippets, apps, links). "Yappy, …" opens a card for
  search and assistant requests.
- **Your vocabulary.** Names and jargon you add are boosted while decoding, live.
- **Learns from your fixes.** Correct a word or two right after dictating, or use Fix on a
  history row, and Yappy adds the term to your vocabulary. It never leaves your Mac.
- **History.** Click a dictation to copy it, replay its audio, fix it or delete it. Recent clips are
  kept locally (optional) and can be cleared at any time.
- **Insights.** Words, speed and streaks, stored as counts only, never what you said.

Requirements: macOS 15 or later, Apple Silicon, and 450–600 MB of disk for the model.

```bash
app/run.sh                    # build, sign and launch (looks for exports/yappy-0.1-beta-coreml)
app/run.sh --package          # a self-contained .dmg with the model inside
swift test --package-path app
```

The app loads the first model bundle it finds: the one picked in Settings, `YAPPY_MODEL_PATH`, the
copy inside the app, `~/Library/Application Support/Yappy/Models/`, then `exports/` in this repo. It
looks for `yappy-0.1-beta-coreml` first and falls back to an earlier `tier1_v1-coreml` lab export.

### Privacy

- No network calls, analytics or accounts. The model, your vocabulary, history, optional audio
  clips and corrections all live in `~/Library/Application Support/Yappy/`, and each can be
  cleared in Settings › Privacy.
- Accessibility is used to read focus (which app, where the cursor is) and to type. Microphone
  access is used only while you hold the key or are in hands-free mode.

## The model: yappy-0.1-beta

| | |
|---|---|
| Base | [`nvidia/parakeet-tdt-0.6b-v3`](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0) |
| Training data | CC0 1.0 and CC BY 4.0 speech (Common Voice, VoxPopuli, LibriSpeech(-PC), AMI Meetings) and Kokoro-82M command clips (Apache-2.0) |
| Format | CoreML: 4-bit palettes on the encoder's feed-forward layers, int8 elsewhere; Neural Engine |
| Licence | CC BY 4.0 (weights), MIT (code) |

Details, attribution, limitations and the evaluation protocol are in
**[docs/MODEL_CARD.md](docs/MODEL_CARD.md)**.

### Benchmarks

<!-- Paste the leaderboard from results/<run>/public_report.md (uv run yappy-bench --public). -->

| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| yappy-0.1-beta (CoreML) | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | **_TBD_** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |
| parakeet-tdt-0.6b-v3 (base) | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | **_TBD_** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |

WER is lower-is-better after Whisper's English normalizer; false triggers should be 0%. Size is
the bundle on disk; memory includes the Neural Engine's wired weights; latency is whole-clip
transcription on an M4 Mac with 16 GB.

## The lab

```bash
uv sync
uv run pytest -q
```

**Benchmarks** (one model per subprocess, safe on a 16 GB Mac):

```bash
uv run yappy-bench --public --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3-coreml
uv run yappy-bench --public --public-limit 200 --public-sets librispeech_clean ami    # quick check
uv run yappy-bench                         # the accent bake-off: EdAcc groups, short clips, commands, latency
```

`--public` writes `results/<run>/public_report.md`, a leaderboard ready to paste into this README and the model card.
EdAcc needs `hf download edinburghcstr/edacc --repo-type dataset --local-dir data/edacc`. The other
sets download on first use into `data/public/`.

**Data and training** (GPU box, see [train/README.md](train/README.md)):

```bash
python -m yappy.tier1 commonvoice --root data/tier1 --cv-dir /data/cv-corpus-en
python -m yappy.tier1 voxpopuli   --root data/tier1
python -m yappy.tier1 librispeech-pc --root data/tier1
python -m yappy.tier1 ami         --root data/tier1
python -m yappy.tier1 commands    --root data/tier1 --splice-from data/tier1/commonvoice_train.jsonl   # Kokoro
python train/repunctuate.py       --root data/tier1          # model casing + punctuation on raw transcripts
python -m yappy.tier1 mix         --root data/tier1 --commercial-only
python train/finetune_parakeet.py --data data/tier1 --preset yappy-0.1-beta
```

Then export on the Mac with `train/export_coreml.sh` and `train/compact_encoder.py`, and benchmark.

### Layout

| path | what |
|---|---|
| `app/` | the macOS app ([architecture](docs/ARCHITECTURE.md)) |
| `src/yappy/asr.py`, `boosting.py` | Python ASR backends (CoreML, MLX) and the decoding-time English guard + phrase boosting the app mirrors |
| `src/yappy/commands.py`, `pauses.py` | the reference command router (pause-aware trailing commands, "Yappy …" wake word) |
| `src/yappy/bench.py`, `data/` | `yappy-bench`: the accent bake-off and `--public` benchmarks |
| `src/yappy/tier1/` | training data: source builders, licence table, the mix builder and its leak checks |
| `train/` | NeMo fine-tune, repunctuation, MLX / CoreML export, compression, runbook |
| `results/` | reports from earlier lab runs |
| `tests/`, `app/Tests/` | Python and Swift tests |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: keep it private and small, add tests, and only
train released models on CC0 / CC BY 4.0 speech (plus Apache-2.0 synthetic speech).

## Licence and acknowledgements

- **Code:** [MIT](LICENSE).
- **Model weights:** CC BY 4.0. `yappy-0.1-beta` is derived from NVIDIA Parakeet TDT 0.6B v3
  (© NVIDIA, CC BY 4.0).
- **Training data:**
  - Mozilla Common Voice (CC0)
  - VoxPopuli (CC0)
  - LibriSpeech and LibriSpeech-PC (CC BY 4.0)
  - the AMI Meeting Corpus (CC BY 4.0)
  - command clips synthesized with Kokoro-82M by hexgrad (Apache-2.0)
- **Evaluation data:**
  - EdAcc (CC BY-SA 4.0)
  - LibriSpeech (CC BY 4.0)
  - AMI (CC BY 4.0)
  - FLEURS (CC BY 4.0)
- **CoreML conversion** builds on the open-source FluidInference `mobius` converter and the
  FluidAudio CoreML export of Parakeet.
