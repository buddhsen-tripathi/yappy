"""Pipeline stage: give unpunctuated / oddly cased training + dev transcripts the base model's formatting (GPU).

    python -m yappy.trainset.repunct --root data/trainset            # default manifests below
    python -m yappy.trainset.repunct --root data/trainset --manifests voxpopuli_train.jsonl

Rewrites ``text`` in place via ``yappy.trainset.punct.project`` (human words, model casing and
punctuation) and keeps the original in ``text_orig``, so re-running starts from the original.
Never touch eval_* or *_eval.jsonl: yappy-bench normalizes case and punctuation itself.
Run before ``commands-splice`` (spliced texts copy the source text) and ``mix``.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from yappy.trainset import manifest as M
from yappy.trainset.punct import project

DEFAULT = ("voxpopuli_train.jsonl", "voxpopuli_dev.jsonl", "l2arctic_train.jsonl",
           "afrispeech_train.jsonl", "afrispeech_dev.jsonl",
           "ami_train.jsonl", "ami_dev.jsonl")  # AMI: ALL CAPS, no punctuation (sources.ami_text)
BASE = "nvidia/parakeet-tdt-0.6b-v3"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", type=Path, default=Path("data/trainset"))
    ap.add_argument("--manifests", nargs="+", default=list(DEFAULT))
    ap.add_argument("--model", default=BASE)
    ap.add_argument("--batch-size", type=int, default=128)
    a = ap.parse_args()
    for m in a.manifests:
        if m.startswith("eval_") or m.endswith("_eval.jsonl"):
            raise SystemExit(f"refusing to rewrite eval manifest {m}")

    try:  # Colab: its Google Cloud packages need protobuf >= 6, the NeMo stack installs 5.x. NeMo's data
        import google.rpc.error_details_pb2  # noqa: F401  loader imports smart_open, which then crashes
    except Exception:  # on its GCS transport; hiding that module makes smart_open skip it (an ImportError).
        sys.modules["smart_open.gcs"] = None

    import torch
    import nemo.collections.asr as nemo_asr

    model = nemo_asr.models.ASRModel.from_pretrained(a.model, map_location="cuda").eval()
    for name in a.manifests:
        path = a.root / name
        if not path.exists():
            print(f"  {name}: missing, skipped", flush=True)
            continue
        rows = M.read_jsonl(path)
        audio = [str(a.root / r["audio_filepath"]) for r in rows]
        with torch.inference_mode(), torch.autocast("cuda", dtype=torch.bfloat16):
            hyps = model.transcribe(audio, batch_size=a.batch_size, verbose=False)
        hyps = hyps[0] if isinstance(hyps, tuple) else hyps
        overlaps, changed = [], 0
        for r, h in zip(rows, hyps):
            ref = r.setdefault("text_orig", r["text"])
            text, ov = project(ref, h.text if hasattr(h, "text") else str(h))
            overlaps.append(ov)
            changed += text != r["text"]
            r["text"] = text
        tmp = path.with_suffix(".tmp")
        M.write_jsonl(tmp, rows)
        os.replace(tmp, path)
        low = sum(o < 0.5 for o in overlaps) / max(1, len(overlaps))
        print(f"  {name}: {len(rows)} rows, {changed} changed, mean word overlap "
              f"{sum(overlaps) / max(1, len(overlaps)):.2f}, {low:.1%} below 0.5 (sentence-cased only)", flush=True)
        for r in rows[:3]:
            print(f"    {r['text_orig'][:90]!r}\n -> {r['text'][:90]!r}", flush=True)
    print(json.dumps({"done": a.manifests}))


if __name__ == "__main__":
    main()
