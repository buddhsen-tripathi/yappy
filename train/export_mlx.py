#!/usr/bin/env python3
"""Convert a NeMo Parakeet-TDT checkpoint (.nemo) to the parakeet-mlx format (config.json + model.safetensors).

    python train/export_mlx.py runs/yappy-0.1-beta/.../yappy-0.1-beta_best.nemo exports/yappy-0.1-beta-mlx
    uv run yappy-bench --models parakeet-mlx:exports/yappy-0.1-beta-mlx ...

Needs only torch, safetensors, pyyaml and omegaconf (no NeMo, no MLX), so it runs on the
GPU box or on the Mac.

Layout matches mlx-community/parakeet-tdt-0.6b-v3 (697 tensors, float32):
  * parameter names are NeMo's, minus preprocessor.* and BatchNorm num_batches_tracked
  * Conv1d [out, in, k] -> [out, k, in]; Conv2d [out, in, kh, kw] -> [out, kh, kw, in] (MLX is channels-last)
  * LSTM weight_ih_lN / weight_hh_lN -> lstm.N.Wx / lstm.N.Wh; bias = bias_ih_lN + bias_hh_lN
  * config.json = the NeMo model config, resolved, with the vocabulary filled in

Check the converter against the reference conversion (do this once; downloads the 2.5 GB base .nemo):
    python train/export_mlx.py nvidia/parakeet-tdt-0.6b-v3 /tmp/base-mlx --verify mlx-community/parakeet-tdt-0.6b-v3
"""

from __future__ import annotations

import argparse
import json
import re
import tarfile
import tempfile
from pathlib import Path


def open_nemo(src: str, workdir: Path) -> Path:
    """Path to an extracted .nemo; ``src`` is a .nemo file or an HF model id."""
    if not src.endswith(".nemo"):
        from huggingface_hub import HfApi, hf_hub_download

        name = next(f for f in HfApi().list_repo_files(src) if f.endswith(".nemo"))
        src = hf_hub_download(src, name)
    with tarfile.open(src) as tf:
        tf.extractall(workdir, filter="data")
    return workdir


def load_config(d: Path) -> dict:
    import yaml

    raw = yaml.safe_load((next(d.rglob("model_config.yaml"))).read_text())
    try:
        from omegaconf import OmegaConf

        return OmegaConf.to_container(OmegaConf.create(raw), resolve=True)
    except ImportError:  # the lab env has no omegaconf; NeMo configs only use plain ${a.b} references
        return _resolve(raw, raw)


def _resolve(node, root):
    if isinstance(node, dict):
        return {k: _resolve(v, root) for k, v in node.items()}
    if isinstance(node, list):
        return [_resolve(v, root) for v in node]
    if isinstance(node, str) and (m := re.fullmatch(r"\$\{([\w.]+)\}", node)):
        val = root
        for part in m.group(1).split("."):
            val = val[part]
        return _resolve(val, root)
    if isinstance(node, str) and "${" in node:
        raise ValueError(f"unsupported interpolation {node!r}; install omegaconf")
    return node


def vocabulary(d: Path, cfg: dict) -> list[str]:
    vocab = (cfg.get("joint") or {}).get("vocabulary") or cfg.get("labels")
    if vocab:
        return list(vocab)
    import sentencepiece as spm

    sp = spm.SentencePieceProcessor(model_file=str(next(d.rglob("*tokenizer.model"))))
    return [sp.id_to_piece(i) for i in range(sp.get_piece_size())]


def convert_state(sd: dict) -> dict:
    """NeMo state dict (torch tensors) -> MLX-named float32 numpy arrays."""
    out = {}
    lstm_bias: dict[str, dict[str, object]] = {}
    for k, v in sd.items():
        if k.startswith("preprocessor.") or k.endswith("num_batches_tracked"):
            continue
        a = v.detach().float().cpu().numpy()
        m = re.match(r"(.*\.lstm)\.(weight|bias)_(ih|hh)_l(\d+)$", k)
        if m:
            base, kind, gate, layer = m.groups()
            if kind == "weight":
                out[f"{base}.{layer}.{'Wx' if gate == 'ih' else 'Wh'}"] = a
            else:
                lstm_bias.setdefault(f"{base}.{layer}.bias", {})[gate] = a
            continue
        if k.endswith(".weight") and a.ndim == 3:  # Conv1d (incl. depthwise)
            a = a.transpose(0, 2, 1)
        elif k.endswith(".weight") and a.ndim == 4:  # Conv2d (subsampling)
            a = a.transpose(0, 2, 3, 1)
        out[k] = a
    for k, parts in lstm_bias.items():
        out[k] = parts["ih"] + parts["hh"]
    return {k: v.copy() if not v.flags.c_contiguous else v for k, v in out.items()}


def export(src: str, dst: Path) -> dict:
    import numpy as np
    import torch
    from safetensors.numpy import save_file

    dst.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        d = open_nemo(src, Path(tmp))
        cfg = load_config(d)
        vocab = vocabulary(d, cfg)
        cfg.setdefault("joint", {})["vocabulary"] = vocab
        cfg["labels"] = vocab
        sd = torch.load(next(d.rglob("model_weights.ckpt")), map_location="cpu", weights_only=True)
        sd = sd.get("state_dict", sd)
        weights = {k: np.ascontiguousarray(v) for k, v in convert_state(sd).items()}
        # The vocab file the CoreML runner reads, so one export folder serves both backends.
        (dst / "parakeet_v3_vocab.json").write_text(json.dumps({str(i): p for i, p in enumerate(vocab)},
                                                                ensure_ascii=False))
    save_file(weights, str(dst / "model.safetensors"))
    (dst / "config.json").write_text(json.dumps(cfg, indent=1, ensure_ascii=False))
    print(f"wrote {dst}: {len(weights)} tensors, {sum(v.size for v in weights.values()) / 1e6:.0f}M params", flush=True)
    return weights


def verify(weights: dict, ref_repo: str, atol: float = 1e-5) -> None:
    """Compare names, shapes and values with a reference MLX conversion."""
    from huggingface_hub import hf_hub_download
    from safetensors import safe_open

    path = ref_repo if Path(ref_repo).is_dir() else hf_hub_download(ref_repo, "model.safetensors")
    path = str(Path(path) / "model.safetensors") if Path(path).is_dir() else path
    with safe_open(path, framework="numpy") as f:
        ref_keys = set(f.keys())
        missing, extra = ref_keys - set(weights), set(weights) - ref_keys
        assert not missing and not extra, f"key mismatch: missing {sorted(missing)[:10]}, extra {sorted(extra)[:10]}"
        worst = (0.0, "")
        for k in sorted(ref_keys):
            r = f.get_tensor(k)
            assert r.shape == weights[k].shape, f"{k}: shape {weights[k].shape} vs reference {r.shape}"
            diff = float(abs(r.astype("float32") - weights[k]).max())
            worst = max(worst, (diff, k))
    assert worst[0] <= atol, f"values differ: max |diff| {worst[0]:.2e} at {worst[1]}"
    print(f"verify OK: {len(ref_keys)} tensors match {ref_repo} (max |diff| {worst[0]:.1e})", flush=True)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("nemo", help=".nemo file, or an HF model id such as nvidia/parakeet-tdt-0.6b-v3")
    ap.add_argument("out", type=Path)
    ap.add_argument("--verify", default="", help="reference MLX repo or folder to compare against")
    a = ap.parse_args()
    w = export(a.nemo, a.out)
    if a.verify:
        verify(w, a.verify)


if __name__ == "__main__":
    main()
