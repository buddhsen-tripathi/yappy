#!/usr/bin/env python3
"""Check a GPU box can run the Tier-1 fine-tune before spending GPU hours on it.

    python train/check_env.py

Checks: versions, CUDA + bf16, ffmpeg/sox, the yappy package, and a tiny forward/backward of
NeMo's TDT loss on the GPU (the numba CUDA kernel is the usual thing that breaks after an
upgrade). Exits non-zero on the first hard failure.
"""

import shutil
import sys


def main() -> int:
    import torch

    print(f"python {sys.version.split()[0]}, torch {torch.__version__}, CUDA {torch.version.cuda}")
    if not torch.cuda.is_available():
        print("FAIL: no CUDA GPU visible")
        return 1
    for i in range(torch.cuda.device_count()):
        p = torch.cuda.get_device_properties(i)
        print(f"  gpu{i}: {p.name}, {p.total_memory / 2**30:.0f} GiB")
    if not torch.cuda.is_bf16_supported():
        print("FAIL: GPU has no bf16 (needs Ampere or newer)")
        return 1

    import lhotse
    import lightning
    import nemo

    print(f"nemo {nemo.__version__}, lightning {lightning.__version__}, lhotse {lhotse.__version__}")
    for tool in ("ffmpeg", "sox"):
        print(f"  {tool}: {'ok' if shutil.which(tool) else 'missing (only needed for mp3 / some corpora)'}")

    import yappy.tier1.manifest  # noqa: F401  (pip install -e . --no-deps)

    print("yappy.tier1: ok")

    from nemo.collections.asr.losses.rnnt import RNNTLoss

    durations = [0, 1, 2, 3, 4]
    vocab = 16
    loss = RNNTLoss(num_classes=vocab, reduction="mean_batch", loss_name="tdt",
                    loss_kwargs={"durations": durations, "sigma": 0.02, "omega": 0.1})
    acts = torch.randn(2, 12, 4, vocab + 1 + len(durations), device="cuda", requires_grad=True)
    targets = torch.randint(0, vocab, (2, 3), device="cuda")
    value = loss(log_probs=acts, targets=targets, input_lengths=torch.tensor([12, 10], device="cuda"),
                 target_lengths=torch.tensor([3, 2], device="cuda"))
    value.backward()
    assert torch.isfinite(value) and acts.grad is not None and torch.isfinite(acts.grad).all()
    print(f"TDT loss on GPU: ok ({float(value):.3f})")
    print("environment OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
