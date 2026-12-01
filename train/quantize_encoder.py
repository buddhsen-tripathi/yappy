#!/usr/bin/env python3
"""int8 weight quantization of the Parakeet CoreML encoder (FluidAudio's ``Encoder_v2`` recipe).

    python quantize_encoder.py parakeet_encoder.mlpackage encoder_int8.mlpackage

Per-channel symmetric linear int8 on weights only; activations stay float16 on the Neural Engine.
Runs inside the mobius env (coremltools 9.0b1), called by export_coreml.sh.
"""

import sys

import coremltools as ct
from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights

src, dst = sys.argv[1], sys.argv[2]
model = ct.models.MLModel(src, compute_units=ct.ComputeUnit.CPU_ONLY, skip_model_load=True)
cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(
    mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048))
q = linear_quantize_weights(model, config=cfg)
q.short_description = "Parakeet TDT v3 encoder, int8 per-channel weights (Yappy Tier-1 export)"
q.save(dst)
print(f"saved {dst}")
