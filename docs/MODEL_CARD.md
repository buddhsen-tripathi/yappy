# Model card: yappy-0.1-beta

**Status: beta, not yet trained.** This card describes the release the pipeline in this repository
builds. The benchmark tables are placeholders until the `yappy-0.1-beta` run finishes and
`yappy-bench --public` has been run on it. Earlier lab models (such as `tier1_v1`) were trained on
non-commercial data and are **not** released under this card.

| | |
|---|---|
| Model | `yappy-0.1-beta`: English speech recognition for on-device dictation, tuned for accented speech |
| Base model | [`nvidia/parakeet-tdt-0.6b-v3`](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0) |
| Architecture | FastConformer encoder + Token-and-Duration Transducer (TDT) decoder, ~0.6B parameters |
| Weights licence | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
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
below, and a link to the CC BY 4.0 licence, and say what you changed.

## Intended use

- **For:** dictation on a Mac, from a close microphone, by people who speak English with an
  accent, particularly Nigerian, Spanish, Arabic and Eastern European. Short commands spoken at the
  end of a dictation ("press enter", "scratch that") and "Yappy, …" requests.
- **Not for:** languages other than English (the base model is multilingual, but the app decodes
  English only and this fine-tune does not target other languages), far-field or multi-speaker
  transcription, speaker identification, or any form of surveillance. Do not use it for decisions
  about people (hiring, grading, medical or legal records) without a human checking every
  transcript.

## Training data

Only speech whose audio **and** transcripts are CC0 1.0 or CC BY 4.0 is used, plus synthetic command
clips from an Apache-2.0 TTS model. The data builder enforces this
(`python -m yappy.tier1 mix --commercial-only`), and every build records each source's licence, and
speakers and hours per source and accent label, in `mix_report.json`.

| source | licence | used for | notes |
|---|---|---|---|
| [Common Voice English](https://commonvoice.mozilla.org/) (Mozilla) | CC0 1.0 | accented train / dev / eval; native replay | accent-filtered (Nigerian and West African, Spanish, Arabic, Eastern European); speakers split by hash |
| [VoxPopuli](https://github.com/facebookresearch/voxpopuli) `en_accented` (Meta) | CC0 1.0 | Spanish / Eastern European / other L2 | split by speaker 60 / 20 / 20 |
| [LibriSpeech](https://www.openslr.org/12) + [LibriSpeech-PC](https://www.openslr.org/145) | CC BY 4.0 | clean native replay (~18% of the mix) | punctuated, cased transcripts |
| [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), `ihm` (University of Edinburgh) | CC BY 4.0 | conversational train; `dev_conversational`; held-out `eval_ami` | official train / dev / test meetings; fillers removed from targets; casing and punctuation restored from the base model |
| Command clips synthesized with [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (hexgrad) | Apache-2.0 | "Yappy, …" requests, trailing commands, hard negatives; command dev | 37 voices (US, UK, Indian, Spanish, Brazilian, Italian) reading English; random gain, noise and band limiting; also spliced after real CC0 / CC BY accented speech; train and dev voice-disjoint |

**Not used for training** (the commercial-only build refuses them): AfriSpeech-200 (CC BY-NC-SA 4.0),
L2-ARCTIC (CC BY-NC 4.0), the Speech Accent Archive (CC BY-NC-SA 2.0), command clips made with
macOS system voices (Apple licence: personal, non-commercial use), and Kokoro commands spliced onto any
of that speech. **EdAcc** (CC BY-SA 4.0) is
evaluation only, and the builders refuse any EdAcc row in a training manifest.

Consequences worth knowing:

- Without AfriSpeech-200, Nigerian and West African training data comes from Common Voice only and is
  thin. `mix_report.json` lists its speakers and hours per accent label.
- The command clips are synthetic. Kokoro's non-English voices read English phonemes, so they add
  timbre and prosody rather than a full accent; real accents reach the commands only through the
  spliced clips. Kokoro's own model card says it was trained on permissive and synthetic audio.

Splits are speaker-disjoint across train, dev and eval, no 4+ word sentence appears in both training
and held-out data, and the build fails if any check is violated.

## Training procedure

- NeMo, the model's own TDT loss, bf16 mixed precision, SpecAugment from the base configuration.
- AdamW, peak learning rate **2.5e-5** (half the earlier lab runs', to stay close to the base model
  on native and conversational speech), 5% linear warm-up, cosine decay to 1e-6, ~3 epochs.
- **BatchNorm frozen** (eval mode, no gradients), so small, accent-skewed batches can't shift the
  running statistics.
- Validation on `dev.jsonl` plus per-group sets (Nigerian, Spanish, Arabic, Eastern European, native,
  conversational, commands), logged at every checkpoint.
- **Checkpoint averaging:** the top-3 and top-5 checkpoints by validation WER are averaged, and an
  average is kept only if it validates better than the single best checkpoint.
- Command: `python train/finetune_parakeet.py --data data/tier1 --preset yappy-0.1-beta`.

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

The numbers come from `uv run yappy-bench --public` (one model per process). Each is pasted from
`results/<run>/public_report.md`.

<!-- Paste the leaderboard from results/<run>/public_report.md here. -->

| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| yappy-0.1-beta (CoreML) | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | **_TBD_** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |
| parakeet-tdt-0.6b-v3 (base) | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | **_TBD_** | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ | _TBD_ |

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

- Accuracy still varies by accent, recording quality and speaking style. Groups that are thin in the
  training data (Arabic- and Nigerian-accented English) improve the least.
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
