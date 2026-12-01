# Tier-1 fine-tune runbook

Base: `nvidia/parakeet-tdt-0.6b-v3`. Goal: lower accented WER (Nigerian, Spanish, Arabic, Eastern
European) and put "Yappy" + the command phrases into the model, without losing clean-English accuracy.

**Nothing here trains on the Mac.** The Mac builds the synthetic command clips (`say`), exports CoreML
and re-runs the bake-off. Everything else runs on the GPU box.

## 0. Access you need

| source | how | used for |
|---|---|---|
| AfriSpeech-200 | accept terms at huggingface.co/datasets/intronhealth/afrispeech-200, `hf auth login` | Nigerian train / dev / **eval** |
| Common Voice English | download from the Mozilla Data Collective (no longer on HF), unpack | accented + native train, accented eval |
| L2-ARCTIC | full corpus on Kaggle now: `kaggle datasets download omzack/l2arctic-speech-corpus --unzip` (or TAMU) | Arabic / Spanish train, Arabic eval (1 speaker) |
| VoxPopuli en_accented | public (HF) | Spanish / E. European eval only |
| LibriSpeech + LibriSpeech-PC | public (openslr 12 + 145) | punctuated clean replay |
| Speech Accent Archive | Kaggle `rtatman/speech-accent-archive` | Arabic / Nigerian eval only |
| EdAcc | — | **never**: bake-off eval only. The builders refuse it. |

Every source is optional: `mix` builds from what exists and lists what's missing and which groups are thin
in `mix_report.json` (`--strict` makes an empty target group an error).

**Arabic is the starved group.**
- **Training data:** L2-ARCTIC's 4 Arabic speakers (~4 h of read prompts) are the only real
  Arabic-accented English we can use right now.
- **What doesn't help:**
  - GLOBE (395 h, Common Voice based) has 0 Arabic-labelled speakers.
  - The KoelLabs HF mirror holds only ~220 min across all 24 L2-ARCTIC speakers.
  - Speech Accent Archive is one paragraph per speaker, so it's eval-only.
- **So:** only YBAA is held out. Arabic eval breadth comes from the Speech Accent Archive and EdAcc.
- **Real fix:** collect Arabic-speaker recordings. A Common Voice MDC download with Arabic accent
  labels may add a little.

**Licences.** L2-ARCTIC, AfriSpeech-200 (CC BY-NC-SA) and Speech Accent Archive are non-commercial.
Check this before shipping a model trained on them; Common Voice, VoxPopuli and LibriSpeech are
commercial-friendly.

## 1. Data (GPU box, ~150 GB disk)

```bash
pip install -r train/requirements.txt && pip install -e . --no-deps
R=data/tier1
python -m yappy.tier1 afrispeech     --root $R --workers 32
python -m yappy.tier1 commonvoice    --root $R --cv-dir /data/cv-corpus-en --workers 32
python -m yappy.tier1 l2arctic       --root $R --l2-dir /data/l2arctic --workers 32
python -m yappy.tier1 voxpopuli      --root $R
python -m yappy.tier1 librispeech-pc --root $R
python -m yappy.tier1 saa            --root $R --saa-dir /data/speech-accent-archive
```

Commands, on the Mac (macOS voices, ~20 min CPU). For the spliced clips, copy the accented train
manifests and their audio back first, or skip `--splice-from` for TTS-only:

```bash
uv run python -m yappy.tier1 commands --root data/tier1 --n-tts 2500 \
    --splice-from data/tier1/afrispeech_train.jsonl data/tier1/l2arctic_train.jsonl data/tier1/commonvoice_train.jsonl
rsync -a data/tier1/audio/commands data/tier1/commands_train.jsonl gpu:~/yappy/data/tier1/
```

Then the mix (fails on any EdAcc row, speaker overlap or shared sentence):

```bash
python -m yappy.tier1 mix --root $R            # defaults: NG 120 h, ES 60, AR 40, EE 60, other L2 15, replay 18%
cat $R/mix_report.json
```

Splits:
- **Speakers.** Hash-assigned and disjoint across train, dev and eval. AfriSpeech keeps its official
  splits, with any overlap removed.
- **L2-ARCTIC.** Also prompt-disjoint, because every speaker reads the same sentences. Held out:
  YBAA (Arabic) and NJS (Spanish); change with `--eval-speakers`.
- **Dev:** `dev.jsonl` plus `dev_{nigerian,spanish,arabic,eastern_european,native,commands}.jsonl`.
  Commands dev uses TTS voices held out of training.
- **Expanded held-out eval:** `eval_{nigerian,arabic,spanish,eastern_european}.jsonl`.
  - Nigerian: AfriSpeech NG test, CV and SAA.
  - Arabic: L2-ARCTIC held-out speakers, CV and SAA.

## 2. Smoke run (Colab A100)

Open `train/colab_smoke.ipynb` in Colab (A100 runtime) and run all cells. Or, on any GPU box:

```bash
bash train/setup_gpu.sh                               # pinned NeMo 2.7.3 / lightning 2.4.0 / lhotse 1.33.0 + check_env.py
python -m yappy.tier1 smoke-data --root data/smoke    # public LibriSpeech-PC (+ commands if copied in)
python train/finetune_parakeet.py --data data/smoke --smoke
```

The smoke data needs no gated access. To run it on the real mix instead, use
`--data $R --smoke`.

This uses 2k clips and 60 steps. It validates before and after training, writes checkpoints and a
`.nemo`, transcribes 5 dev clips and reloads the `.nemo`. It should end with `smoke OK`.

Then check that the export works on the smoke `.nemo`:

```bash
python train/export_mlx.py runs/tier1_smoke/*/tier1_smoke_best.nemo /tmp/smoke-mlx
```

## 3. Full run (B300)

```bash
python train/finetune_parakeet.py --data $R --preset b300 --epochs 3 --run tier1_v1 [--wandb yappy]
```

Settings:
- bf16-mixed;
- AdamW at lr 5e-5, with 5% warm-up and cosine decay to 1e-6;
- BatchNorm frozen;
- SpecAugment kept from the base config;
- validation and checkpointing about 10 times per run, keeping the top 3 by `val_wer`;
- at the end the **best** `val_wer` checkpoint (not the last step) is reloaded, re-validated and exported
  as `tier1_v1_best.nemo`, with `best.json` recording its step and scores.

Re-running the same command resumes from the last checkpoint.

**Validation and checkpoint selection:**
- Each validation runs `dev.jsonl` plus every `dev_<group>.jsonl`.
- TensorBoard and W&B log `val_wer` (all groups; this picks the best checkpoint), the per-group
  `dev_<group>_val_wer`, and `val_wer_accented_macro` (mean of the four target accents).
- The console prints a per-group table at each validation.
- `best.json` has per-group WER for the baseline and the best checkpoint; `val_history.json` has the
  whole curve.

Knobs: `--lr`, `--epochs` or `--max-steps`, `--batch-duration` (seconds of audio per GPU batch),
`--freeze-encoder-layers N` (if replay WER drifts), and `--loader classic` (if lhotse misbehaves).

## 4. Back on the Mac

```bash
python train/export_mlx.py tier1_v1_best.nemo exports/tier1-mlx          # light, seconds
train/export_coreml.sh     tier1_v1_best.nemo exports/tier1-coreml       # HEAVY (~6 GB RAM): run alone
uv run yappy-bench --models parakeet-coreml:exports/tier1-coreml parakeet-tdt-0.6b-v3-coreml \
    --run tier1_v1 --boost-wer --eval-manifest data/tier1/eval_*.jsonl
```

What counts as a win:
- **Accented WER** goes down on the EdAcc bake-off set and on the expanded eval sets.
- **Native WER** (EdAcc native group, LibriSpeech dev-clean in `dev.jsonl`) gets no worse.
- **Commands** score better on the "Yappy …" synthetic eval with boosting off, while false triggers
  stay at 0.
- **Phantom "yappy"** count in dictation does not go up.
