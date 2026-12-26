<p align="center">
  <img src="docs/assets/yappy-mark.svg" width="96" alt="Yappy">
</p>

<h1 align="center">Yappy</h1>

<p align="center">
  <b>Private voice dictation and voice control for macOS, built for accented English.</b>
</p>

<p align="center">
  <a href="https://heyyappy.com/download">Download</a> ·
  <a href="https://heyyappy.com">Website</a> ·
  <a href="https://heyyappy.com/model">Model</a> ·
  <a href="https://heyyappy.com/privacy">Privacy</a>
</p>

---

Hold a key, talk, and Yappy types what you said into any app.
Start with "Yappy, …" and it answers, searches or does it for you.
Speech recognition runs on your Mac, with a model fine-tuned for English spoken with an accent.

## Features

- **Dictate anywhere.** Hold Left ⌥, speak, let go. The text lands where your cursor is.
- **Built for accents.** [`yappy-0.1-beta`](https://huggingface.co/Buddhsen/yappy-0.1-beta) is trained on 246 hours of accented English.
- **Lives in the notch.** Your words appear as you speak.
- **Fix it by voice.** Say "Thursday, not Tuesday" or "make it shorter" right after you dictate.
- **Learns your words.** Add names and jargon, or correct a word once.
- **Voice commands.** "Press enter", "new paragraph", "scratch that", or your own.
- **Ask, search and do.** Answers, web searches, apps, music, windows, timers and email drafts.
- **Private.** Your voice never leaves your Mac. No account, no analytics.

## Things to say

| Say | What happens |
|---|---|
| *anything, holding ⌥* | Typed where your cursor is |
| "… question mark", "… thumbs up emoji" | The symbol |
| "… press enter" | Enter; in a chat app, that sends |
| "… send it" | Sends, in chat and mail apps |
| "Thursday, not Tuesday" | Fixes what you just said |
| "Yappy, what's 15% of 240?" | The answer, in the notch |
| "Yappy, search best ramen in Lagos" | Your browser, or an answer with sources in the notch |
| "Yappy, open Safari" · "open github dot com" | Opens it |
| "Yappy, pause the music" · "next song" | Media keys |
| "Yappy, put this window on the left" | Moves the window in front |
| "Yappy, set a timer for 10 minutes" | Rings when it's done |
| "Yappy, make it more formal" | Rewrites the selection, or what you just dictated |
| "Yappy, undo" | Takes back Yappy's last change |

The Commands page lists the built-in actions. Answers, rewrites and some actions require Apple Intelligence.

### Voice control

- **Point at it.** "Yappy, where's dark mode?" rings the button or menu in the app in front.
- **Yappy Dive** is experimental and off by default. In Settings › Privacy, allow window sharing, download the 3.35 GB model, then enable Dive. Say "Yappy Dive", then "open Calculator" or "put this on the left".
  - Check the destination and text in the notch. Say "yes" to approve a prompt. Say "stop", press Esc or click outside Yappy to end Dive.
  - Use a test account and disposable drafts. Dive can choose the wrong control, and some clicks happen without confirmation.
  - It isn't reliable yet. Simple requests can fail, and it can say it's done when it isn't.

## Install

Download it from **[heyyappy.com/download](https://heyyappy.com/download)**.

- macOS 15 or later on Apple Silicon.
- About 500 MB of disk for the speech model, downloaded on first run.
- Answers and rewrites need macOS 26 with Apple Intelligence. Dictation and Dive run without it.
- Yappy tells you when an update is out. It never installs anything itself.

## Privacy

Your voice is transcribed on your Mac and is never uploaded. There is no account and no analytics.

Yappy connects to these services for downloads, update checks and optional search.

| When | What is sent | Code |
|---|---|---|
| First run | A download of the speech model from models.heyyappy.com, checked against pinned SHA-256s | `ModelRelease+Current.swift` |
| Optional Dive setup | A 3.35 GB model download from Google’s Hugging Face repository, verified against a pinned SHA-256 | `Gemma.swift`, `ModelDownload.swift` |
| Once a day | A fetch of heyyappy.com/version.json (off in Settings) | `UpdateCheck.swift` |
| "Yappy, search …", only with results in the notch turned on | The search words, to search.heyyappy.com, which uses the TinyFish free tier and caches results for a day under a hash | `WebSearch.swift`, `search/` |

- Answers, fixes and rewrites use Apple's on-device model (`LocalModel.swift`).
- The microphone is on while you hold the key, dictate hands-free or use Dive.
- Accessibility lets Yappy see where your cursor is and type there.
- "Yappy, where's …" and Dive use window sharing to read control names, positions and short visible text on your Mac. The planner skips field contents and terminals. To verify edits and submissions, Swift reads back the expected text locally. The planner does not receive that readback.
- A local answer that needs live information prompts you to ask for a search. Explicit searches and confirmed Dive links can open your browser, where the browser and destination site's privacy settings apply.
- Yappy Dive keeps the microphone on until you stop it, or for three minutes with nothing said.
- Your vocabulary, history, optional recordings and corrections stay in `~/Library/Application Support/Yappy/`. Settings › Privacy clears them.

[heyyappy.com/privacy](https://heyyappy.com/privacy) lists everything Yappy reads, keeps and sends.

## This repository

- **`app/`**: the macOS app (Swift 6, SwiftUI + AppKit; its one dependency is llama.cpp, for Yappy Dive).
- **the lab** (`src/yappy/`, `train/`): data, benchmarks, training and CoreML export for the speech model.
- **`search/`**: the Cloudflare Worker behind search.heyyappy.com.
- **`site/`**: heyyappy.com.

### Build from source

```bash
hf download Buddhsen/yappy-0.1-beta --include "coreml/*" --local-dir models   # the model (468 MB)
mkdir -p exports && mv models/coreml/yappy-0.1-beta-coreml exports/
app/run.sh                    # build, sign and launch (looks for exports/yappy-0.1-beta-coreml)
app/run.sh --package          # the release .dmg (speech model downloads on first run). Signed
                              # with Developer ID and notarized when that identity and YAPPY_NOTARY_PROFILE are set
app/run.sh --package --with-model   # an offline .dmg with the model inside
swift test --package-path app
```

The release app includes the decision model. For source builds, export it with [train/README.md](train/README.md) before building. Dive needs Gemma too. Download it in Settings › Privacy or stage it for development with these commands.

```bash
hf download google/gemma-4-E2B-it-qat-q4_0-gguf gemma-4-E2B_q4_0-it.gguf --local-dir data/models   # 3.3 GB
mv data/models/gemma-4-E2B_q4_0-it.gguf data/models/gemma-4-e2b.gguf
```

The app loads the first model bundle it finds: the one picked in Settings, `YAPPY_MODEL_PATH`, the
copy inside the app, `~/Library/Application Support/Yappy/Models/`, then `exports/` in this repo, each
under the name `yappy-0.1-beta-coreml`.

## The model: yappy-0.1-beta

| | |
|---|---|
| Base | [`nvidia/parakeet-tdt-0.6b-v3`](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0) |
| Training data | 246 h of commercially licensed speech: accented English (NPTEL, Earnings-22, Svarah, Nigerian English, speechocean762, Myanmar English, Mexico learners, VoxPopuli), AMI meetings, LibriSpeech-PC replay, and Kokoro-82M command clips |
| Format | CoreML: 4-bit palettes on the encoder's feed-forward layers, int8 elsewhere; Neural Engine |
| Licence | CC BY-SA 4.0 (weights), GPL-3.0 (code) |
| Download | [huggingface.co/Buddhsen/yappy-0.1-beta](https://huggingface.co/Buddhsen/yappy-0.1-beta): NeMo weights and the CoreML bundle |

Details, attribution, limitations and the evaluation protocol are in
**[docs/MODEL_CARD.md](docs/MODEL_CARD.md)**.

### Benchmarks

From `results/yappy-0.1-beta-public/public_report.md`:

| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **yappy-0.1-beta** (CoreML) | 12.7% | 1.9% | 3.7% | 10.8% | 6.4% | **7.1%** | 64.9% | 74.0% | 0.0% | 468 MB | 614 MB | 43 / 63 ms | 54 / 86 ms | 87 / 180 ms |
| parakeet-tdt-0.6b-v3 (base, CoreML) | 12.6% | 2.0% | 3.7% | 11.3% | 7.0% | **7.3%** | 59.7% | 59.7% | 0.0% | n/a | 776 MB | 38 / 81 ms | 51 / 112 ms | 95 / 214 ms |

WER is lower-is-better after Whisper's English normalizer; false triggers should be 0%. Size is
the bundle on disk; memory includes the Neural Engine's wired weights; latency is whole-clip
transcription on an M4 Mac with 16 GB. The release improves meetings, read speech and commands; EdAcc
(accented conversation) is unchanged, which is the next round's target.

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

**The model pipeline** (see [train/README.md](train/README.md)):

1. **Curate** on Colab: `train/curate_colab.ipynb` runs `python -m yappy.trainset.curate run …`, which
   builds each source, repunctuates, renders the command clips, mixes, checks licences and leaks, and
   packs the curated set into a Cloudflare R2 bucket.
2. **Train** on a GPU box: `CURATED=r2:<bucket>/curated bash train/phase2.sh` (pull, check, smoke, train).
3. **Export** on the Mac: `train/export_coreml.sh`, then `train/compact_encoder.py` (4-bit palettes).
4. **Benchmark** on the Mac: `uv run yappy-bench --public …`.

### Layout

The Python code is one package, `yappy`, in the standard `src/` layout: `src/` keeps the package from
being imported straight from the checkout, and `src/yappy/` is what `import yappy` loads.

| path | what |
|---|---|
| `app/` | the macOS app ([architecture](docs/ARCHITECTURE.md)) |
| `src/yappy/asr.py`, `boosting.py` | Python ASR backends (CoreML, MLX) and the decoding-time English guard + phrase boosting the app mirrors |
| `src/yappy/commands.py`, `pauses.py` | the reference command router (pause-aware trailing commands, "Yappy …" wake word) |
| `src/yappy/intent/` | the shared examples and scorer for understanding what was said, for the small model planned for 1.0 |
| `src/yappy/trainset/` | pipeline stage 1, the training set: source builders (`sources`, `extras`), command clips, repunctuation, the mix and its licence / leak checks, and `curate` (staging, packing, R2) |
| `train/` | stages 2 and 3: GPU setup, the NeMo fine-tune (`phase2.sh`), CoreML export and compression; and the decision model (`decide.py`, `export_decide.py`) |
| `src/yappy/bench.py`, `evalsets/` | stage 4: `yappy-bench`, the accent bake-off and the `--public` benchmarks |
| `results/` | benchmark and training reports (`yappy-0.1-beta-*` for the release; the rest are earlier lab runs) |
| `search/` | the search.heyyappy.com Worker ([deploy](search/README.md)) |
| `site/` | heyyappy.com (Astro, on Cloudflare) |
| `tools/` | model release pins, Swift test fixtures, synthetic "Yappy, open <app>" clips |
| `tests/`, `app/Tests/` | Python and Swift tests |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: keep it private and small, add tests, and
train released models only on data that allows commercial use (CC0, CC BY, CC BY-SA, Apache-2.0; never NC).

## Licence and acknowledgements

- **Code:** [GPL-3.0](LICENSE), © 2026 Buddhsen Tripathi. Versions you share must stay open under the same licence, and keep the credit in [NOTICE](NOTICE).
- **Model weights:** CC BY-SA 4.0. `yappy-0.1-beta` is derived from NVIDIA Parakeet TDT 0.6B v3
  (© NVIDIA, CC BY 4.0).
- **In the app:** [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). Yappy Dive runs Google's Gemma 4 E2B
  (Apache-2.0), and the decision model is a fine-tune of BAAI's bge-small-en-v1.5 (MIT) on synthetic data.
- **Training data:**
  - NPTEL Indian English by AI4Bharat (CC BY 3.0), Svarah by AI4Bharat (CC BY 4.0)
  - Earnings-22 by Rev (CC BY-SA 4.0)
  - Nigerian accented English (Apache-2.0), speechocean762 (Apache-2.0), Myanmar English accent speech (CC0)
  - Speech Corpus of English Learners from Mexico, Mozilla Data Collective (CC BY-SA 4.0)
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
