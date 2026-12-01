# compact_v1: 4-bit FFN palettes and a 4 s encoder bucket (tier1_v1 weights)

`report.md` is the full bench. Models:

- `exports/tier1_v1-coreml`: the int8 export (shipping today)
- `exports/tier1_v1-compact15`: 4-bit FFN palettes on layers 2-21, everything else int8, 15 s window only.
  Built with `train/compact_encoder.py`.
- `exports/tier1_v1-compact`: the same weights plus a 4 s encoder function for clips of 4 s or less (`buckets.json`).

| | int8 | 4-bit, 15 s | 4-bit + 4 s bucket |
|---|---|---|---|
| bundle on disk | 603 MB | **447 MB** | 446 MB |
| model memory (process + Neural Engine wired) | 722 MB | **406 MB** | 1098 MB |
| EdAcc accented avg WER | 12.6% | 12.8% | 12.8% |
| held-out Tier-1 eval WER | 7.4% | 7.4% | 7.4% |
| short clips (1-4 words) WER | 36.3% | 36.6% | 36.6% |
| "Yappy …" commands / all commands | 79.2% / 90.0% | 80.5% / 90.0% | 80.5% / 90.0% |
| ~1 s p50 / p99 | 42 / 54 ms | 42 / 58 ms | **26** / 81 ms |
| ~5 s p50 / p99 | 53 / 87 ms | 53 / 96 ms | 55 / 150 ms |
| ~15 s p50 / p99 | 87 / 143 ms | 90 / 147 ms | 101 / 310 ms |

Findings:

- **The 4-bit palettes are worth taking.**
  - Disk is 26% smaller and memory 44% lower.
  - WER rises 0.2 pt on EdAcc, within the 0.3 pt budget, and is unchanged on the held-out set.
  - Latency is unchanged.
  - It needs macOS 15 or later (iOS 18 opset).
- **The 4 s bucket is not worth taking in this form.**
  - It cut the ~1 s median by 38%.
  - But having two Neural Engine programs doubled p99 at every length and took about 650 MB more wired memory.
  - WER is identical, which confirms the first 401 frames of the padded 15 s mel are exactly the 4 s mel.
  - `bundle` leaves it off by default (`--use-short` turns it on).
- **Nothing reached < 30 ms p99 at ~1 s.** Python's TDT decoder loop is part of every clip's time; the 4 s bucket's 26 ms median shows how little the encoder itself needs.
  - Next options: enumerated input shapes in one encoder function, so only one Neural Engine program exists, and measuring in the Swift decoder loop.
- **Lab-only crash, now fixed.**
  - With two Neural Engine models, CoreML releases the idle one's inputs on its own queue. coremltools then frees Python memory there without the GIL, which segfaults.
  - `ParakeetCoreML` now holds each encoder's last 4 inputs. Swift is unaffected.
- **Deterministic palettes.**
  - Without `kmeans1d`, coremltools clusters fp32 weights with scikit-learn, which is not bit-reproducible. The two buckets got different palettes and the bundle stored both copies (+143 MB).
  - `compact_encoder.py` forces kmeans1d: exact, deterministic and optimal.
