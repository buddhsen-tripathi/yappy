from __future__ import annotations

from pathlib import Path

import numpy as np
import soundfile as sf
import soxr

SAMPLE_RATE = 16_000


def to_mono_16k(data: np.ndarray, sr: int) -> np.ndarray:
    if data.ndim > 1:
        data = data.mean(axis=1)
    if sr != SAMPLE_RATE:
        data = soxr.resample(data, sr, SAMPLE_RATE)
    return np.ascontiguousarray(data, dtype=np.float32)


def load_file(path: str | Path) -> np.ndarray:
    """Read any audio file soundfile supports (wav, flac, ogg, aiff) as mono 16 kHz float32."""
    data, sr = sf.read(str(path), dtype="float32")
    return to_mono_16k(data, sr)
