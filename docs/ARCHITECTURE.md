# Yappy architecture

Yappy is private dictation for non-native English speakers on macOS, with voice
commands built in. Everything runs on the Mac. The app downloads the speech model on first use and Gemma only on request. The daily version check and searches in the notch are optional.

The repository has two planes:

- **Product (`app/`):** the native Swift 6 menu bar app, which ships.
- **Lab (`src/yappy/`, `train/`):** Python for data, benchmarks, training and export of the speech model
  `yappy-0.1-beta`. It never ships.

Only models cross from the lab to the app: the speech model, a CoreML bundle (`yappy-0.1-beta-coreml`) plus its
`decoding.json` profile, and the small decision model (`exports/decide`). The model's release terms are in [MODEL_CARD.md](MODEL_CARD.md).

## 1. Resource and latency limits (non-negotiable)

| | limit | notes |
|---|---|---|
| Idle RAM (menu-bar daemon) | < 350 MB | VAD + ASR weights only; LLM unloaded |
| Active dictation peak RAM | < 700 MB | no swap, no GPU contention |
| "Yappy ..." query peak RAM | < 1.8 GB | small LLM loaded on demand, evicted after 3–5 min idle |
| Yappy Dive | one look ≈ 1 s | Gemma's 3.3 GB file is loaded only for Dive, and dropped 2 minutes after it ends |
| Action command latency (p99) | < 50 ms | "press enter", "scratch that", "new line" |
| Dictation commit latency (p99) | < 250 ms | hotkey release → text at the cursor |
| Local Q&A time to first token (p99) | < 250 ms | "Yappy search this", "Yappy answer" |
| Network calls | model downloads, version check, searches | Gemma is optional |

## 2. Base models

**Speech to text: `parakeet-tdt-0.6b-v3`, fine-tuned as `yappy-0.1-beta`.** The app ships the fine-tune
(`docs/MODEL_CARD.md`), exported to CoreML with 4-bit palettes on the encoder's middle feed-forward layers
and int8 elsewhere. The base model was chosen in the bake-offs below (bakeoff_v1 → v2, `results/`),
which compared encodings of the base checkpoint:

| EdAcc, held-out speakers | accented avg WER | model memory (est.) | ~15 s p99 |
|---|---|---|---|
| Parakeet v3, MLX bf16 (reference) | 12.7% | 2609 MB | 1930 ms |
| Parakeet v3, CoreML int8 encoder | 13.0% | 698 MB | 132 ms |
| Parakeet v3, CoreML 6-bit encoder | 13.7% | 575 MB | 159 ms |
| Parakeet v3, CoreML int4 encoder | 22.7% | 375 MB | 138 ms |
| whisper-base / Moonshine medium / small | 25.3% / 25.7% / 27.9% | — | — |

- **Runtime:** the encoder (`Encoder_v2`) runs on the Neural Engine; the preprocessor, LSTM decoder and
  joint run on the CPU. TDT greedy decoding, ported to Swift for the app.
- **Export:** `train/export_coreml.sh` (pinned mobius converter, int8 encoder) builds the bundle from a
  `.nemo`; on the base checkpoint it matches FluidAudio's build within 0.1 pt WER
  (`results/export_check_base`). `train/compact_encoder.py` then adds the 4-bit palettes
  (`results/compact_v1`: 603 → 447 MB on disk, 722 → 406 MB memory, +0.2 pt EdAcc WER).
- **Rejected:** uniform int4 on every layer (accuracy collapses).
- **Measurement notes.**
  - "Model memory" counts the memory the Neural Engine wires for its weights, which is not charged to the
    process.
  - The Python runtime (~264 MB) is excluded, because a Swift app doesn't carry it.
  - Latency is for offline whole-clip decoding with a Python decoder loop. A Swift loop and streaming
    commits are faster still.
- **Decoding** (`yappy/boosting.py`), always on in the app:
  - **Language guard.** The model is multilingual and sometimes switches language on heavy accents;
    non-ASCII output is penalized, except the letters of languages the user adds in Settings. The app offers
    the 13 languages yappy-0.1-beta gets under 15% of words wrong on FLEURS (`results/languages/report.md`).
  - **Phrase boosting.** Applies inside the joint's top-64 candidates only: command phrases +3, and "Yappy"
    +15 for the base model. A fine-tuned bundle's `decoding.json` sets the wake boost to 0: it knows
    "Yappy" on its own, and the boost then only adds phantom "yappy" insertions.
  - **The wake word is anchored.** "Yappy" is boosted only as the first word of an utterance (bakeoff_v3).
    Unanchored, it cost +1.0 pt WER and put a phantom "yappy" into 6 of 1038 dictation clips.
  - **Effect on the base model** (CoreML int8, bakeoff_v3).
    - "Yappy …" commands on the synthetic set: 42.9% → 59.7%.
    - False triggers: 0%.
    - Dictation WER: 13.0% → 13.1%, with 0 phantom "yappy".
  - **What's left is acoustic.** The remaining "Yappy …" failures are garbled command words on
    non-native TTS voices (e.g. "translate se penis"). The fine-tune targets those.
  - **MLX.** Phrase boosting is not available on MLX: parakeet-mlx's beam decoder boosts the whole
    vocabulary and floods the output with "yappy".
- **Retired:**
  - Moonshine streaming: 2× worse accented WER (results/bakeoff_v1).
  - whisper-base: legacy baseline.
  - Whisper `*.en`: 30 s padding, native-accent bias.
  - large-v3-turbo: banned on this machine.

**Pauses:** no VAD model. `PauseDetector` reads silence from the audio's energy around each word
boundary, against a threshold that adapts to the recording's loudness.

**Assistant, fixes and rewrites:** Apple's on-device model through FoundationModels (macOS 26+, with
Apple Intelligence on), with typed `@Generable` outputs. It never runs on plain dictation or
fast-path commands. Every feature that uses it has a path without it.

**What a request is about:** a 34 MB fine-tune of bge-small-en-v1.5 on the Neural Engine (`DecisionModel`). It reads the
request and every control's name separately, so an app's controls are read while the user is still talking.

**Yappy Dive:** Gemma 4 E2B, Google's 4-bit QAT build, through llama.cpp on the GPU (`Gemma`).

Not built: context search over your files.

## 3. The app (`app/`, shipped)

A SwiftPM executable for macOS 15+ in Swift 6 language mode, SwiftUI + AppKit. The one dependency is
llama.cpp's prebuilt framework, for Yappy Dive.

```
hotkey (NSEvent)    ─▶ AudioCapture (AVAudioEngine → 16 kHz ring) ─▶ ParakeetCoreML (Neural Engine encoder,
                                                                     TDT greedy + PhraseBooster in Swift)
        │                                                                   │
        └─ FocusContext (AX: app, window, caret) ◀────────── CommandRouter (trailing commands, "Yappy …",
                                                                     custom commands)
                                                                            │
          TextInjector (clipboard-preserving ⌘V, key events) ◀──────────────┘
```

- **`App/`**
  - `DictationController` runs press → listen → transcribe → act and moves `AppState` through its
    phases (idle, listening, transcribing, acting, answering, diving, error).
  - `PreferencesStore` and `StatsStore` are `@Observable` and persisted as JSON. Preference edits apply
    live; vocabulary changes reweight the booster without reloading the model.
  - `DiveController` runs Yappy Dive (below).
  - `DeveloperTools` are Terminal commands for testing, only in copies built with `YAPPY_TOOLS=1`.
  - `HistoryController` handles copy, replay, fix and delete on history rows.
- **`Engine/`**
  - `ModelBundle` finds the bundle: Settings, `YAPPY_MODEL_PATH`, inside the app, Application Support,
    then `exports/`, each under the name `yappy-0.1-beta-coreml`.
  - `ParakeetCoreML` and `PhraseBooster` are Swift ports of the lab's decoder and booster. They are
    checked against Python fixtures (`tools/swift_fixtures.py`).
  - `CommandRouter` and `Phonetics` mirror `src/yappy/commands.py`.
  - `IntentLayer` reads what was said in context, after the router (app only, no Python twin):
    - spoken punctuation and emoji;
    - dropping words the speaker took back ("Tuesday, sorry, Thursday");
    - turning "press enter" into the app's send key in chat and mail;
    - `FollowUp`, which tells a spoken change to the last dictation from new text. Its cases are in
      `Tests/YappyTests/Fixtures/intent.json` and `FollowUpTests`.
  - `LocalModel` wraps Apple's on-device model (FoundationModels, macOS 26+):
    - which words a fix like "make that Thursday" changes, checked against what was typed and said;
    - rewrites and streamed answers;
    - `plan`: whether "Yappy, …" asks for one of the Mac actions, as a typed choice.
  - `MacAction` checks a plan against the request before it runs: an app or site has to be one
    the user named, and an app has to be installed. The actions open apps, sites and the last
    download, control media, arrange the front window, set a timer and start an email. Nothing is
    sent, deleted or bought. Cases are in `MacActionTests`; the planner's, with `YAPPY_LOCAL_MODEL=1`.
    Installed apps' names are boosted in decoding only after the wake word (`PhraseBooster`), and
    matched by spelling, then by sound. On synthetic accents ("Yappy, open <app>", 8 voices × 30
    apps, `AppNameTests`) the right app went from 222 to 234 of 240.
  - `WebSearch`: "Yappy, search …" asks `search.heyyappy.com` (the Worker in `search/`) for five
    results when the user picks Settings › General › Search results › Notch; the on-device model
    answers from them in the notch, with the sources. By default, or if the server is busy or down,
    the search opens in the browser.

    Everything that uses it has a path without it.
  - `ScreenFinder`: "Yappy, where's dark mode?". `DecisionModel` ranks the controls of the app in front, and Apple's
    model picks among the best when it isn't sure. `PointerRing` shows the one found.
- **`System/`**
  - `HotkeyMonitor`: hold to talk, tap for hands-free.
  - `TextInjector`: pastes, then restores the clipboard after 750 ms. A spoken fix backspaces over
    only the changed tail and pastes the rest.
  - `FocusContext`: if nothing is focused, the text stays on the clipboard instead of a ⌘V going
    nowhere. Within 30 s of a dictation into the same app, it reads that much text before the
    cursor, to check a spoken fix still applies.
  - `ClipStore`: the last 50 dictations (or all, by choice) as 16 kHz WAV, each with a note of the app, what was heard and what was typed. Optional.
  - `MacActionRunner`: runs a checked action with Launch Services, the media keys and
    Accessibility (for windows).
  - `ScreenReader` lists the controls of the app in front through Accessibility, with their names and places.
    It never reads what's typed in a field, and nothing in terminals.
  - `ScreenHand` works those controls. It asks the control itself, and clicks only where that isn't possible.
  - `UpdateCheck`: once a day, `heyyappy.com/version.json`; a newer version shows as "Update available" and links to the download. Nothing installs itself.
  - `EditLearner`: reads the field once, 5 s after a paste. A 1–3 word fix that sounds like what was
    heard joins the vocabulary, and the pair is appended to `corrections.jsonl`.
- **`UI/`**:
  - the notch island (`NotchIsland`): listening, live words, badges with undo, and answers; it grows down to fit what it shows;
  - the floating pill, for screens without a notch;
  - the menu bar popover;
  - the main window (Home, Insights, Vocabulary, Commands);
  - Settings and onboarding.

Data on disk: `~/Library/Application Support/Yappy/`
- `preferences.json`
- `stats.json` (counts only)
- `clips/`
- `corrections.jsonl`
- `Models/`

Every item can be viewed and cleared from Settings › Privacy.

### Yappy Dive (experimental)

Dive is off by default, including for existing preferences files. The decision model ships in the app. The Privacy pane uses the same resumable, SHA-256-checked downloader as speech for a pinned Gemma GGUF from Hugging Face. It requires both the experimental switch and
window sharing in Settings › Privacy. The controller ends the session when either switch is turned off.

`DiveController` reads the screen again after each action. Both spoken shortcuts and model key actions ask for
confirmation. Each prompt accepts only “yes” or “yes please” begun during that prompt. Esc and spoken stop
end the session even during confirmation. The assistant's own synthetic Esc is tagged to avoid a time-based
exception that would also ignore a real key press.

```
UtteranceDetector ─▶ ParakeetCoreML ─▶ request ─┐
                                                ▼
ScreenReader ─▶ DiveView (the screen as text) ─▶ DiveMind (Gemma) ─▶ one action ─▶ ScreenHand, TextInjector,
      ▲                                                                            MacActionRunner
      └──────────────────────────── until "done" ──────────────────────────────────────────┘
```

- `DiveView` describes the screen area by area and row by row, calling everything that can be used by its name. It
  uses layout, control names and selection state. A named but unselected row outside the text being dictated
  can block a write and prompt the model to reconsider the destination. This check never selects a row itself.
- `DiveMind` holds the instructions and the list of actions. Gemma writes the goal, what the screen shows of it, and
  the action, in a form a grammar keeps to. After each action it's told what changed on the screen. When it names
  something that isn't there, nothing else is pressed instead: it's told so, and looks again.
- `DiveExamples` are worked examples on made-up screens. Without them Gemma doesn't stop when it's done.
- `DiveWords` are the few fixed words: stop, yes, no, what's risky and what's private. Risky controls are asked about
  first, and nothing is typed into password or card fields.
- `Keypad` turns a sum into the buttons of the calculator on screen.
- `DiveOverlay` draws its cursor and the marks it leaves.

The planner can propose a span of the current utterance for typing or searching. Swift copies the spoken
text with its original case. Calculator expressions have a separate path limited to available keypad buttons.
Swift checks the front app, window and focused Accessibility element again after approval. It uses the
field's own value setter for replacements and clearing. When editing a form with multiple inputs, Swift
drops an attached Return and tells the planner which field was verified. For the rest of that request the
planner can only fill named fields. Submission needs a new request. A combined type-and-Return step
in a single input requires exact readback of the entire field before submission. A changed screen alone cannot prove delivery.

Ordinary dictation runs separately. A message with a trailing send action needs an initially empty field
and exact readback in that same field. In editors without reliable Accessibility support, check the draft
and send manually. Follow-up corrections require the same field and exact text before the caret. An
unverifiable correction can be copied from the notch without deleting anything.

#### Checking simulated plans

The earlier simulator counted some wrong destinations and unwanted sends as successes. Its aggregate
score cannot establish that Dive is ready to ship. To run the current planner against four simulated
screens, use the local models in `exports/decide` and `data/models/gemma-4-e2b.gguf`. The Swift test
writes predictions without touching real apps. The Python command returns a failing exit code if any
reviewed plan fails. Run only the second command to check an existing JSONL trace.

```sh
mkdir -p .context/tmp
YAPPY_DIVE_REPLAY_OUT="$PWD/.context/tmp/dive.jsonl" swift test --disable-keychain --package-path app --filter DiveReplayTests
python -m yappy.dive_eval tests/fixtures/dive_plans.json .context/tmp/dive.jsonl
```

The simulation advances only along reviewed action sequences and stops at the first unexpected executable action.
It scores the action after Swift validation, including any skipped Return or retry for an unavailable target.
Each record supplies `id`, `said`, `end` and `log`. Log entries are action strings or pairs of action and
screen description, ending with the stop action. The check compares the entire ordered sequence to a
reviewed plan and requires an explicit successful stop. It ignores the old success flag, model commentary
and unreviewed IDs. Missing or duplicate cases fail. The four fixtures cover a repository search, an
unsent draft, a direct message and a channel post. They test plan selection only. Verify actual effects
separately in disposable apps before expanding access.

Not built yet:
- streaming commits
- the personal adapter

## 4. Lab: `yappy-0.1-beta` (data, training, export, benchmarks)

Target groups: Nigerian, Spanish, Arabic, Eastern European, plus native US/UK and conversational
speech as references.

- **Licences decide what trains a release.**
  - `sources.LICENSES` records the licence of every source.
  - `python -m yappy.trainset mix --commercial-only` keeps only CC0 1.0 / CC BY 3.0 / CC BY 4.0 /
    CC BY-SA 4.0 speech and Apache-2.0 synthetic speech, in train, dev and eval alike. It refuses
    AfriSpeech-200, L2-ARCTIC, the Speech Accent Archive and the macOS-TTS command clips, and keeps the
    Kokoro-82M command clips. ShareAlike data makes the weights CC BY-SA 4.0.
  - Each source's licence and refused row count go into `mix_report.json`.
- **The pipeline** (runbook in `train/README.md`): curate on Colab (`yappy.trainset.curate`, staging
  and the curated set in a Cloudflare R2 bucket), train on a GPU box (`train/phase2.sh`), export and
  benchmark on the Mac.
- **Training mix for `yappy-0.1-beta`** (246 h; sources and hours in `docs/MODEL_CARD.md`):
  - Accented English from `yappy.trainset.extras` (NPTEL, Earnings-22, Svarah, Nigerian English,
    speechocean762, Myanmar English, Mexico learners) and VoxPopuli `en_accented` (CC0). Common Voice
    (CC0) is supported but was not fetched for this release.
  - AMI Meetings, `ihm` close-talk headsets (CC BY 4.0), capped at 15 h (the base model has seen it).
    Fillers are removed from the targets.
  - Casing and punctuation are projected from the base model onto raw transcripts
    (`python -m yappy.trainset.repunct`).
  - 18% clean punctuated replay: LibriSpeech-PC (CC BY 4.0).
- **Splits:**
  - Speaker-disjoint, with no shared 4+ word sentences; the mix builder enforces both.
  - Dev sets: `dev.jsonl` (picks the best checkpoint) plus `dev_<group>.jsonl` for each group,
    including `dev_conversational.jsonl` (AMI dev meetings).
  - Held out: `eval_<group>.jsonl` and `eval_ami.jsonl` (AMI test meetings).
- **Evaluation only: EdAcc.** No training on any EdAcc speaker; the manifest writers refuse EdAcc rows.
- **Fine-tune** (`train/finetune_parakeet.py --preset yappy-0.1-beta`):
  - NeMo, native TDT loss, bf16.
  - AdamW at lr 2.5e-5, 5% warm-up, cosine decay.
  - Frozen BatchNorm.
  - Every validation logs per-group WER, including conversational native and commands.
  - Top-3 and top-5 checkpoint averages are tried; one is exported only if it beats the single best
    checkpoint.
- **Export:**
  - `train/export_coreml.sh` (pinned converter) produces the int8 bundle.
  - `train/compact_encoder.py` adds 4-bit k-means palettes on the middle 20 layers' feed-forward
    weights (`results/compact_v1`: 603 → 447 MB on disk, 722 → 406 MB memory, +0.2 pt EdAcc WER).
  - `train/export_mlx.py` exports MLX as the accuracy reference.
- **Benchmarks:**
  - `yappy-bench`: the accent bake-off (EdAcc groups, short clips, commands, latency, memory).
  - `yappy-bench --public`: EdAcc, LibriSpeech test-clean and test-other, AMI test, FLEURS en_us,
    the Command Suite, bundle size, memory and latency, written to `results/<run>/public_report.md`.
  - Always one model per subprocess.

Earlier lab fine-tunes (`results/tier1_v1`) also used AfriSpeech-200, L2-ARCTIC and macOS-voice
command clips. They stay lab-only and are not released.

Metrics:
- accented WER per group
- conversational and native WER
- short-clip (1–4 word) and command accuracy, with 0% false triggers
- p99 latency on ~1/5/15 s clips
- in the app, how often users fix dictated text (counted locally only)

## 5. Rules for working on this machine (16 GB M4)

- Never keep two models loaded at once. `yappy-bench` runs each model in its own
  subprocess, one at a time.
- No model over ~1B parameters locally (`asr.BANNED`), except Gemma for Yappy Dive, which runs alone; no 4B+ LLMs.
- Don't load a model in the foreground while a background ML job is running.
- No speech model training here; the small decision model is the exception. The CoreML export (`train/export_coreml.sh`, ~6 GB while tracing) runs alone.
