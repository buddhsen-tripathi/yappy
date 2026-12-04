"""EdAcc (Edinburgh International Accents of English Corpus): evaluation only.

Yappy never trains on EdAcc. Training data comes from AfriSpeech, Common Voice,
VoxPopuli and L2-ARCTIC, so every EdAcc speaker is a held-out speaker. The
dev and test splits are pooled to get more speakers per accent group (Arabic
speakers are only in dev, Nigerian speakers only in test).

Expects: hf download edinburghcstr/edacc --repo-type dataset --local-dir data/edacc
"""

from __future__ import annotations

import glob
import io
import random
import re
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf

from yappy.audio import SAMPLE_RATE, to_mono_16k

DEFAULT_ROOT = Path("data/edacc/data")

# Yappy's target accent groups, keyed to EdAcc's self-reported first language (``l1``).
GROUPS: dict[str, set[str]] = {
    "nigerian": {"Nigerian English"},
    "spanish": {"Spanish", "Spanish (Mexican)"},
    "arabic": {"Arabic"},
    "eastern_european": {"Lithuanian", "Bulgarian", "Romanian", "Polish", "Macedonian",
                         "Russian", "Montenegrin"},
    # Reference: the speech off-the-shelf models are tuned for.
    "native_us_uk": {"Mainstream US English", "Southern British English"},
}
L1_TO_GROUP = {l1: g for g, l1s in GROUPS.items() for l1 in l1s}

# Clips with these tags have crosstalk or non-English speech.
BAD_TAGS = re.compile(r"<(OVERLAP|FOREIGN|DTMF|NO-SPEECH)>")
FILLERS = {"uh", "um", "mm", "hmm", "mhm", "huh", "ah", "oh", "er", "eh"}


@dataclass
class Utterance:
    id: str
    speaker: str
    l1: str
    group: str
    text: str
    audio: np.ndarray | None = None  # float32 mono 16 kHz

    @property
    def seconds(self) -> float:
        return 0.0 if self.audio is None else len(self.audio) / SAMPLE_RATE


def _content_words(text: str) -> list[str]:
    words = re.sub(r"<[^>]+>", " ", text).lower().split()
    return [w for w in words if w.strip("'") not in FILLERS]


def load(
    per_group: int = 150,
    min_words: int = 4,
    max_words: int | None = None,
    min_sec: float = 0.4,
    max_sec: float = 30.0,
    groups: list[str] | None = None,
    root: Path = DEFAULT_ROOT,
    seed: int = 0,
) -> list[Utterance]:
    """Up to ``per_group`` clips per accent group, taken from each speaker in turn.

    Reads one parquet row group at a time, so memory stays low.
    """
    files = sorted(glob.glob(str(Path(root) / "*.parquet")))
    if not files:
        raise FileNotFoundError(f"No EdAcc parquet files in {root}. See the module docstring.")
    rng = random.Random(seed)

    # 1. Pick candidates from the text columns only.
    by_group: dict[str, dict[str, list[tuple]]] = {}
    for fi, f in enumerate(files):
        meta = pq.read_table(f, columns=["speaker", "text", "l1"]).to_pylist()
        for row, r in enumerate(meta):
            g = L1_TO_GROUP.get(r["l1"])
            if g is None or (groups and g not in groups) or BAD_TAGS.search(r["text"]):
                continue
            n = len(_content_words(r["text"]))
            if n < min_words or (max_words is not None and n > max_words):
                continue
            by_group.setdefault(g, {}).setdefault(r["speaker"], []).append((fi, row, r))

    chosen: list[tuple] = []
    for g, by_spk in sorted(by_group.items()):
        pools = {s: rng.sample(rows, len(rows)) for s, rows in sorted(by_spk.items())}
        picked = 0
        # Pick extra, because some get dropped for length.
        while picked < per_group * 1.5 and any(pools.values()):
            for s in pools:
                if pools[s]:
                    chosen.append((g, *pools[s].pop()))
                    picked += 1

    # 2. Decode audio, one row group at a time.
    wanted: dict[tuple[int, int], tuple] = {}
    for g, fi, row, r in chosen:
        wanted[(fi, row)] = (g, r)
    utts: list[Utterance] = []
    for fi, f in enumerate(files):
        rows = sorted(row for (ffi, row) in wanted if ffi == fi)
        if not rows:
            continue
        pf = pq.ParquetFile(f)
        offset = 0
        for rg in range(pf.num_row_groups):
            n = pf.metadata.row_group(rg).num_rows
            here = [r for r in rows if offset <= r < offset + n]
            if here:
                col = pf.read_row_group(rg, columns=["audio"]).column("audio")
                for row in here:
                    g, r = wanted[(fi, row)]
                    a = col[row - offset].as_py()
                    data, sr = sf.read(io.BytesIO(a["bytes"]), dtype="float32")
                    audio = to_mono_16k(data, sr)
                    if min_sec <= len(audio) / SAMPLE_RATE <= max_sec:
                        utts.append(Utterance(f"{Path(f).stem}:{row}", r["speaker"], r["l1"], g, r["text"], audio))
                del col
            offset += n

    # 3. Trim to per_group, still balanced across speakers.
    out: list[Utterance] = []
    for g in sorted({u.group for u in utts}):
        spk: dict[str, list[Utterance]] = {}
        for u in sorted((u for u in utts if u.group == g), key=lambda u: u.id):
            spk.setdefault(u.speaker, []).append(u)
        picked: list[Utterance] = []
        while len(picked) < per_group and any(spk.values()):
            for s in sorted(spk):
                if spk[s] and len(picked) < per_group:
                    picked.append(spk[s].pop())
        out.extend(picked)
    return out
