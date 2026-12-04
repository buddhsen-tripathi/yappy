# Model card: yappy-0.1-beta

**Status: beta.** Trained December 2026 by the pipeline in this repository (`results/yappy-0.1-beta-train`,
`results/yappy-0.1-beta-public`). Earlier lab models were trained on non-commercial data and are **not**
released under this card.

| | |
|---|---|
| Model | `yappy-0.1-beta`: English speech recognition for on-device dictation, tuned for accented speech |
| Base model | [`nvidia/parakeet-tdt-0.6b-v3`](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0) |
| Architecture | FastConformer encoder + Token-and-Duration Transducer (TDT) decoder, ~0.6B parameters |
| Weights licence | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) (the mix includes ShareAlike data; `weights_licence` in `mix_report.json`) |
| Code licence | MIT (this repository) |
| Formats | NeMo `.nemo` (training), CoreML bundle `yappy-0.1-beta-coreml` (the macOS app) |
| Runs on | Apple Silicon Macs, macOS 15 or later (Neural Engine) |

## Attribution

`yappy-0.1-beta` is a fine-tune of **NVIDIA Parakeet TDT 0.6B v3**
(<https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3>), © NVIDIA Corporation, licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Changes from the original: further training
on the English data listed below, and conversion to CoreML with weight compression
(4-bit palettes on most encoder feed-forward layers, int8 elsewhere). NVIDIA does not endorse this
model.

If you redistribute `yappy-0.1-beta` or a derivative, keep this attribution, the dataset attributions
below, and a link to the CC BY-SA 4.0 licence, and say what you changed. Derivatives of the weights
must be shared under CC BY-SA 4.0 too.

## Intended use

- **For:** dictation on a Mac, from a close microphone, by people who speak English with an
  accent. Short commands spoken at the
  end of a dictation ("press enter", "scratch that") and "Yappy, …" requests.
- **Not for:** languages other than English (the base model is multilingual, but the app decodes
  English only and this fine-tune does not target other languages), far-field or multi-speaker
  transcription, speaker identification, or any form of surveillance. Do not use it for decisions
  about people (hiring, grading, medical or legal records) without a human checking every
  transcript.

## Training data

Only data whose licence allows commercial use is used: CC0 1.0, CC BY 3.0 / 4.0, CC BY-SA 4.0 and
Apache-2.0 (speech, and synthetic command clips from an Apache-2.0 TTS model). Non-commercial (NC) data
never is, nor are datasets whose terms ask the owner's permission for commercial use. ShareAlike data
makes the weights CC BY-SA 4.0. The data builder enforces this
(`python -m yappy.trainset mix --commercial-only`), and every build records each source's licence, and
speakers and hours per source and accent label, in `mix_report.json`.

The release mix: **246.1 h, 126,546 clips, 8,529 speakers** (thin groups repeated up to 2×).

| source | licence | used for | hours in the mix |
|---|---|---|---|
| [NPTEL Indian English](https://github.com/AI4Bharat/NPTEL2020-Indian-English-Speech-Dataset) (AI4Bharat) | CC BY 3.0 | South Asian lectures | 58.6 |
| [Earnings-22](https://huggingface.co/datasets/revdotcom/earnings22) (Rev) | CC BY-SA 4.0 | earnings calls; speakers mapped to accent groups by the company's country, native-English countries left out | 75.6 |
| [Svarah](https://huggingface.co/datasets/ai4bharat/Svarah) (AI4Bharat) | CC BY 4.0 | Indian English, many speakers | 8.1 |
| [Nigerian accented English](https://huggingface.co/datasets/benjaminogbonna/nigerian_accented_english_dataset) | Apache-2.0 | Nigerian, train / dev / eval | 8.5 |
| [speechocean762](https://huggingface.co/datasets/mispeech/speechocean762) | Apache-2.0 | Mandarin-L1 learners (adults) | 3.0 |
| [Myanmar English accent speech](https://huggingface.co/datasets/freococo/myanmar-english-accent-speech) | CC0 1.0 | Myanmar English | 0.3 |
| [Speech Corpus of English Learners from Mexico](https://mozilladatacollective.com/datasets/cmo29suhm00gjo2078rhmqn3p) (Mozilla Data Collective) | CC BY-SA 4.0 | Spanish-L1 learners; one speaker held out for eval | 3.5 |
| [VoxPopuli](https://github.com/facebookresearch/voxpopuli) `en_accented` (Meta) | CC0 1.0 | European and Eastern European L2 | 14.6 |
| [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), `ihm` (University of Edinburgh) | CC BY 4.0 | conversational; capped at 15 h (the base model has seen it) | 15.0 |
| [LibriSpeech](https://www.openslr.org/12) + [LibriSpeech-PC](https://www.openslr.org/145) | CC BY 4.0 | native replay (18% of the mix) | 44.3 |
| Command clips synthesized with [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (hexgrad) | Apache-2.0 | "Yappy, …" requests, trailing commands, hard negatives (6% of the mix) | 14.7 |

The Kokoro clips use 37 voices (US, UK, Indian, Spanish, Brazilian, Italian) reading English, with
random gain, noise and band limiting; some are spliced after real accented speech. Train and dev voices
are disjoint. Transcripts without casing or punctuation (AMI, VoxPopuli, NPTEL and others) get the base
model's casing and punctuation projected onto the human words (`yappy.trainset.repunct`); fillers are
removed from conversational targets.

**Not used for training:** AfriSpeech-200 (CC BY-NC-SA 4.0), L2-ARCTIC (CC BY-NC 4.0), the Speech
Accent Archive (CC BY-NC-SA 2.0), command clips made with macOS system voices (Apple licence: personal,
non-commercial use), and learner corpora whose terms ask permission for commercial use (IndoLearner,
BAHANA). Common Voice English (CC0) is supported by the pipeline but could not be fetched for this
release. **EdAcc** (CC BY-SA 4.0) is evaluation only, and the builders refuse any EdAcc row in a
training manifest.

Consequences worth knowing:

- **No Arabic-accented training data**, and thin Nigerian (7.6 h of audio), Spanish (12.7 h) and
  Eastern European (10.2 h) data. South Asian English is the largest group (69.6 h).
- The command clips are synthetic. Kokoro's non-English voices read English phonemes, so they add
  timbre and prosody rather than a full accent.

Splits are speaker-disjoint across train, dev and eval, no 4+ word sentence appears in both training
and held-out data, and the build fails if any check is violated.

## Training procedure

- NeMo, the model's own TDT loss, bf16 mixed precision, SpecAugment from the base configuration.
- AdamW, peak learning rate **2.5e-5** (half the earlier lab runs', to stay close to the base model
  on native and conversational speech), 5% linear warm-up, cosine decay to 1e-6, ~3 epochs.
- **BatchNorm frozen** (eval mode, no gradients), so small, accent-skewed batches can't shift the
  running statistics.
- Validation on `dev.jsonl` plus per-group sets (Nigerian, Spanish, Eastern European, native,
  conversational, commands) every 200 steps.
- **Checkpoint averaging:** the top-3 and top-5 checkpoints by validation WER are averaged, and an
  average is kept only if it validates better than the single best checkpoint. For this release
  neither did; the single best checkpoint (step 1000 of 1,110) ships.
- One NVIDIA B300, 3 epochs (1,110 steps of 2,400 s of audio), under an hour:
  `CURATED=<curated set> bash train/phase2.sh`.

## Architecture and export

- **Encoder:** FastConformer, 24 layers, 1024 wide, 8× subsampling, 128-bin log-mel input at 16 kHz.
- **Decoder:** LSTM prediction network + joint network, TDT (predicts tokens and their durations), with
  a SentencePiece vocabulary of 8,192 tokens.
- **CoreML bundle (`yappy-0.1-beta-coreml`):**
  - `Preprocessor`, `Encoder_v2`, `Decoder`, `JointDecisionv3`, the vocabulary, and `decoding.json`
    (the decoding profile the app applies).
  - The encoder runs on the Neural Engine, with a 15 s window. Feed-forward weights in the middle
    20 conformer layers use **4-bit k-means palettes** (one 16-entry palette per 16 output channels).
    The first and last layers, attention, convolution, subsampling and the decoder and joint are
    **int8**.
  - Built by `train/export_coreml.sh` and `train/compact_encoder.py`. Needs macOS 15 or later.
- **Reference numbers for this compression** on an earlier lab fine-tune (`results/compact_v1`):
  - bundle on disk: 603 → 447 MB
  - model memory: 722 → 406 MB
  - EdAcc accented WER: +0.2 points
  - latency: unchanged
- **Decoding in the app:**
  - TDT greedy, with an English-only guard that penalizes non-ASCII output.
  - Phrase boosting inside the joint's top candidates: the user's vocabulary, the command phrases,
    and "Yappy" (only as the first word).

## Evaluation

### Public benchmarks

From `uv run yappy-bench --public` on an M4 Mac with 16 GB (one model per process;
`results/yappy-0.1-beta-public/public_report.md`). WER, lower is better; command columns, higher is better.

| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **yappy-0.1-beta** (CoreML) | 12.7% | 1.9% | 3.7% | 10.8% | 6.4% | **7.1%** | 64.9% | 74.0% | 0.0% | 468 MB | 614 MB | 43 / 63 ms | 54 / 86 ms | 87 / 180 ms |
| parakeet-tdt-0.6b-v3 (base, CoreML) | 12.6% | 2.0% | 3.7% | 11.3% | 7.0% | **7.3%** | 59.7% | 59.7% | 0.0% | n/a | 776 MB | 38 / 81 ms | 51 / 112 ms | 95 / 214 ms |

### Held-out speakers from the training sources

Speakers never seen in training or dev (`results/yappy-0.1-beta-train`). These sets come from the same
sources as the training data, so part of each gain is the domain and transcript style.

| eval set | hours | base | yappy-0.1-beta |
|---|---|---|---|
| Eastern European (Earnings-22, VoxPopuli) | 2.3 | 23.6% | 10.8% |
| Spanish (Earnings-22, Mexico learners, VoxPopuli) | 3.0 | 25.3% | 14.5% |
| AMI meetings | 7.8 | 14.1% | 9.4% |
| Nigerian English | 0.6 | 12.7% | 11.3% |

| test set | source | licence |
|---|---|---|
| EdAcc (held-out accented conversational speakers) | [edinburghcstr/edacc](https://huggingface.co/datasets/edinburghcstr/edacc) | CC BY-SA 4.0 |
| LibriSpeech test-clean / test-other | [OpenSLR 12](https://www.openslr.org/12) | CC BY 4.0 |
| AMI Meetings test (ihm) | [edinburghcstr/ami](https://huggingface.co/datasets/edinburghcstr/ami) | CC BY 4.0 |
| FLEURS en_us test | [google/fleurs](https://huggingface.co/datasets/google/fleurs) | CC BY 4.0 |
| Yappy Command Suite | generated locally with macOS voices; not distributed | — |

- **WER:** references and hypotheses are normalized with Whisper's English text normalizer before
  scoring.
- **Command Suite:** wake-word ("Yappy, …") accuracy, trailing-command accuracy, and false triggers
  on plain dictation, which should be 0%.
- **Size:** the bundle on disk.
- **Memory:** process footprint plus the Neural Engine's wired memory for the weights.
- **Latency:** whole-clip transcription time on ~1 s, ~5 s and ~15 s clips, measured on an M4 Mac
  with 16 GB.

## Limitations and risks

- **No measurable gain on EdAcc**, the independent accented-conversation benchmark (12.7% vs the base
  model's 12.6%). The gains above are on the training sources' domains (calls, parliament, meetings,
  read speech) and on commands, not yet on accents in general.
- Accuracy still varies by accent, recording quality and speaking style. Arabic-accented English has no
  training data, and Nigerian, Spanish and Eastern European data is thin.
- Like other transducer models, it can drop or substitute rare names. The app's vocabulary boosting
  helps but can also insert a boosted word where it wasn't said.
- Fillers ("um", "uh") are removed from conversational training targets on purpose, so the model
  tends to omit them.
- The base model's training data and any biases in it carry over. See NVIDIA's model card for the base
  model.

## Privacy

The model runs entirely on the user's Mac. The Yappy app sends no audio, text or usage data anywhere.
Recent audio clips and corrections, if the user keeps them, stay in
`~/Library/Application Support/Yappy/`.

## Citation

If you use this model, please cite the base model and the datasets you rely on, and link to this
repository.
