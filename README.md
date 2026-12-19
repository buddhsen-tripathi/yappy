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
- **In the notch.** On a MacBook, Yappy grows out of the camera notch while it listens and shows
  the words as they come. Other screens get a small floating pill.
- **Types where you are.** Text goes into the focused field with a clipboard-preserving paste. If
  nothing is focused, it stays on the clipboard and Yappy says so.
- **Reads what you meant.** Say "question mark", "comma" or "thumbs up emoji" and get the symbol.
  "Tuesday, sorry, Thursday" types Thursday. "Press enter" sends in chat apps and mail.
- **Voice commands at the end of a sentence:** "… press enter", "new paragraph", "scratch that",
  plus your own custom commands (shortcuts, snippets, apps, links).
- **Change it by voice.** Right after a dictation, say "change Maria to Mariam", "Thursday, not
  Tuesday", "actually, make that four" or "make it shorter". Click Yappy to undo.
- **"Yappy, …"** asks Apple's on-device model (macOS 26 with Apple Intelligence): answers appear
  in the notch, "Yappy, search …" opens a web search (or, if you choose, answers in the notch
  with sources), "Yappy, open Safari" or "pause the music" does it, and "Yappy, make it more
  formal" rewrites the selection or what you just said.
- **Your vocabulary.** Names and jargon you add are boosted while decoding, live.
- **Learns from your fixes.** Correct a word or two right after dictating, or use Fix on a
  history row, and Yappy adds the term to your vocabulary. It never leaves your Mac.
- **History.** Click a dictation to copy it, replay its audio, fix it or delete it. Recent clips are
  kept locally (optional) and can be cleared at any time.
- **Insights.** Words, speed and streaks, stored as counts only, never what you said.

Requirements: macOS 15 or later, Apple Silicon, and 450–600 MB of disk for the model.

```bash
hf download Buddhsen/yappy-0.1-beta --include "coreml/*" --local-dir models   # the model (468 MB)
mkdir -p exports && mv models/coreml/yappy-0.1-beta-coreml exports/
app/run.sh                    # build, sign and launch (looks for exports/yappy-0.1-beta-coreml)
app/run.sh --package          # the release .dmg (~5 MB; the app downloads the model on first run). Signed
                              # with Developer ID and notarized when that identity and YAPPY_NOTARY_PROFILE are set
app/run.sh --package --with-model   # an offline .dmg with the model inside
swift test --package-path app
```

The app loads the first model bundle it finds: the one picked in Settings, `YAPPY_MODEL_PATH`, the
copy inside the app, `~/Library/Application Support/Yappy/Models/`, then `exports/` in this repo, each
under the name `yappy-0.1-beta-coreml`.

### Privacy

- No analytics or accounts. Yappy downloads its speech model once, from models.heyyappy.com, when you
  ask; every file is checked against a SHA-256 pinned in the app (`ModelRelease+Current.swift`). After
  that it works offline. Once a day it fetches heyyappy.com/version.json to tell you about a new
  version (`UpdateCheck.swift`, off in Settings); it never installs anything itself. "Yappy, search …"
  opens your browser; if you choose results in the notch, it sends only the search to
  search.heyyappy.com (`search/`), which asks TinyFish and keeps results for a day under a hash of
  the query. The model, your vocabulary, history, optional audio clips and corrections all live in
  `~/Library/Application Support/Yappy/`, and each can be cleared in Settings › Privacy.
- Accessibility is used to read focus (which app, where the cursor is) and to type. Microphone
  access is used only while you hold the key or are in hands-free mode.
- Apple's on-device model (`LocalModel.swift`) runs on your Mac. It only sees a "Yappy, …" request,
  the dictation a spoken fix applies to, and, if you allow it, the window title and selected text.
- [heyyappy.com/privacy](https://heyyappy.com/privacy) walks through every step from key to cursor.

## The model: yappy-0.1-beta

| | |
|---|---|
| Base | [`nvidia/parakeet-tdt-0.6b-v3`](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0) |
| Training data | 246 h of commercially licensed speech: accented English (NPTEL, Earnings-22, Svarah, Nigerian English, speechocean762, Myanmar English, Mexico learners, VoxPopuli), AMI meetings, LibriSpeech-PC replay, and Kokoro-82M command clips |
| Format | CoreML: 4-bit palettes on the encoder's feed-forward layers, int8 elsewhere; Neural Engine |
| Licence | CC BY-SA 4.0 (weights), MIT (code) |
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
| `src/yappy/trainset/` | pipeline stage 1, the training set: source builders (`sources`, `extras`), command clips, repunctuation, the mix and its licence / leak checks, and `curate` (staging, packing, R2) |
| `train/` | stages 2 and 3: GPU setup, the NeMo fine-tune (`phase2.sh`), CoreML export and compression |
| `src/yappy/bench.py`, `evalsets/` | stage 4: `yappy-bench`, the accent bake-off and the `--public` benchmarks |
| `results/` | benchmark and training reports (`yappy-0.1-beta-*` for the release; the rest are earlier lab runs) |
| `tests/`, `app/Tests/` | Python and Swift tests |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: keep it private and small, add tests, and only
train released models only on data that allows commercial use (CC0, CC BY, CC BY-SA, Apache-2.0; never NC).

## Licence and acknowledgements

- **Code:** [MIT](LICENSE).
- **Model weights:** CC BY-SA 4.0. `yappy-0.1-beta` is derived from NVIDIA Parakeet TDT 0.6B v3
  (© NVIDIA, CC BY 4.0).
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
