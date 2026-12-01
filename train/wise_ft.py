#!/usr/bin/env python3
"""WiSE-FT: interpolate a fine-tuned .nemo with its base, ``w = alpha * tuned + (1 - alpha) * base``.

    uv run python train/wise_ft.py runs/tier1_v1/tier1_v1_best.nemo <base.nemo> runs/wise/tier1_v1_a0.5.nemo --alpha 0.5

Weight-space ensembling restores some of the base model's robustness off the fine-tuning distribution
(Wortsman et al., 2022) at zero training or inference cost. The output keeps the fine-tuned .nemo's
config and tokenizer; integer buffers (BatchNorm counters) come from it too. Runs on CPU (~8 GB RAM).
"""

from __future__ import annotations

import argparse
import io
import tarfile
from pathlib import Path


def _weights(nemo: Path):
    import torch

    with tarfile.open(nemo) as tf:
        member = next(m for m in tf.getmembers() if m.name.endswith("model_weights.ckpt"))
        return torch.load(io.BytesIO(tf.extractfile(member).read()), map_location="cpu", weights_only=True)


def interpolate(tuned: dict, base: dict, alpha: float) -> dict:
    if tuned.keys() != base.keys():
        missing = sorted(set(tuned) ^ set(base))[:5]
        raise ValueError(f"state_dict keys differ (e.g. {missing}): not the same architecture")
    out = {}
    for k, t in tuned.items():
        b = base[k]
        if t.shape != b.shape:
            raise ValueError(f"{k}: shape {tuple(t.shape)} vs {tuple(b.shape)}")
        out[k] = (alpha * t.double() + (1 - alpha) * b.double()).to(t.dtype) if t.is_floating_point() else t
    return out


def main() -> None:
    import torch

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("tuned", type=Path)
    ap.add_argument("base", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--alpha", type=float, required=True, help="weight of the fine-tuned model (0..1)")
    a = ap.parse_args()
    if not 0.0 <= a.alpha <= 1.0:
        raise SystemExit("--alpha must be in [0, 1]")

    blended = interpolate(_weights(a.tuned), _weights(a.base), a.alpha)
    buf = io.BytesIO()
    torch.save(blended, buf)
    del blended
    a.out.parent.mkdir(parents=True, exist_ok=True)
    tmp = a.out.with_suffix(".tmp")
    with tarfile.open(a.tuned) as src, tarfile.open(tmp, "w") as dst:
        for m in src.getmembers():
            if m.name.endswith("model_weights.ckpt"):
                m.size = buf.getbuffer().nbytes
                buf.seek(0)
                dst.addfile(m, buf)
            else:
                dst.addfile(m, src.extractfile(m) if m.isfile() else None)
    tmp.rename(a.out)
    print(f"wrote {a.out} (alpha {a.alpha}: {a.alpha:.0%} {a.tuned.name} + {1 - a.alpha:.0%} {a.base.name})")


if __name__ == "__main__":
    main()
