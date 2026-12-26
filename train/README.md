# Model pipeline runbook (yappy-0.1-beta)

Base: `nvidia/parakeet-tdt-0.6b-v3` (CC BY 4.0). Goal: lower accented WER without losing clean-English
or conversational accuracy, and recognise the app's voice commands.

The pipeline has four stages, each on the machine that suits it:

| stage | where | what | code |
|---|---|---|---|
| 1. curate | Colab (CPU + a T4/L4) | build every source, repunctuate, render command clips, mix, check, pack | `src/yappy/trainset/`, `train/curate_colab.ipynb` |
| 2. train | a GPU box (A100 / B300) | pull the curated set, check, smoke run, fine-tune | `train/setup_gpu.sh`, `train/phase2.sh`, `train/finetune_parakeet.py` |
| 3. export | the Mac | NeMo → CoreML, 4-bit palettes on the encoder's FFN layers | `train/export_coreml.sh`, `train/compact_encoder.py` |
| 4. benchmark | the Mac | public benchmarks, the accent bake-off, the command suite | `uv run yappy-bench` (`src/yappy/bench.py`) |

Data moves between them through a Cloudflare R2 bucket (rclone): `staging/` while curating, `curated/`
at the end. **Nothing trains on the Mac**, and the release trains only on data whose licence allows
commercial use (see [docs/MODEL_CARD.md](../docs/MODEL_CARD.md)).

## 1. Curate (Colab)

Open [`train/curate_colab.ipynb`](curate_colab.ipynb), add the secrets it lists (`RCLONE_CONF` for the
R2 bucket, `MDC_API_KEY`, optionally `HF_TOKEN`) and run it. Each step builds one source on local disk
and moves it into `staging/` as ~1 GB tar shards plus manifests, so a disconnect resumes from what is
staged. The same steps run anywhere with:

```bash
python -m yappy.trainset.curate run --config curate.json --parallel \
    commands librispeech ami voxpopuli voxpopuli_en commonvoice extras
python -m yappy.trainset.curate run --config curate.json mix final
```

(`curate.json` overrides `DEFAULT_CONFIG` in `curate.py`; `"staging": "rclone:r2:<bucket>/staging"`.)
`final` packs only when every source is staged; list a source you choose to go without in
`"allow_missing"` (the release went without `commonvoice` and `voxpopuli_en`).

- **Sources:** `sources.py` (LibriSpeech-PC, AMI, VoxPopuli, Common Voice, and the lab-only sets) and
  `extras.py` (more non-native English: NPTEL, Svarah, Earnings-22, Nigerian English, speechocean762,
  Myanmar English, MDC learner corpora). Hour budgets per region and per speaker are applied before
  any audio is fetched. Learner corpora whose terms ask the owner's permission for commercial use are
  skipped unless the config lists them under `permitted`.
- **Repunctuation:** `python -m yappy.trainset.repunct` projects the base model's casing and
  punctuation onto raw transcripts (AMI, VoxPopuli, NPTEL, …), before the command clips copy them.
- **Command clips:** `command_clips.py` renders Kokoro-82M clips (37 voices reading English) and
  splices commands after real accented speech.
- **Mix:** `mix.py` with `--commercial-only --balanced 40`: 40 h per target accent with repeats capped
  at 2×, native replay 18%, commands 6%, and caps on data the base model has seen
  (`source_hours`: AMI 15 h, VoxPopuli English 30 h). `check-report` then fails on a non-commercial
  row, any EdAcc row, a speaker or 4+ word sentence shared between training and held-out data, or a
  missing dev set. `mix_report.json` records licences, refused rows, and speakers and hours per source
  and accent label.
- **Final pack:** copies only the audio the manifests use from `staging/` into `curated/` and deletes
  staging as it goes; it resumes if cut off.

Splits are speaker-disjoint (hash-assigned), with `dev.jsonl` plus `dev_<group>.jsonl` per target
group, and held-out `eval_<group>.jsonl` (speakers never seen in training or dev).

## 2. Train (GPU box)

```bash
git clone https://github.com/buddhsen-tripathi/yappy && cd yappy
VENV=.venv TTS=0 bash train/setup_gpu.sh                    # NeMo stack + rclone, then an environment check
# put the R2 remote in ~/.config/rclone/rclone.conf, then:
CURATED=r2:yappy-data/yappy/curated bash train/phase2.sh    # pull, check, smoke, train
python train/curves.py runs/yappy-0.1-beta                  # any time during training
```

`phase2.sh` stages: **pull** (copy and verify the curated set, unpack, check every audio file is on
disk), **check** (`mix_report.json` must pass), **smoke** (60 trainer steps on 2k clips: validates,
checkpoints, transcribes and reloads), **train** (`--preset yappy-0.1-beta`). `STAGES="smoke train"`
re-runs just those. Delete the rclone config from the box when you're done.

Training settings (`--preset yappy-0.1-beta`; any flag on the command line wins):
- 2,400 s of audio per batch (B300), bf16-mixed, 3 epochs;
- AdamW at **lr 2.5e-5**, 5% warm-up, cosine decay to 1e-6;
- BatchNorm frozen, SpecAugment from the base config;
- validation every ~200 steps on `dev.jsonl` and every `dev_<group>.jsonl`, keeping the top 5 by `val_wer`;
- at the end the best checkpoint is re-validated, the top-3 and top-5 averages are validated, and the
  best of the three is exported as `yappy-0.1-beta_best.nemo` (`best.json` records the choice).

**Reading the run.** `val_history.json` is rewritten after every validation; `train/curves.py` prints
every dev group with its change from the base model and exits 1 if `conversational` or `native` got
more than 0.3 pt worse. The accented groups and `commands` should drop. The release run is in
`results/yappy-0.1-beta-train/report.md`.

Knobs: `--lr`, `--epochs` or `--max-steps`, `--batch-duration`, `--freeze-encoder-layers N` (if replay
WER drifts), `--loader classic` (if lhotse misbehaves).

## 3. Export (Mac)

```bash
N=runs/yappy-0.1-beta/yappy-0.1-beta_best.nemo
train/export_coreml.sh $N exports/yappy-0.1-beta-int8               # HEAVY (~6 GB RAM): run alone
PY=~/.cache/yappy/mobius-venv311/bin/python                         # the converter's env, made by export_coreml.sh
$PY train/compact_encoder.py trace    $N /tmp/yappy-compact          # each step alone
$PY train/compact_encoder.py compress /tmp/yappy-compact --bucket main
$PY train/compact_encoder.py compress /tmp/yappy-compact --bucket short
$PY train/compact_encoder.py bundle   /tmp/yappy-compact exports/yappy-0.1-beta-int8 exports/yappy-0.1-beta-coreml
```

`exports/yappy-0.1-beta-coreml` is the bundle the app loads (`app/run.sh` points at it).
`train/export_mlx.py` writes an MLX copy for the Python lab.

## 4. Benchmark (Mac)

```bash
uv run yappy-bench --public --run yappy-0.1-beta-public \
    --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3-coreml
uv run yappy-bench --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3-coreml \
    --boost-wer --eval-manifest data/trainset/eval_*.jsonl             # EdAcc groups, short clips, commands
```

Paste `results/yappy-0.1-beta-public/public_report.md` into the README and the model card. A release
counts as a win when accented WER drops on EdAcc and the held-out eval sets, native and conversational
WER (LibriSpeech, AMI, EdAcc native) get no worse, command accuracy rises with false triggers at 0, and
phantom "yappy" insertions in dictation don't increase.

## Lab-only sources

`sources.py` also builds AfriSpeech-200 (CC BY-NC-SA 4.0), L2-ARCTIC (CC BY-NC 4.0) and the Speech
Accent Archive (CC BY-NC-SA 2.0, eval only), and `command_clips.py` can render clips with macOS voices
(Apple licence: personal, non-commercial). They are for lab comparisons: `mix --commercial-only`
refuses every row from them, and a model trained on them can't be released.

## Decision model

The small model behind "Yappy, where's …", which also helps Yappy Dive find controls on busy screens. It's a fine-tune of
`BAAI/bge-small-en-v1.5` (MIT), small enough to train on the Mac.

```bash
uv run python train/decide.py --data data/decisions data/decisions-v2 --out runs/decide      # keeps the best epoch
uv run python train/export_decide.py --checkpoint runs/decide/best.pt --out exports/decide   # CoreML, compiled
app/run.sh                                                                                   # puts it in the app
YAPPY_DECIDE=$PWD/exports/decide swift test --package-path app --filter DecisionModelTests
```

It was trained on synthetic data, which isn't published. Each folder given to `--data` holds two files, one JSON object a line:

* `screens.jsonl`: `screen_id`, and `items`, each with an `id`, a `name` and the `path` of menus or groups above it.
* `examples.jsonl`:
  * `screen_id`, `split` (`train` or `val`; others are left out), `text`, and `heard`, the same with speech recognition's mistakes, or null;
  * `route`: `show`, `do`, `text`, `answer`, `cancel` or `action`; `action` names one of `ACTIONS` in `decide.py`;
  * `target` and `when`: the words that say them, or null; `lookup`: set when an answer needs the web;
  * for `show` and `do`, `steps`: `said`, `want` (the ids of the right controls, empty when there is none), `op` (one of
    `OPS`, or null), `value`, and `later` when its control isn't on this screen yet. A single `want` does for one step.

Keep whole apps out of `train` for `val`: the score is for apps the model hasn't seen.

## Understanding model (in progress)

A ~30M-parameter text encoder that labels each word (keep or delete, punctuation, capital) and
routes the utterance (dictate, command, ask, search, rewrite, correct). It reads the transcript, not audio.

* `src/yappy/intent/schema.py`: the example format; `seed.py` builds `intent_eval.jsonl` from the app's fixtures.
* `src/yappy/intent/eval.py`: scores predictions. The rules' predictions come from
  `YAPPY_REPLAY_OUT=/tmp/replay.jsonl swift test --filter IntentReplay`.
* `train/export_intent.py`: CoreML at fixed lengths, with parity and timing. Runs on the Mac.

Smoke test, random heads, M-series Neural Engine, FP16:

| encoder | params | size | L=64 p95 | L=128 p95 | tokens for the sample |
|---|---|---|---|---|---|
| `jhu-clsp/ettin-encoder-32m` | 31.9M | 64 MB | 0.71 ms | 0.84 ms | 21 |
| `dbmdz/bert-small-historic-multilingual-cased` | 29.5M | 58 MB | 0.56 ms | 0.79 ms | 29 |
