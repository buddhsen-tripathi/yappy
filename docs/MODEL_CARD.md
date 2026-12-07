# Model card: yappy-0.1-beta

English speech recognition for on-device dictation, tuned for accented speech. A fine-tune of
[Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) that runs the
[Yappy](../README.md) macOS dictation app on the Neural Engine.

## Results

WER after Whisper's English normalizer, measured on an M4 Mac ([report](../results/yappy-0.1-beta-public/public_report.md)).

| model | EdAcc | LS clean | LS other | AMI | FLEURS | avg | trailing commands | memory |
|---|---|---|---|---|---|---|---|---|
| **yappy-0.1-beta** | 12.7% | 1.9% | 3.7% | 10.8% | 6.4% | **7.1%** | 74.0% | 614 MB |
| parakeet-tdt-0.6b-v3 | 12.6% | 2.0% | 3.7% | 11.3% | 7.0% | 7.3% | 59.7% | 776 MB |

On held-out speakers from the training sources: Eastern European 23.6% → 10.8%, Spanish 25.3% → 14.5%,
AMI 14.1% → 9.4%, Nigerian 12.7% → 11.3% ([report](../results/yappy-0.1-beta-train/report.md)).
EdAcc, the independent accented-conversation test, is unchanged: the gains so far are in the training
domains and in voice commands.

## Download

The weights and the CoreML bundle are on Hugging Face:
**[Buddhsen/yappy-0.1-beta](https://huggingface.co/Buddhsen/yappy-0.1-beta)**.

```bash
hf download Buddhsen/yappy-0.1-beta --include "coreml/*" --local-dir models   # the app's bundle (446 MB)
hf download Buddhsen/yappy-0.1-beta yappy-0.1-beta.nemo --local-dir models    # NeMo weights (2.5 GB)
```

## Files

| file | |
|---|---|
| `yappy-0.1-beta.nemo` | the weights, for NeMo (GPU inference or further fine-tuning) |
| `coreml/yappy-0.1-beta-coreml/` | the CoreML bundle the app runs (4-bit / int8 encoder on the Neural Engine, macOS 15+) |
| `mix_report.json`, `val_history.json`, `best.json`, `heldout_eval.json` | training data report, dev curve, checkpoint choice, held-out eval |

## Usage

```python
import nemo.collections.asr as nemo_asr

model = nemo_asr.models.ASRModel.restore_from("yappy-0.1-beta.nemo")
print(model.transcribe(["audio_16k_mono.wav"])[0].text)
```

For the app, put `coreml/yappy-0.1-beta-coreml` in `~/Library/Application Support/Yappy/Models/`.

## Training

246 h of English, every source licensed for commercial use; thin accent groups repeated up to 2×.
One B300, 3 epochs, lr 2.5e-5, frozen BatchNorm ([pipeline](../train/README.md)).

| source | licence | hours |
|---|---|---|
| [Earnings-22](https://huggingface.co/datasets/revdotcom/earnings22) | CC BY-SA 4.0 | 75.6 |
| [NPTEL Indian English](https://github.com/AI4Bharat/NPTEL2020-Indian-English-Speech-Dataset) | CC BY 3.0 | 58.6 |
| [LibriSpeech-PC](https://www.openslr.org/145) (native replay) | CC BY 4.0 | 44.3 |
| [AMI](https://groups.inf.ed.ac.uk/ami/corpus/) (meetings) | CC BY 4.0 | 15.0 |
| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) command clips | Apache-2.0 | 14.7 |
| [VoxPopuli](https://github.com/facebookresearch/voxpopuli) accented | CC0 1.0 | 14.6 |
| [Nigerian accented English](https://huggingface.co/datasets/benjaminogbonna/nigerian_accented_english_dataset) | Apache-2.0 | 8.5 |
| [Svarah](https://huggingface.co/datasets/ai4bharat/Svarah) | CC BY 4.0 | 8.1 |
| [Mexico English learners](https://mozilladatacollective.com/datasets/cmo29suhm00gjo2078rhmqn3p) | CC BY-SA 4.0 | 3.5 |
| [speechocean762](https://huggingface.co/datasets/mispeech/speechocean762) | Apache-2.0 | 3.0 |
| [Myanmar English](https://huggingface.co/datasets/freococo/myanmar-english-accent-speech) | CC0 1.0 | 0.3 |

Splits are speaker-disjoint; EdAcc is never trained on.

## Limitations

- No Arabic-accented training data; Nigerian, Spanish and Eastern European data is thin.
- Fillers ("um", "uh") were removed from conversational targets, so the model tends to drop them.
- English only. Evaluated on single-speaker audio from laptop and headset microphones; not yet on distant
  microphones or overlapping speakers.

## Licence

CC BY-SA 4.0, because some training data is ShareAlike. Derived from NVIDIA Parakeet TDT 0.6B v3
(© NVIDIA, CC BY 4.0); changes: further training on the data above and CoreML conversion with weight
compression. NVIDIA does not endorse this model. Keep this attribution when redistributing.
