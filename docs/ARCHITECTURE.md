# Yappy architecture

Yappy is private dictation for non-native English speakers on macOS, with voice
commands built in. Everything runs on the Mac. After the first model download,
it makes no network calls.

## 1. Resource and latency limits (non-negotiable)

| | limit | notes |
|---|---|---|
| Idle RAM (menu-bar daemon) | < 350 MB | VAD + ASR weights only; LLM unloaded |
| Active dictation peak RAM | < 700 MB | no swap, no GPU contention |
| "Yappy ..." query peak RAM | < 1.8 GB | small LLM loaded on demand, evicted after 3–5 min idle |
| Action command latency (p99) | < 50 ms | "press enter", "scratch that", "new line" |
| Dictation commit latency (p99) | < 250 ms | hotkey release → text at the cursor |
| Local Q&A time to first token (p99) | < 250 ms | "Yappy search this", "Yappy answer" |
| Network calls | 0 | after the first model download |

## 2. Base models

**Speech to text: locked to `parakeet-tdt-0.6b-v3`** (bakeoff_v1 → v2, results in `results/`)

| EdAcc, held-out speakers | accented avg WER | model memory (est.) | ~15 s p99 |
|---|---|---|---|
| Parakeet v3, MLX bf16 (reference) | 12.7% | 2609 MB | 1930 ms |
| **Parakeet v3, CoreML int8 encoder (ships)** | **13.0%** | **698 MB** | **132 ms** |
| Parakeet v3, CoreML 6-bit encoder (fallback) | 13.7% | 575 MB | 159 ms |
| Parakeet v3, CoreML int4 encoder | 22.7% | 375 MB | 138 ms |
| whisper-base / Moonshine medium / small | 25.3% / 25.7% / 27.9% | — | — |

- **Ship:** FluidAudio's CoreML export of Parakeet TDT v3, with the int8 encoder (`Encoder_v2`) on the
  Neural Engine and the preprocessor, LSTM decoder and joint on the CPU. TDT greedy decoding, ported to
  Swift for the app.
- **Own export:** `train/export_coreml.sh` (pinned mobius converter, int8 encoder) reproduces the
  shipping build from a `.nemo`. On the base checkpoint it scores 13.1% WER, with 671 of 750 transcripts
  identical to FluidAudio's build. It is ~15% slower (~15 s p99 149 ms) and 38 MB larger
  (`results/export_check_base`).
- **Fallback:** the 6-bit encoder, if the full app breaks the 700 MB dictation budget. It costs +0.7 pt
  WER.
- **Rejected:** int4 (accuracy collapses).
- **Measurement notes.**
  - "Model memory" counts the memory the Neural Engine wires for its weights, which is not charged to the
    process.
  - The Python runtime (~264 MB) is excluded, because a Swift app doesn't carry it.
  - Latency is for offline whole-clip decoding with a Python decoder loop. A Swift loop and streaming
    commits are faster still.
- **Decoding** (`yappy/boosting.py`), always on in the app:
  - **English-only guard.** The model is multilingual and sometimes switches language on heavy accents;
    non-ASCII output is penalized.
  - **Phrase boosting.** Applies inside the joint's top-64 candidates only: "Yappy" +15, command phrases
    +3.
  - **The wake word is anchored.** "Yappy" is boosted only as the first word of an utterance (bakeoff_v3).
    Unanchored, it cost +1.0 pt WER and put a phantom "yappy" into 6 of 1038 dictation clips.
  - **Effect** (CoreML int8, bakeoff_v3).
    - "Yappy …" commands on the synthetic set: 42.9% → 59.7%.
    - False triggers: 0%.
    - Dictation WER: 13.0% → 13.1%, with 0 phantom "yappy".
  - **What's left is acoustic.** The remaining "Yappy …" failures are garbled command words on
    non-native TTS voices (e.g. "translate se penis"). Tier-1 training targets those.
  - **MLX.** Phrase boosting is not available on MLX: parakeet-mlx's beam decoder boosts the whole
    vocabulary and floods the output with "yappy".
- **Retired:**
  - Moonshine streaming: 2× worse accented WER. Its runner stays in `asr.py` only to reproduce v1.
  - whisper-base: legacy baseline.
  - Whisper `*.en`: 30 s padding, native-accent bias.
  - large-v3-turbo: banned on this machine.

**VAD:** Silero VAD on CoreML/ANE.

**Assistant / rewrite LLM:** 1.5–1.7B class (Qwen3-1.7B or Qwen2.5-1.5B-Instruct, 4-bit MLX).
It never runs on plain dictation or fast-path commands, loads on demand, and is evicted when idle.

**Context search:** Spotlight + SQLite FTS5 + sqlite-vec, with Apple NLContextualEmbedding or
a ~45 MB embedder.

## 3. Two planes

- **Lab (this Python repo):** datasets, the speaker-disjoint benchmark, LoRA/SFT training,
  export to CoreML/ONNX/MLX. Never shipped.
- **Product (native Swift menu-bar app, built later):** hotkey → AVAudioEngine ring buffer →
  VAD + streaming ASR with hotword biasing → command router:
  - fast path: deterministic, pause-aware commands sent as CGEvent/AX key events
  - dictation path: paste into the focused field
  - smart path ("Yappy ..."): focus context (AX selection, clipboard) + local retrieval +
    on-demand LLM shown in a floating panel
  - a passive personalization loop: learn from the user's edits, then train a personal
    LoRA adapter in the background (only while plugged in)

Python stays in the lab. The base model is now picked, but the app, RAG and LLM still get built in
Swift, outside this repo.

## 4. Accents and personalization

Target groups: Nigerian, Spanish, Arabic, Eastern European (+ native US/UK reference).

- **Training mix** (`yappy.tier1`, runbook in `train/README.md`):
  - Nigerian: AfriSpeech-200 (country NG).
  - Spanish, Arabic and Eastern European: accent-filtered Common Voice and L2-ARCTIC.
  - About 3.5k synthetic command clips: macOS voices that are not in the eval set, plus real accented
    speech spliced with a TTS trailing command.
  - 18% clean punctuated English replay: LibriSpeech-PC, plus Common Voice US/UK.
- **Splits:** speaker-disjoint, enforced by the mix builder. L2-ARCTIC is also prompt-disjoint.
- **Expanded held-out eval** (Arabic and Nigerian were thin in EdAcc):
  - AfriSpeech NG test;
  - L2-ARCTIC held-out Arabic speakers;
  - held-out Common Voice speakers;
  - VoxPopuli accented;
  - Speech Accent Archive.
- **Evaluation only: EdAcc.** No training on any EdAcc speaker; the manifest writers refuse EdAcc rows.
- **Fine-tune:** NeMo, native TDT loss, bf16, frozen BatchNorm, cosine LR 5e-5. A smoke run on a Colab
  A100 first, then the B300. Export back to MLX (`train/export_mlx.py`) and CoreML
  (`train/export_coreml.sh`), then re-bench on the Mac.
- Tier 1: multi-accent LoRA merged into the shipped base model.
  Tier 2: a ~5M-parameter personal adapter (2-minute onboarding + learning from edits).

Metrics: accented WER per group, short-clip (1–4 word) and command accuracy, p99 latency on
~1/5/15 s clips, and (once the app exists) how often users edit dictated text.

## 5. Rules for working on this machine (16 GB M4)

- Never keep two models loaded at once. `yappy-bench` runs each model in its own
  subprocess, one at a time.
- No model over ~1B parameters locally (`asr.BANNED`); no 4B+ LLMs.
- Don't load a model in the foreground while a background ML job is running.
- No training here. The CoreML export (`train/export_coreml.sh`, ~6 GB while tracing) runs alone.
