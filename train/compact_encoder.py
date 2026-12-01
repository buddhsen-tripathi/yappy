#!/usr/bin/env python3
"""Compact CoreML encoder: 4-bit palettes on the middle FFN layers, int8 elsewhere (+ optional 4 s bucket).

Runs in the mobius env (export_coreml.sh builds it), on macOS:

    PY=~/.cache/yappy/mobius-venv311/bin/python
    $PY train/compact_encoder.py trace    <model.nemo> <work>            # HEAVY: ~6 GB RAM, 2.4 GB disk; traces 15 s + 4 s
    $PY train/compact_encoder.py compress <work> [--ffn-bits 4] [--bucket main]  # palettize + int8
    # coremltools stages ~2x the source weights in $TMPDIR: on a full disk, compress one bucket at a time.
    $PY train/compact_encoder.py bundle   <work> <src_export> <out_dir> [--use-short]  # Encoder_v2 + rest

Why:
  * Size and memory. The 80 feed-forward (FFN) matrices of layers 2-21 hold 57% of the encoder's
    weights (335M of 593M). They take 4-bit k-means palettes (one 16-entry palette per group of 16
    output channels); the first and last ``--keep-edge`` layers, attention, the convolution module,
    subsampling and every non-encoder model stay int8. results/compact_v1 on tier1_v1: bundle
    603 -> 447 MB, model memory 722 -> 406 MB, EdAcc +0.2 pt WER, held-out +0.0, latency unchanged.
    (Uniform int4 on everything lost 9.7 pts WER in bakeoff_v2.)
  * Latency (experimental, off by default). The runner pads every clip to the 15 s window. A second
    function traced at 4 s (same weights, stored once: a CoreML multifunction model) can serve short
    clips (``--use-short``), but two Neural Engine programs cost p99 latency and memory; see bundle().
Both need the iOS 18 / macOS 15 opset (grouped palettes, multifunction), hence the re-trace.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

BUCKETS = {"main": 15.0, "short": 4.0}  # function name -> window seconds ("main" is the default)
SAMPLE_RATE = 16000


def _mobius():
    conv = Path.home() / ".cache/yappy/mobius/models/stt/parakeet-tdt-v3-0.6b/coreml"
    sys.path.insert(0, str(conv))
    return conv


def trace(nemo: Path, work: Path) -> None:
    import coremltools as ct
    import numpy as np
    import soundfile as sf
    import torch

    import nemo.collections.asr as nemo_asr

    conv = _mobius()
    from individual_components import EncoderWrapper, PreprocessorWrapper  # type: ignore

    work.mkdir(parents=True, exist_ok=True)
    model = nemo_asr.models.EncDecRNNTBPEModel.restore_from(str(nemo), map_location="cpu").eval()
    pre, enc = PreprocessorWrapper(model.preprocessor.eval()), EncoderWrapper(model.encoder.eval())
    audio, sr = sf.read(str(conv / "audio" / "yc_first_minute_16k_15s.wav"), dtype="float32")
    assert sr == SAMPLE_RATE
    for fn, sec in BUCKETS.items():
        n = int(sec * SAMPLE_RATE)
        x = torch.from_numpy(np.pad(audio[:n], (0, max(0, n - len(audio)))))[None]
        with torch.inference_mode():
            mel, mel_len = pre(x, torch.tensor([n], dtype=torch.int32))
        mel, mel_len = mel.clone(), mel_len.to(torch.int32).clone()
        traced = torch.jit.trace(enc, (mel, mel_len), strict=False).eval()
        m = ct.convert(
            traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15,
            inputs=[ct.TensorType(name="mel", shape=tuple(mel.shape), dtype=np.float32),
                    ct.TensorType(name="mel_length", shape=(1,), dtype=np.int32)],
            outputs=[ct.TensorType(name="encoder", dtype=np.float32),
                     ct.TensorType(name="encoder_length", dtype=np.int32)],
            compute_units=ct.ComputeUnit.CPU_ONLY)  # default FP16, as mobius: the Neural Engine runs FP16 only
        m.short_description = f"Parakeet TDT v3 encoder, {sec:g} s window (fp16)"
        m.save(str(work / f"encoder_{fn}_fp16.mlpackage"))
        print(f"traced {fn}: {sec:g} s, mel {tuple(mel.shape)}", flush=True)
        del traced, m


def _layer(name: str) -> int | None:
    m = re.search(r"layers_(\d+)_", name)
    return int(m.group(1)) if m else None


def ffn_weights(names, n_layers: int, keep_edge: int) -> list[str]:
    """FFN matrix weights (feed_forward1/2, linear1/2) of the middle layers."""
    out = []
    for n in names:
        layer = _layer(n)
        if layer is None or not re.search(r"feed_forward[12]_linear[12]_weight", n):
            continue
        if keep_edge <= layer < n_layers - keep_edge:
            out.append(n)
    return out


def _deterministic_kmeans() -> None:
    """Palettize with kmeans1d (exact 1-D k-means, deterministic) instead of scikit-learn.

    Without the kmeans1d package (or for fp32 weights) coremltools falls back to scikit-learn
    (n_init=1, tol=1e-2, multithreaded), whose labels differ from run to run. The two buckets then
    get different palettes for the same matrix and the multifunction model stores both copies
    (+143 MB measured). kmeans1d is also the optimal clustering. Needs ``pip install kmeans1d``.
    """
    import kmeans1d  # noqa: F401  (fail early if missing)
    from coremltools.optimize.coreml import _quantization_passes as qp

    if getattr(qp._get_kmeans_lookup_table_and_weight, "_yappy", False):
        return
    orig = qp._get_kmeans_lookup_table_and_weight

    def patched(nbits, weight, force_kmeans1d=False, cluster_dim=1, vector_axis=None):
        return orig(nbits, weight, force_kmeans1d=cluster_dim == 1, cluster_dim=cluster_dim, vector_axis=vector_axis)

    patched._yappy = True
    qp._get_kmeans_lookup_table_and_weight = patched


def compress(work: Path, ffn_bits: int = 4, keep_edge: int = 2, group: int = 16,
             buckets=tuple(BUCKETS)) -> None:
    import coremltools as ct
    from coremltools.optimize.coreml import (OpLinearQuantizerConfig, OpPalettizerConfig, OptimizationConfig,
                                             get_weights_metadata, linear_quantize_weights, palettize_weights)

    _deterministic_kmeans()
    rpath = work / "compress.json"
    report = json.loads(rpath.read_text()) if rpath.exists() else {}
    for fn in buckets:
        src = work / f"encoder_{fn}_fp16.mlpackage"
        model = ct.models.MLModel(str(src), compute_units=ct.ComputeUnit.CPU_ONLY, skip_model_load=True)
        meta = get_weights_metadata(model, weight_threshold=2048)
        n_layers = 1 + max(l for l in map(_layer, meta) if l is not None)
        pal = ffn_weights(meta, n_layers, keep_edge)
        if not pal:
            raise RuntimeError(f"no FFN weights matched; names look like: {list(meta)[:8]}")
        n_pal = sum(meta[n].val.size for n in pal)
        n_all = sum(v.val.size for v in meta.values())
        cfg = OpPalettizerConfig(mode="kmeans", nbits=ffn_bits, granularity="per_grouped_channel",
                                 group_size=group, weight_threshold=2048)
        model = palettize_weights(model, OptimizationConfig(op_name_configs={n: cfg for n in pal}))
        model = linear_quantize_weights(model, OptimizationConfig(global_config=OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048)))
        model.short_description = (f"Parakeet TDT v3 encoder, {BUCKETS[fn]:g} s: FFN layers {keep_edge}-"
                                   f"{n_layers - keep_edge - 1} {ffn_bits}-bit palettes, rest int8")
        model.save(str(work / f"encoder_{fn}_mixed.mlpackage"))
        report[fn] = {"layers": n_layers, "ffn_weights": len(pal), "ffn_params_m": round(n_pal / 1e6, 1),
                      "all_params_m": round(n_all / 1e6, 1), "ffn_share": round(n_pal / n_all, 3)}
        print(f"compressed {fn}: {report[fn]}", flush=True)
        del model
        report.update({"ffn_bits": ffn_bits, "keep_edge": keep_edge, "group_size": group})
        rpath.write_text(json.dumps(report, indent=1))


def bundle(work: Path, src_export: Path, out: Path, use_short: bool = False) -> None:
    from coremltools.models.utils import MultiFunctionDescriptor, save_multifunction

    out.mkdir(parents=True, exist_ok=True)
    desc = MultiFunctionDescriptor()
    for fn in BUCKETS:
        desc.add_function(str(work / f"encoder_{fn}_mixed.mlpackage"), src_function_name="main",
                          target_function_name=fn)
    desc.default_function_name = "main"
    pkg = work / "encoder_multi.mlpackage"
    shutil.rmtree(pkg, ignore_errors=True)
    save_multifunction(desc, str(pkg))
    tmp = out / ".tmp_compile"
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(tmp)], check=True, capture_output=True)
    shutil.rmtree(out / "Encoder_v2.mlmodelc", ignore_errors=True)
    (tmp / "encoder_multi.mlmodelc").rename(out / "Encoder_v2.mlmodelc")
    shutil.rmtree(tmp)
    for name in ("Preprocessor.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc",
                 "parakeet_v3_vocab.json", "decoding.json"):
        if (src_export / name).exists() and src_export.resolve() != out.resolve():
            dst = out / name
            shutil.rmtree(dst, ignore_errors=True) if dst.is_dir() else dst.unlink(missing_ok=True)
            (shutil.copytree if (src_export / name).is_dir() else shutil.copy2)(src_export / name, dst)
    # The runner only routes short clips to the "short" function when buckets.json exists. Off by
    # default: in results/compact_v1 the second Neural Engine program cut ~1 s p50 (42 -> 26 ms)
    # but doubled p99 at every length and took +650 MB wired memory (the two programs evict each other).
    (out / "buckets.json").unlink(missing_ok=True)
    if use_short:
        (out / "buckets.json").write_text(json.dumps({fn: {"seconds": s} for fn, s in BUCKETS.items()}, indent=1))
    print(f"bundle: {out}", flush=True)


if __name__ == "__main__":
    cmd, *rest = sys.argv[1:]
    if cmd == "trace":
        trace(Path(rest[0]), Path(rest[1]))
    elif cmd == "compress":
        bits = int(rest[rest.index("--ffn-bits") + 1]) if "--ffn-bits" in rest else 4
        only = (rest[rest.index("--bucket") + 1],) if "--bucket" in rest else tuple(BUCKETS)
        compress(Path(rest[0]), ffn_bits=bits, buckets=only)
    elif cmd == "bundle":
        bundle(Path(rest[0]), Path(rest[1]), Path(rest[2]), use_short="--use-short" in rest)
    else:
        raise SystemExit(__doc__)
