# Contributing to Yappy

Thanks for helping. Yappy has two halves, and most changes touch only one:

- **`app/`**: the macOS app (Swift 6, SwiftUI + AppKit, and llama.cpp for Yappy Dive).
- **the lab** (`src/yappy/`, `train/`, `tests/`): Python for data, benchmarks, training and export.
  Python never ships in the app.

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the pieces fit.

## Setup

```bash
# App (macOS 15+, Apple Silicon, Xcode 16+ command line tools)
app/run.sh                 # build, sign, launch
swift test --package-path app

# Lab (Python 3.12, uv)
uv sync
uv run pytest -q
```

The app needs a CoreML model bundle in `exports/` (see [train/README.md](train/README.md)) or a path in
Settings › Local Context. Without one, it starts and tells you the model is missing.

## Ground rules

- **Privacy first.** After the model is in place, Yappy talks to the network only for the daily
  version check (can be turned off) and searches in the notch (opt-in). Don't add analytics, crash
  reporting or any other traffic. Anything the app stores stays in
  `~/Library/Application Support/Yappy/`, and the user can see and clear it.
- **Small footprint.** Dictation must stay under ~700 MB of memory and ~250 ms p99 from key release to
  text. Say what a change costs in memory or latency if it could cost either.
- **No new dependencies** in the app: llama.cpp is the only one. In the lab, add one only when it is used, and remove it when it
  isn't.
- **Data licences matter.** Anything that trains a released model must allow commercial use: CC0 1.0,
  CC BY, CC BY-SA 4.0 (which makes the weights CC BY-SA too) or Apache-2.0; never NC, and never data
  whose terms ask the owner's permission for commercial use until that permission is given.
  `python -m yappy.trainset mix --commercial-only` enforces this. Evaluation-only data may use other
  licences, but must never reach a training manifest. EdAcc is evaluation-only, and the builders
  refuse it.
- **One heavy job at a time** on a 16 GB Mac: `yappy-bench` loads one model per subprocess, and the
  CoreML export (~6 GB) runs alone. Training happens on a GPU box, never on the Mac.
- **Models over rules.** Don't teach Yappy Dive an app or a phrase with a special case. Only stopping, yes
  and no, key presses and what counts as risky are fixed words (`DiveWords`).
- **Keep personal data out**: no home-directory paths, usernames, emails, tokens or recordings of real
  people in commits, fixtures or logs. Snapshots of real apps' screens (`--dump-screen`) count too.

## Making a change

1. Branch from `main`.
2. Add or update tests: `swift test --package-path app` and `uv run pytest -q` must pass.
3. For UI changes, include a before/after screenshot in light and dark mode.
4. For model or decoding changes, include the `yappy-bench` table you measured (and the command).
5. Keep commits focused, with messages that say what changed and why.

## Reporting issues

Include your macOS version, Mac model, what you said (or a description of it), what Yappy typed and
what you expected. Please don't attach recordings of other people.

By contributing, you agree that your contributions are licensed under the GNU GPL, version 3 (code) and,
for model weights, CC BY-SA 4.0.
