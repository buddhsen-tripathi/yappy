#!/usr/bin/env python3
"""Export the understanding model to CoreML at fixed lengths, check it matches PyTorch, and time it.

    uv run python train/export_intent.py --base jhu-clsp/ettin-encoder-32m --out exports/intent-smoke
    uv run python train/export_intent.py --checkpoint runs/intent/best.pt --out exports/intent

Without a checkpoint the heads are random: that answers whether the encoder converts, stays
accurate in FP16, and runs fast enough on the Neural Engine, before any training is spent on it.
Light enough for the Mac (a 30M-parameter encoder); training happens on the GPU box.

Per length it writes ``intent-<L>.mlpackage`` with int32 inputs ``input_ids`` and
``attention_mask`` of shape [1, L], and outputs ``token_logits`` [1, L, K] and ``route_logits`` [1, R].
"""

from __future__ import annotations

import argparse
import statistics
import time
from pathlib import Path

import numpy as np
import torch

from yappy.intent.model import HEADS, IntentModel

SLICES = [(sum(list(HEADS.values())[:i]), k) for i, k in enumerate(HEADS.values())]
SAMPLE = "Um, let's meet on Tuesday, oh not Tuesday, Thursday at noon. Send it."


def _patch_coremltools() -> None:
    """coremltools 9 casts a folded [1]-shaped constant with ``int(array)``, which newer numpy
    refuses; take the element out first."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch import ops

    original = ops._cast

    def _cast(context, node, dtype, dtype_name):
        x = ops._get_inputs(context, node, expected=1)[0]
        if x.can_be_folded_to_const() and isinstance(x.val, np.ndarray) and x.val.size == 1:
            context.add(mb.const(val=dtype(x.val.item()), name=node.name), node.name)
        else:
            original(context, node, dtype, dtype_name)

    ops._cast = _cast


def convert(model: IntentModel, length: int, out: Path):
    import coremltools as ct

    _patch_coremltools()

    ids = torch.zeros(1, length, dtype=torch.int32)
    mask = torch.ones(1, length, dtype=torch.int32)
    traced = torch.jit.trace(model, (ids, mask), strict=False)
    ml = ct.convert(
        traced,
        inputs=[ct.TensorType("input_ids", shape=(1, length), dtype=np.int32),
                ct.TensorType("attention_mask", shape=(1, length), dtype=np.int32)],
        outputs=[ct.TensorType("token_logits"), ct.TensorType("route_logits")],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS15,
    )
    path = out / f"intent-{length}.mlpackage"
    ml.save(str(path))
    return path


def inputs(tokenizer, text: str, length: int) -> dict[str, np.ndarray]:
    enc = tokenizer(text, padding="max_length", truncation=True, max_length=length, return_tensors="np")
    return {"input_ids": enc["input_ids"].astype(np.int32), "attention_mask": enc["attention_mask"].astype(np.int32)}


def neural_engine_share(path: Path) -> str:
    """How many of the model's ops CoreML plans to run on the Neural Engine."""
    try:
        from coremltools.models.compute_plan import MLComputePlan
        from coremltools.models.compute_device import MLNeuralEngineComputeDevice

        import coremltools as ct

        compiled = ct.models.utils.compile_model(str(path))
        plan = MLComputePlan.load_from_path(compiled, compute_units=ct.ComputeUnit.CPU_AND_NE)
        ops = [op for fn in plan.model_structure.program.functions.values() for op in fn.block.operations]
        usage = [plan.get_compute_device_usage_for_mlprogram_operation(op) for op in ops]
        devices = [u.preferred_compute_device for u in usage if u is not None]
        on_ne = sum(isinstance(d, MLNeuralEngineComputeDevice) for d in devices)
        return f"{on_ne}/{len(devices)} ops on the Neural Engine"
    except Exception as e:  # the plan API moves between coremltools versions; timing still tells the story
        return f"compute plan unavailable ({type(e).__name__})"


def bench(path: Path, feed: dict, runs: int) -> dict[str, tuple[float, float]]:
    import coremltools as ct

    out = {}
    for name, units in (("cpu", ct.ComputeUnit.CPU_ONLY), ("ane", ct.ComputeUnit.CPU_AND_NE)):
        ml = ct.models.MLModel(str(path), compute_units=units)
        for _ in range(20):
            ml.predict(feed)
        times = []
        for _ in range(runs):
            t = time.perf_counter()
            ml.predict(feed)
            times.append((time.perf_counter() - t) * 1000)
        times.sort()
        out[name] = (statistics.median(times), times[int(0.95 * len(times))])
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--base", default="jhu-clsp/ettin-encoder-32m", help="Hugging Face encoder")
    ap.add_argument("--checkpoint", type=Path, help="trained weights (state dict); random heads without")
    ap.add_argument("--lengths", type=int, nargs="+", default=[64, 128])
    ap.add_argument("--out", type=Path, default=Path("exports/intent-smoke"))
    ap.add_argument("--runs", type=int, default=200)
    args = ap.parse_args()

    import coremltools as ct
    from transformers import AutoTokenizer

    torch.manual_seed(0)
    tokenizer = AutoTokenizer.from_pretrained(args.base)
    model = IntentModel(args.base).eval()
    if args.checkpoint:
        model.load_state_dict(torch.load(args.checkpoint, map_location="cpu"))
    params = sum(p.numel() for p in model.parameters()) / 1e6
    print(f"{args.base}: {params:.1f}M parameters, {len(tokenizer(SAMPLE)['input_ids'])} tokens in the sample")
    args.out.mkdir(parents=True, exist_ok=True)

    for length in args.lengths:
        path = convert(model, length, args.out)
        feed = inputs(tokenizer, SAMPLE, length)
        with torch.no_grad():
            ids, mask = torch.from_numpy(feed["input_ids"]).long(), torch.from_numpy(feed["attention_mask"]).long()
            ref_tok, ref_route = (t.numpy() for t in model(ids, mask, own_masks=False))
            own_tok, _ = model(ids, mask)
            print(f"  L={length} own masks vs transformers: max |diff| {(own_tok.numpy() - ref_tok)[:, :int(mask.sum())].__abs__().max():.5f}")
        n = int(feed["attention_mask"].sum())
        for name, units in (("cpu", ct.ComputeUnit.CPU_ONLY), ("ane", ct.ComputeUnit.CPU_AND_NE)):
            got = ct.models.MLModel(str(path), compute_units=units).predict(feed)
            tok, route = got["token_logits"][:, :n], got["route_logits"]
            # Agreement on the decision each head makes, per word piece, is what matters.
            agree = np.mean([(tok[0, :, s:s + k].argmax(-1) == ref_tok[0, :n, s:s + k].argmax(-1)).mean()
                             for s, k in SLICES])
            print(f"  L={length} {name}: max |diff| {np.abs(tok - ref_tok[:, :n]).max():.4f} tokens, "
                  f"{np.abs(route - ref_route).max():.4f} route; decisions agree {100 * agree:.1f}%")
        timing = bench(path, feed, args.runs)
        size = sum(f.stat().st_size for f in path.rglob("*") if f.is_file()) / 1e6
        print(f"  L={length}: {size:.0f} MB, {neural_engine_share(path)}; " + ", ".join(
            f"{k} p50 {p50:.2f} ms p95 {p95:.2f} ms" for k, (p50, p95) in timing.items()))


if __name__ == "__main__":
    main()
