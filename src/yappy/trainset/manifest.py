"""NeMo manifests plus the rules every training-set split must pass.

Rules
  * Speaker-disjoint: a speaker (namespaced by source, e.g. ``cv:ab12``) is in
    exactly one of train / dev / eval. Splits are assigned by a hash of the
    speaker id, so they don't depend on file order and are reproducible.
  * EdAcc is eval-only: any row whose source or path mentions EdAcc is refused.
  * Decontamination: training rows that share a speaker, or a full sentence
    (4+ words), with any held-out row are dropped.

Rows are plain dicts. ``audio_filepath`` is stored relative to the manifest's
directory (NeMo resolves it that way), so the data folder can be moved or
rsynced as a unit.
"""

from __future__ import annotations

import hashlib
import json
import re
import unicodedata
from collections import Counter
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

SAMPLE_RATE = 16_000
MIN_SEC, MAX_SEC = 0.5, 20.0
GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "other_l2", "native", "conversational", "commands")
SPLITS = ("train", "dev", "eval")
SALT = "yappy-tier1-v1"


# ----------------------------------------------------------------------------
# Rows and files
# ----------------------------------------------------------------------------


def row(audio_filepath: str | Path, text: str, duration: float, speaker: str, source: str, group: str,
        **extra) -> dict:
    assert group in GROUPS, group
    return {"audio_filepath": str(audio_filepath), "text": text, "duration": round(float(duration), 3),
            "speaker": speaker, "source": source, "group": group, **extra}


def write_jsonl(path: Path, rows: Iterable[dict]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    rows = list(rows)
    assert_no_edacc(rows)
    with path.open("w") as fh:
        for r in rows:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    return len(rows)


def read_jsonl(path: Path) -> list[dict]:
    return [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]


def resolve(r: dict, manifest: Path) -> Path:
    """Absolute audio path, resolving a relative path against the manifest's folder (as NeMo does)."""
    p = Path(r["audio_filepath"])
    return p if p.is_absolute() else (Path(manifest).parent / p).resolve()


def rebase(rows: list[dict], src_manifest: Path, dst_manifest: Path) -> list[dict]:
    """Rewrite audio paths so they stay valid when the rows are written to another manifest."""
    out = []
    for r in rows:
        p = resolve(r, src_manifest)
        try:
            rel = p.relative_to(Path(dst_manifest).parent.resolve())
        except ValueError:
            rel = Path(_relpath(p, Path(dst_manifest).parent.resolve()))
        out.append({**r, "audio_filepath": str(rel)})
    return out


def _relpath(p: Path, base: Path) -> str:
    import os

    return os.path.relpath(p, base)


# ----------------------------------------------------------------------------
# Text
# ----------------------------------------------------------------------------

_TAGS = re.compile(r"<[^>]*>|\[[^\]]*\]|\{[^}]*\}")
_REPL = {"‘": "'", "’": "'", "‚": "'", "“": '"', "”": '"', "„": '"', "–": "-", "—": "-", "…": "...",
         " ": " "}
_ALLOWED = re.compile(r"^[A-Za-z0-9 .,?!'\-:;\"%&$()/]+$")


def clean_text(text: str) -> str | None:
    """Training target text: punctuation and case kept (Parakeet v3 writes them), ASCII only.

    Accents are folded ("José" -> "Jose"): the shipping decoder penalizes
    non-ASCII output, so training must not reward it. Returns None if the text
    is empty or has characters outside the allowed set (other scripts, emoji...).
    """
    t = _TAGS.sub(" ", text)
    for a, b in _REPL.items():
        t = t.replace(a, b)
    t = unicodedata.normalize("NFKD", t)
    t = "".join(ch for ch in t if not unicodedata.combining(ch))
    t = " ".join(t.split())
    if not t or not _ALLOWED.match(t) or not re.search(r"[A-Za-z]", t):
        return None
    return t


def norm_key(text: str) -> str:
    """Comparison key for decontamination: lower case, letters and digits only."""
    return " ".join(re.sub(r"[^a-z0-9 ]", " ", text.lower()).split())


# ----------------------------------------------------------------------------
# Splits and guards
# ----------------------------------------------------------------------------


def bucket(key: str, salt: str = SALT) -> float:
    """Deterministic number in [0, 1) for a key."""
    h = hashlib.sha1(f"{salt}:{key}".encode()).digest()
    return int.from_bytes(h[:8], "big") / 2**64


def split_of(speaker: str, eval_frac: float, dev_frac: float, salt: str = SALT) -> str:
    b = bucket(speaker, salt)
    return "eval" if b < eval_frac else "dev" if b < eval_frac + dev_frac else "train"


def speaker_split(rows: Iterable[dict], eval_frac: float, dev_frac: float, salt: str = SALT) -> dict[str, list[dict]]:
    out: dict[str, list[dict]] = {s: [] for s in SPLITS}
    for r in rows:
        out[split_of(r["speaker"], eval_frac, dev_frac, salt)].append(r)
    return out


class LeakError(AssertionError):
    pass


_EDACC = re.compile(r"(?:^|[^a-z0-9])edacc(?:$|[^a-z0-9])")


def assert_no_edacc(rows: Iterable[dict]) -> None:
    # A whole word, not a substring: clip names are hashes, and "…70aedaccbc…" is not EdAcc.
    for r in rows:
        if any(_EDACC.search(str(r.get(k, "")).lower()) for k in ("source", "audio_filepath")):
            raise LeakError(f"EdAcc is eval-only and may not enter a training manifest: {r.get('audio_filepath')}")


def assert_speaker_disjoint(splits: dict[str, Iterable[dict]]) -> None:
    owner: dict[str, str] = {}
    for name, rows in splits.items():
        for r in rows:
            prev = owner.setdefault(r["speaker"], name)
            if prev != name:
                raise LeakError(f"speaker {r['speaker']} is in both {prev} and {name}")


def decontaminate(train: list[dict], held_out: Iterable[dict], min_words: int = 4) -> tuple[list[dict], Counter]:
    """Drop training rows that share a speaker or a full sentence with held-out data."""
    held = list(held_out)
    speakers = {r["speaker"] for r in held}
    texts = {k for r in held if len((k := norm_key(r["text"])).split()) >= min_words}
    kept, dropped = [], Counter()
    for r in train:
        if r["speaker"] in speakers:
            dropped["speaker"] += 1
        elif norm_key(r["text"]) in texts:
            dropped["text"] += 1
        else:
            kept.append(r)
    return kept, dropped


def cap_per_speaker(rows: list[dict], cap: int, salt: str = SALT) -> list[dict]:
    """Keep at most ``cap`` rows per speaker (chosen by hash, not file order)."""
    by: dict[str, list[dict]] = {}
    for r in rows:
        by.setdefault(r["speaker"], []).append(r)
    out = []
    for rs in by.values():
        rs.sort(key=lambda r: bucket(r["audio_filepath"], salt))
        out.extend(rs[:cap])
    return out


def hours(rows: Iterable[dict]) -> float:
    return sum(r["duration"] for r in rows) / 3600


def summary(rows: list[dict]) -> dict:
    g: dict[str, dict] = {}
    for r in rows:
        s = g.setdefault(r["group"], {"clips": 0, "hours": 0.0, "speakers": set()})
        s["clips"] += 1
        s["hours"] += r["duration"] / 3600
        s["speakers"].add(r["speaker"])
    return {k: {"clips": v["clips"], "hours": round(v["hours"], 2), "speakers": len(v["speakers"])}
            for k, v in sorted(g.items())}


# ----------------------------------------------------------------------------
# Audio
# ----------------------------------------------------------------------------


def decode(src) -> tuple[np.ndarray, int]:
    """Decode a path or raw bytes to float32 mono. Falls back to ffmpeg (mp3 on old libsndfile)."""
    import io

    import soundfile as sf

    # mp3 (Common Voice) goes straight to ffmpeg: libsndfile's mp3 decoder can crash on a corrupt clip,
    # which kills the whole worker process instead of raising.
    is_mp3 = (isinstance(src, bytes | bytearray) and src[:3] == b"ID3") or str(src).lower().endswith(".mp3")
    try:
        if is_mp3:
            raise ValueError("mp3: decode with ffmpeg")
        data, sr = sf.read(io.BytesIO(src) if isinstance(src, bytes | bytearray) else str(src),
                           dtype="float32", always_2d=True)
        return data.mean(axis=1), sr
    except Exception:
        import subprocess

        cmd = ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", "pipe:0" if isinstance(src, bytes | bytearray)
               else str(src), "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "pipe:1"]
        out = subprocess.run(cmd, input=src if isinstance(src, bytes | bytearray) else None,
                             capture_output=True, check=True).stdout
        return np.frombuffer(out, np.float32).copy(), SAMPLE_RATE


def to_16k(audio: np.ndarray, sr: int) -> np.ndarray:
    if sr == SAMPLE_RATE:
        return audio.astype(np.float32)
    import soxr

    return soxr.resample(audio, sr, SAMPLE_RATE).astype(np.float32)


def write_flac(audio: np.ndarray, path: Path) -> float:
    """Write 16 kHz mono FLAC; returns the duration in seconds."""
    import soundfile as sf

    path.parent.mkdir(parents=True, exist_ok=True)
    peak = float(np.abs(audio).max()) if len(audio) else 0.0
    if peak > 1.0:
        audio = audio / peak
    sf.write(str(path), audio, SAMPLE_RATE, format="FLAC", subtype="PCM_16")
    return len(audio) / SAMPLE_RATE


def convert(src, dst: Path, max_sec: float = MAX_SEC) -> float | None:
    """Decode any audio, resample to 16 kHz mono, write FLAC. Returns duration, or None if out of range."""
    if dst.exists():
        import soundfile as sf

        return sf.info(str(dst)).duration
    audio, sr = decode(src)
    audio = to_16k(audio, sr)
    dur = len(audio) / SAMPLE_RATE
    if not MIN_SEC <= dur <= max_sec:
        return None
    return write_flac(audio, dst)


def parallel_map(fn: Callable, items: list, workers: int, desc: str = "", chunksize: int = 64) -> list:
    """Order-preserving map over a process pool, with progress on stdout."""
    if workers <= 1:
        return [fn(x) for x in items]
    out = []
    every = 5000 if chunksize > 1 else 25
    with ProcessPoolExecutor(workers) as ex:
        for i, r in enumerate(ex.map(fn, items, chunksize=chunksize)):
            out.append(r)
            if (i + 1) % every == 0:
                print(f"  {desc}: {i + 1}/{len(items)}", flush=True)
    return out
