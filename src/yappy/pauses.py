"""Measure the silence before each word.

Moonshine and Parakeet return word timings with no gaps: the silence is folded
into the end of the previous word. So pauses can't be read from timestamps
alone. Instead the audio's energy is checked around each word boundary, which
works the same for every backend.
"""

from __future__ import annotations

import numpy as np

from yappy.asr import Word
from yappy.audio import SAMPLE_RATE

FRAME_S = 0.01
# Timestamps can be off by a few frames, so search a little past the word start.
SLACK_S = 0.12


def frame_db(audio: np.ndarray) -> np.ndarray:
    n = int(SAMPLE_RATE * FRAME_S)
    usable = len(audio) // n * n
    if usable == 0:
        return np.zeros(0)
    frames = audio[:usable].reshape(-1, n)
    rms = np.sqrt(np.mean(frames.astype(np.float64) ** 2, axis=1) + 1e-12)
    return 20 * np.log10(rms)


def silence_mask(db: np.ndarray) -> np.ndarray:
    """Frames well below speech level. The threshold adapts to how loud the recording is."""
    if len(db) == 0:
        return np.zeros(0, dtype=bool)
    speech = np.percentile(db, 90)
    floor = np.percentile(db, 10)
    threshold = max(floor + 6.0, speech - 30.0)
    return db < threshold


def _longest_run(mask: np.ndarray) -> int:
    best = cur = 0
    for m in mask:
        cur = cur + 1 if m else 0
        best = max(best, cur)
    return best


def pauses_before(words: list[Word], audio: np.ndarray) -> list[float]:
    """Seconds of silence just before each word (0 for the first word)."""
    db = frame_db(audio)
    silent = silence_mask(db)
    out = [0.0]
    for prev, cur in zip(words, words[1:]):
        lo = int(max(prev.start + 0.05, 0) / FRAME_S)
        hi = int(min(cur.start + SLACK_S, len(audio) / SAMPLE_RATE) / FRAME_S)
        out.append(_longest_run(silent[lo:hi]) * FRAME_S if hi > lo else 0.0)
    return out
