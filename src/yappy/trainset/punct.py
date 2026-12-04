"""Restore punctuation and casing on human transcripts that lack them, using a model's hypothesis.

Several accented sources are transcribed without (or with odd) formatting:
  * VoxPopuli ``raw_text``: no punctuation, partial casing ("in my last intervention I would ...")
  * L2-ARCTIC: no punctuation at all ("Will we ever forget it")
  * AfriSpeech clinical prompts: ALL-CAPS drug names ("INJECTABLE, INJECTION TIGAN, ...")
Training on them teaches the model to drop punctuation and casing for accented speakers, which is
the opposite of what dictation needs, and makes case/punctuation-sensitive val WER meaningless.

``project`` keeps the human transcript's WORDS and takes casing + attached punctuation from the
base model's hypothesis wherever the two agree word-for-word (difflib alignment on normalized
words). Words the model got wrong keep the human spelling. Eval manifests are never rewritten:
yappy-bench scores with Whisper's normalizer, which ignores case and punctuation anyway.
"""

from __future__ import annotations

import difflib
import re

_END = ".?!"


def _key(tok: str) -> str:
    return re.sub(r"[^\w']", "", tok).lower()


def _decap(tok: str) -> str:
    """ALL-CAPS words longer than 4 letters are shouting, not acronyms (BP, HTN, EU stay)."""
    letters = [c for c in tok if c.isalpha()]
    if len(letters) > 4 and all(c.isupper() for c in letters):
        return tok.lower()
    return tok


def project(ref: str, hyp: str, min_overlap: float = 0.5) -> tuple[str, float]:
    """(formatted ref, share of ref words aligned to the hypothesis).

    Below ``min_overlap`` the hypothesis is too different to trust its punctuation: the ref is
    only sentence-cased and given a final period.
    """
    rt, ht = ref.split(), hyp.split()
    if not rt:
        return ref, 0.0
    rk, hk = [_key(t) for t in rt], [_key(t) for t in ht]
    blocks = difflib.SequenceMatcher(a=rk, b=hk, autojunk=False).get_opcodes()
    matched = sum(i2 - i1 for tag, i1, i2, _, _ in blocks if tag == "equal")
    overlap = matched / len(rt)
    out: list[str] = []
    if overlap >= min_overlap:
        for tag, i1, i2, j1, j2 in blocks:
            out += ht[j1:j2] if tag == "equal" else [_decap(t) for t in rt[i1:i2]]
    else:
        out = [_decap(t) for t in rt]
    # Sentence case: first word, and any word after sentence-final punctuation.
    for i, t in enumerate(out):
        if (i == 0 or out[i - 1][-1:] in _END) and t[:1].islower():
            out[i] = t[0].upper() + t[1:]
    text = " ".join(out)
    text = re.sub(r"\s+([,.?!;:])", r"\1", text)  # "cocaine use ." -> "cocaine use."
    if text and text[-1] not in _END:
        text = text.rstrip(",;:") + "."
    return text, overlap
