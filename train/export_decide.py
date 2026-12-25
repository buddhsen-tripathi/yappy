#!/usr/bin/env python3
"""Export the decision model to CoreML, check it against PyTorch, and time it on the Neural Engine.

    uv run python train/export_decide.py --checkpoint runs/decide/best.pt --out exports/decide

One fixed shape, 32 texts of 48 tokens: the request in the first row, controls in the rest. Writes the compiled
8-bit model that ``app/run.sh`` puts in the app, the full one to compare with, the vocabulary, and ``decide.json``.
"""

from __future__ import annotations

import argparse
import json
import statistics
import subprocess
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from decide import MIDDLE, OPS, ROUTES, TAGS, Decider
from export_intent import _patch_coremltools
from torch import nn
from transformers import AutoTokenizer

BATCH, LENGTH = 32, 48
SAMPLES = ["where do i make the text bigger", "File > Export as PDF", "set the opacity to, uh, forty percent",
           "Make a new page and call it Q3 budget.", "Remind me tomorrow at 9:30 to call the café"]


class Export(nn.Module):
    """One pass over 32 texts: the request goes in the first row, controls in the others (or in all of them)."""

    def __init__(self, model: Decider):
        super().__init__()
        self.model = model

    def forward(self, input_ids, attention_mask):
        # The mask is built here: the one transformers builds uses an op CoreML can't convert.
        m, bert, keep = self.model, self.model.encoder, attention_mask.float()
        attend, hidden = (1.0 - keep)[:, None, None, :] * -1e4, bert.embeddings(input_ids)
        for k, layer in enumerate(bert.encoder.layer):
            if k == MIDDLE:
                middle = hidden[:1]
            hidden = layer(hidden, attention_mask=attend)
            hidden = hidden[0] if isinstance(hidden, tuple) else hidden
        x = (hidden * keep.unsqueeze(-1)).sum(1) / keep.sum(1, keepdim=True).clamp(min=1.0)
        # Controls need the embedding only; everything else is read off the request.
        words = m.words(torch.cat([middle, hidden[:1]], dim=-1))
        return F.normalize(x, dim=-1), m.route(x[:1]), m.op(x[:1]), m.none(x[:1]), m.tag(words), m.starts(words)


OUTPUTS = ["embedding", "route", "op", "none", "tag", "starts"]


def main() -> None:
    import coremltools as ct
    import coremltools.optimize.coreml as cto

    p = argparse.ArgumentParser()
    p.add_argument("--checkpoint", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    saved = torch.load(args.checkpoint, weights_only=True)
    model = Decider(saved["base"])
    model.load_state_dict(saved["state"])
    export = Export(model).eval()
    tokenizer = AutoTokenizer.from_pretrained(saved["base"])
    args.out.mkdir(parents=True, exist_ok=True)
    _patch_coremltools()
    enc = tokenizer((SAMPLES * 7)[:BATCH], padding="max_length", truncation=True, max_length=LENGTH, return_tensors="pt")
    ids, mask = enc["input_ids"].int(), enc["attention_mask"].int()
    with torch.no_grad():
        want = [t.numpy() for t in export(ids, mask)]
        plain = F.normalize(model.encode({"input_ids": ids, "attention_mask": mask})[0], dim=-1).numpy()
        assert np.allclose(want[0], plain, atol=1e-4), "the exported pass differs from the trained one"
        traced = torch.jit.trace(export, (ids, mask), strict=False)
    full = ct.convert(
        traced,
        inputs=[ct.TensorType(n, shape=(BATCH, LENGTH), dtype=np.int32) for n in ("input_ids", "attention_mask")],
        outputs=[ct.TensorType(n) for n in OUTPUTS],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS15,
    )
    eight = cto.linear_quantize_weights(full, cto.OptimizationConfig(cto.OpLinearQuantizerConfig(mode="linear_symmetric")))
    feed = {"input_ids": ids.numpy(), "attention_mask": mask.numpy()}
    for name, ml in (("Decide", eight), ("Decide-fp16", full)):
        path = args.out / f"{name}.mlpackage"
        ml.save(str(path))
        ml = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.CPU_AND_NE)
        ml.predict(feed)
        times = []
        for _ in range(60):
            start = time.perf_counter()
            got = ml.predict(feed)
            times.append((time.perf_counter() - start) * 1000)
        size = sum(f.stat().st_size for f in path.rglob("*") if f.is_file()) / 1e6
        print(f"{name}: worst cosine {(got['embedding'] * want[0]).sum(-1).min():.4f}, "
              f"route {got['route'].argmax() == want[1].argmax()}, median {statistics.median(times):.1f} ms, "
              f"p95 {sorted(times)[56]:.1f} ms, {size:.0f} MB")
    subprocess.run(["xcrun", "coremlcompiler", "compile", args.out / "Decide.mlpackage", args.out], check=True)
    vocabulary = sorted(tokenizer.get_vocab().items(), key=lambda kv: kv[1])
    assert [i for _, i in vocabulary] == list(range(len(vocabulary)))
    (args.out / "vocab.txt").write_text("".join(f"{w}\n" for w, _ in vocabulary))
    # What the app checks its own tokenizer against.
    cases = [*SAMPLES, "Edit > Copy “Desktop” as Pathname", "naïve résumé — 50% off!", "don't", "Wi-Fi", "日本語 text", "x" * 120]
    config = {"routes": ROUTES, "ops": OPS, "tags": TAGS, "batch": BATCH, "length": LENGTH, "scale": model.scale.exp().item(),
              "tokenizerCases": [{"text": t, "ids": tokenizer(t, truncation=True, max_length=LENGTH)["input_ids"]} for t in cases]}
    (args.out / "decide.json").write_text(json.dumps(config, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
