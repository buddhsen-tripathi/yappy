"""Text normalization for word error rate (WER).

Uses Whisper's English normalizer on both the reference and the model output:
casing, punctuation, spelled-out numbers ("twenty twenty" -> "2020"), British
vs American spelling, and fillers (uh, um, mm hmm). Without it, WER mostly
counts formatting differences instead of words the model got wrong.
"""

from __future__ import annotations

import re
from functools import lru_cache


@lru_cache(maxsize=1)
def _normalizer():
    from transformers import WhisperTokenizer

    return WhisperTokenizer.from_pretrained("openai/whisper-tiny.en").normalize


def normalize(text: str) -> str:
    text = re.sub(r"<[^>]+>", " ", text)  # EdAcc tags like <LAUGH>
    return " ".join(_normalizer()(text).split())
