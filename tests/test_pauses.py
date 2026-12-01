import numpy as np

from yappy.asr import Word
from yappy.pauses import pauses_before

SR = 16_000


def tone(sec):
    t = np.arange(int(SR * sec)) / SR
    return (0.3 * np.sin(2 * np.pi * 220 * t)).astype(np.float32)


def silence(sec):
    return (np.random.default_rng(0).normal(0, 1e-4, int(SR * sec))).astype(np.float32)


def test_gapless_timings_still_find_the_pause():
    # word A 0-0.5s, 0.4s silence, word B 0.9-1.4s, word C right after.
    audio = np.concatenate([tone(0.5), silence(0.4), tone(0.5), tone(0.5)])
    # Gapless timings, like Moonshine/Parakeet: A "ends" when B starts.
    words = [Word("a", 0.0, 0.9), Word("b", 0.9, 1.4), Word("c", 1.4, 1.9)]
    p = pauses_before(words, audio)
    assert p[0] == 0.0
    assert 0.3 <= p[1] <= 0.45
    assert p[2] < 0.05
