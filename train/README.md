# Fine-tune runbook (yappy-0.1-beta)

Base: `nvidia/parakeet-tdt-0.6b-v3` (CC BY 4.0). Goal: lower accented WER (Nigerian, Spanish, Arabic,
Eastern European) without losing clean-English or conversational accuracy.

**The release, `yappy-0.1-beta`, trains only on CC0 1.0 / CC BY 4.0 data:** build with
`mix --commercial-only` and train with `--preset yappy-0.1-beta`. The other sources below are still
supported for lab experiments, but a model trained on them can't be released under CC BY 4.0
(see [docs/MODEL_CARD.md](../docs/MODEL_CARD.md)).

**Nothing here trains on the Mac.** The Mac exports CoreML and re-runs the bake-off. Everything else,
including the Kokoro command clips, runs on the GPU box.

## 0. Access you need

| source | licence | how | used for |
|---|---|---|---|
| Common Voice English | CC0 1.0 | download from the Mozilla Data Collective (no longer on HF), unpack | accented + native train, accented eval |
| VoxPopuli en_accented | CC0 1.0 | public (HF) | Spanish / E. European / other L2, split by speaker |
| LibriSpeech + LibriSpeech-PC | CC BY 4.0 | public (openslr 12 + 145) | punctuated clean replay |
| AMI Meetings (ihm) | CC BY 4.0 | public (HF `edinburghcstr/ami`) | conversational train, `dev_conversational`, `eval_ami` |
| AfriSpeech-200 | CC BY-NC-SA 4.0 (lab only) | accept terms at huggingface.co/datasets/intronhealth/afrispeech-200, `hf auth login` | Nigerian train / dev / **eval** |
| L2-ARCTIC | CC BY-NC 4.0 (lab only) | full corpus on Kaggle now: `kaggle datasets download omzack/l2arctic-speech-corpus --unzip` (or TAMU) | Arabic / Spanish train, Arabic eval (1 speaker) |
| Speech Accent Archive | CC BY-NC-SA 2.0 (lab only) | Kaggle `rtatman/speech-accent-archive` | Arabic / Nigerian eval only |
| command clips, Kokoro-82M | Apache-2.0 | `uv sync --extra tts` (or `pip install kokoro`); renders anywhere | command train / dev (the release) |
| command clips, macOS voices | personal, non-commercial (lab only) | `python -m yappy.tier1 commands --engine say` on a Mac | command train / dev |
| EdAcc | CC BY-SA 4.0 | — | **never**: bake-off eval only. The builders refuse it. |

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

**Licences.** `yappy.tier1.sources.LICENSES` is the table above in code. `mix --commercial-only`
keeps CC0 1.0 / CC BY 4.0 speech and Apache-2.0 synthetic speech (Kokoro-82M) and drops every other row.
Spliced command clips count both the TTS voice and the spliced speech, so a Kokoro command spliced onto
AfriSpeech audio is refused. `mix_report.json` records each source's licence and how many rows were
refused, plus speakers and hours per source and per accent label in every group.

**Nigerian / West African.** Without AfriSpeech, this group comes from Common Voice only. The matcher
takes Nigerian, Yoruba, Igbo, Hausa, pidgin, Ghanaian (Akan, Twi), Sierra Leonean, Liberian, Gambian and
"West African" accent labels; each row keeps the label it matched (`accent`), and the report's
`groups.nigerian.by_accent` shows how many speakers and hours each one contributed.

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
python -m yappy.tier1 ami            --root $R [--train-hours 60]
python train/repunctuate.py --root $R   # AMI / VoxPopuli / L2-ARCTIC / AfriSpeech: base-model casing + punctuation
```

For `yappy-0.1-beta`, skip AfriSpeech, L2-ARCTIC, the Speech Accent Archive and the macOS command clips
(the mix would refuse them anyway).

Commands, Kokoro-82M (on the box; ~2,500 TTS clips + a ~555-clip bank + splices). 37 voices: US, UK,
Indian, Spanish, Brazilian and Italian, all reading English. Spliced clips use only CC0 / CC BY speech
(Common Voice, VoxPopuli), so they stay commercial-clean:

```bash
python -m yappy.tier1 commands --root $R --n-tts 2500 --n-splice 3000 --device cuda \
    --splice-from $R/commonvoice_train.jsonl $R/voxpopuli_train.jsonl
```

Lab only, macOS voices (on a Mac, ~20 min CPU; copy the accented train manifests and audio back first for
splices, then `rsync -a data/tier1/audio/commands data/tier1/commands_train.jsonl gpu:~/yappy/data/tier1/`):

```bash
uv run python -m yappy.tier1 commands --engine say --root data/tier1 --n-tts 2500 \
    --splice-from data/tier1/afrispeech_train.jsonl data/tier1/l2arctic_train.jsonl data/tier1/commonvoice_train.jsonl
```

Then the mix (fails on any EdAcc row, speaker overlap or shared sentence):

```bash
python -m yappy.tier1 mix --root $R --commercial-only   # the release: CC0 / CC BY 4.0 + Kokoro (Apache-2.0)
python -m yappy.tier1 mix --root $R                     # lab: every source
# defaults: NG 120 h, ES 60, AR 40, EE 60, other L2 15, conversational 40, replay 18%
cat $R/mix_report.json                                  # hours, licences, refused rows, leak checks
```

Splits:
- **Speakers.** Hash-assigned and disjoint across train, dev and eval. AfriSpeech keeps its official
  splits, with any overlap removed.
- **L2-ARCTIC.** Also prompt-disjoint, because every speaker reads the same sentences. Held out:
  YBAA (Arabic) and NJS (Spanish); change with `--eval-speakers`.
- **Dev:** `dev.jsonl` plus `dev_{nigerian,spanish,arabic,eastern_european,native,conversational,commands}.jsonl`.
  Commands dev uses whole TTS voices held out of training (per accent family of 3+ voices: US, UK,
  Indian for Kokoro); conversational dev is AMI's dev meetings.
- **Expanded held-out eval:** `eval_{nigerian,arabic,spanish,eastern_european}.jsonl`, plus
  `eval_ami.jsonl` (AMI test meetings).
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
python train/export_mlx.py runs/yappy-0.1-beta_smoke/*/yappy-0.1-beta_smoke_best.nemo /tmp/smoke-mlx
```

## 3. Full run (B300)

```bash
python train/finetune_parakeet.py --data $R --preset yappy-0.1-beta --epochs 3 [--wandb yappy]
```

Settings (`--preset yappy-0.1-beta`; any flag on the command line wins):
- b300 batches, bf16-mixed;
- AdamW at **lr 2.5e-5** (lab presets: 5e-5), with 5% warm-up and cosine decay to 1e-6;
- BatchNorm frozen;
- SpecAugment kept from the base config;
- validation and checkpointing about 10 times per run, keeping the top 5 by `val_wer`;
- at the end the **best** `val_wer` checkpoint (not the last step) is reloaded and re-validated. Then
  the top-3 and top-5 checkpoint averages are each validated (`--soup 3 5`), and the best of the three
  is exported as `yappy-0.1-beta_best.nemo`. `best.json` records which was picked and all the scores.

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
N=yappy-0.1-beta_best.nemo
python train/export_mlx.py $N exports/yappy-0.1-beta-mlx                     # light, seconds
train/export_coreml.sh     $N exports/yappy-0.1-beta-int8-coreml             # HEAVY (~6 GB RAM): run alone
PY=~/.cache/yappy/mobius-venv311/bin/python                                  # 4-bit FFN palettes (each step alone)
$PY train/compact_encoder.py trace    $N /tmp/yappy-compact
$PY train/compact_encoder.py compress /tmp/yappy-compact
$PY train/compact_encoder.py bundle   /tmp/yappy-compact exports/yappy-0.1-beta-int8-coreml exports/yappy-0.1-beta-coreml
uv run yappy-bench --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3-coreml \
    --run yappy-0.1-beta --boost-wer --eval-manifest data/tier1/eval_*.jsonl
uv run yappy-bench --public --run yappy-0.1-beta-public \
    --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3-coreml
```

`exports/yappy-0.1-beta-coreml` is the name the app looks for first. Until it exists, the app keeps
loading `exports/tier1_v1-coreml`. Paste `results/yappy-0.1-beta-public/public_report.md` into the
README and the model card.

What counts as a win:
- **Accented WER** goes down on the EdAcc bake-off set and on the expanded eval sets.
- **Native and conversational WER** (EdAcc native group, LibriSpeech, AMI `dev_conversational` /
  `eval_ami`) get no worse.
- **Commands** score better on the "Yappy …" synthetic eval with boosting off, while false triggers
  stay at 0.
- **Phantom "yappy"** count in dictation does not go up.
