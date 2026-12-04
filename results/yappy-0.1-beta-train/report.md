# yappy-0.1-beta: training run

Fine-tune of `nvidia/parakeet-tdt-0.6b-v3` on the commercial-clean mix (246.1 h, 126,546 clips, 8,529 speakers;
see `docs/MODEL_CARD.md` for the sources). One NVIDIA B300, `train/phase2.sh` with `--preset yappy-0.1-beta`:
1,110 steps (3 epochs), peak lr 2.5e-5, frozen BatchNorm, 2,400 s of audio per batch. Neither checkpoint average
(top-3 15.45%, top-5 15.78%) beat the single best checkpoint (step 1000), so that is the release.

## Dev WER during training

Raw WER (case and punctuation count) on the dev sets: speakers held out of training, same sources.

| step | overall | Nigerian | Spanish | Eastern European | native | conversational | commands | accented avg |
|---|---|---|---|---|---|---|---|---|
| base | 20.78% | 22.57% | 24.88% | 25.44% | 8.15% | 17.38% | 17.86% | 24.30% |
| 200 | 16.72% | 20.15% | 22.93% | 19.49% | 8.17% | 15.62% | 5.77% | 20.86% |
| 400 | 15.96% | 19.52% | 22.30% | 18.26% | 8.40% | 15.06% | 4.48% | 20.03% |
| 600 | 15.54% | 19.00% | 20.58% | 17.78% | 8.42% | 14.67% | 4.48% | 19.12% |
| 800 | 15.51% | 18.94% | 20.50% | 17.69% | 8.40% | 14.88% | 4.54% | 19.04% |
| **1000 (release)** | 15.42% | 18.48% | 20.58% | 17.63% | 8.38% | 14.67% | 4.48% | 18.90% |
| top-3 average | 15.45% | 18.77% | 20.42% | 17.70% | 8.34% | 14.74% | 4.48% | 18.96% |
| top-5 average | 15.78% | 19.17% | 21.99% | 18.04% | 8.36% | 14.81% | 4.48% | 19.73% |

## Held-out eval

Normalized WER (lower case, no punctuation) on the eval manifests: speakers never seen in training or dev.
They come from the same sources as the training data (earnings calls, European Parliament, AMI meetings,
Nigerian English), so part of each gain is the domain and transcript style; the public benchmarks in
`results/yappy-0.1-beta-public` are the independent check.

| eval set | hours | clips | base | yappy-0.1-beta |
|---|---|---|---|---|
| ami | 7.8 | 8043 | 14.12% | 9.37% |
| eastern european | 2.27 | 873 | 23.58% | 10.75% |
| nigerian | 0.55 | 278 | 12.72% | 11.25% |
| spanish | 2.99 | 1723 | 25.25% | 14.50% |
