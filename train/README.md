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
| L2-ARCTIC | request from TAMU (psi.engr.tamu.edu/l2-arctic-corpus) | Arabic / Spanish train, **Arabic eval** |
| VoxPopuli en_accented | public (HF) | Spanish / E. European eval only |
| LibriSpeech + LibriSpeech-PC | public (openslr 12 + 145) | punctuated clean replay |
| Speech Accent Archive | Kaggle `rtatman/speech-accent-archive` | Arabic / Nigerian eval only |
| EdAcc | — | **never**: bake-off eval only. The builders refuse it. |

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
  YBAA and ZHAA (Arabic), NJS (Spanish).
- **Expanded held-out eval:** `eval_{nigerian,arabic,spanish,eastern_european}.jsonl`.
  - Nigerian: AfriSpeech NG test, CV and SAA.
  - Arabic: L2-ARCTIC held-out speakers, CV and SAA.

## 2. Smoke run (Colab A100)

```bash
python train/finetune_parakeet.py --data $R --smoke
```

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
