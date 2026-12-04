"""Public ASR benchmarks for ``yappy-bench --public``: standard test sets anyone can reproduce.

Each set is materialized once into ``data/public/<name>/`` as 16 kHz mono FLAC plus a NeMo-style
manifest (``<name>.jsonl``, or ``<name>_n<limit>.jsonl`` for a capped run), with audio paths
relative to the manifest. Later runs (and every model) read the manifest only.

  set                 source                                            licence
  edacc               EdAcc dev + test (local download), accent groups  CC BY-SA 4.0
  librispeech_clean   LibriSpeech test-clean (OpenSLR SLR12)            CC BY 4.0
  librispeech_other   LibriSpeech test-other (OpenSLR SLR12)            CC BY 4.0
  ami                 AMI Meetings test, ihm headset mics (HF parquet)  CC BY 4.0
  fleurs              FLEURS en_us test (HF parquet conversion)         CC BY 4.0

The Yappy Command Suite (wake word, trailing commands, false triggers) is not materialized here:
it is ``yappy.evalsets.commands_synth``, rendered locally with macOS ``say`` voices.

A ``limit`` caps clips per set with a deterministic, speaker-balanced pick (round-robin over
speakers, each speaker's clips in hash order), so a quick run is a stable subset of the full one.
"""

from __future__ import annotations

import io
import re
import tarfile
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

from yappy.trainset import manifest as M

ROOT = Path("data/public")
SALT = "yappy-public-bench"


@dataclass(frozen=True)
class PublicSet:
    name: str
    label: str  # leaderboard column
    source: str
    license: str
    url: str


SETS: dict[str, PublicSet] = {s.name: s for s in (
    PublicSet("edacc", "EdAcc", "EdAcc dev + test, held-out accented conversational speech (4+ content words, "
              "balanced across accent groups)", "CC BY-SA 4.0", "https://huggingface.co/datasets/edinburghcstr/edacc"),
    PublicSet("librispeech_clean", "LS clean", "LibriSpeech test-clean (read audiobooks)", "CC BY 4.0",
              "https://www.openslr.org/12"),
    PublicSet("librispeech_other", "LS other", "LibriSpeech test-other (harder read audiobooks)", "CC BY 4.0",
              "https://www.openslr.org/12"),
    PublicSet("ami", "AMI", "AMI Meetings test, ihm (individual headset microphones), all segments",
              "CC BY 4.0", "https://huggingface.co/datasets/edinburghcstr/ami"),
    PublicSet("fleurs", "FLEURS", "FLEURS en_us test (read Wikipedia sentences)", "CC BY 4.0",
              "https://huggingface.co/datasets/google/fleurs"),
)}
COMMANDS = PublicSet("commands", "Commands", "Yappy Command Suite: wake word, trailing commands and plain "
                     "sentences that must stay text, synthetic macOS voices", "generated locally (not distributed)",
                     "src/yappy/evalsets/commands_synth.py")

AMI_PARQUET = "datasets/edinburghcstr/ami/ihm/test-*.parquet"
FLEURS_PARQUET = "datasets/google/fleurs@refs%2Fconvert%2Fparquet/en_us/test/*.parquet"
LIBRISPEECH_SUBSET = {"librispeech_clean": "test-clean", "librispeech_other": "test-other"}
EDACC_GROUPS = 5  # EdAcc accent groups, for turning a per-set limit into a per-group one


# ----------------------------------------------------------------------------
# Reference text
# ----------------------------------------------------------------------------


def clean_ami(text: str) -> str:
    """AMI references are ALL CAPS without punctuation ("YEAH WE'RE GONNA MEET UP"): lower-case them.

    Scoring goes through the Whisper normalizer either way; this only makes the cached manifest readable.
    """
    return " ".join((text or "").split()).lower()


def clean_fleurs(raw: str | None, transcription: str | None) -> str:
    """FLEURS' ``raw_transcription`` keeps case and punctuation; ``transcription`` is the lower-cased fallback."""
    return " ".join((raw or transcription or "").split())


def clean_librispeech(text: str) -> str:
    return " ".join(text.split()).lower()


# ----------------------------------------------------------------------------
# Deterministic, speaker-balanced selection
# ----------------------------------------------------------------------------


def select(rows: list[dict], limit: int | None, key: str = "id") -> list[dict]:
    """Up to ``limit`` rows, round-robin over speakers (each speaker's rows in hash order).

    The same input always gives the same pick, and a smaller limit is a prefix of a larger one's
    round-robin order. ``limit`` None or 0 keeps every row. Output is sorted by ``key``.
    """
    if not limit or len(rows) <= limit:
        return sorted(rows, key=lambda r: str(r[key]))
    by_spk: dict[str, list[dict]] = defaultdict(list)
    for r in rows:
        by_spk[str(r.get("speaker", ""))].append(r)
    queues = [sorted(v, key=lambda r: M.bucket(str(r[key]), SALT))
              for _, v in sorted(by_spk.items(), key=lambda kv: M.bucket(kv[0], SALT))]
    picked: list[dict] = []
    while len(picked) < limit and any(queues):
        for q in queues:
            if q and len(picked) < limit:
                picked.append(q.pop(0))
    return sorted(picked, key=lambda r: str(r[key]))


# ----------------------------------------------------------------------------
# Hub access (patched in tests)
# ----------------------------------------------------------------------------


def _hf_files(pattern: str) -> list[str]:
    from huggingface_hub import HfFileSystem

    return sorted(HfFileSystem().glob(pattern))


def _open(path: str):
    if Path(path).exists():
        return open(path, "rb")
    from huggingface_hub import HfFileSystem

    return HfFileSystem().open(path)


def _download_librispeech(subset: str, raw: Path) -> Path:
    """Fetch and unpack LibriSpeech ``subset`` into ``raw``; returns ``raw/LibriSpeech/<subset>``."""
    from yappy.trainset import sources

    out = raw / "LibriSpeech" / subset
    if out.exists():
        return out
    arc = sources._fetch(sources.LIBRISPEECH.format(subset=subset), raw / f"{subset}.tar.gz")
    with tarfile.open(arc) as tf:
        tf.extractall(raw, filter="data")
    arc.unlink(missing_ok=True)
    return out


# ----------------------------------------------------------------------------
# Materialization
# ----------------------------------------------------------------------------


def manifest_path(name: str, root: Path = ROOT, limit: int | None = None) -> Path:
    return Path(root) / name / (f"{name}_n{limit}.jsonl" if limit else f"{name}.jsonl")


def _decode(data: bytes):
    import soundfile as sf

    from yappy.audio import to_mono_16k

    audio, sr = sf.read(io.BytesIO(data), dtype="float32")
    return to_mono_16k(audio, sr)


def _parquet_set(name: str, files: list[str], text_cols: list[str], make_row, root: Path,
                 limit: int | None) -> list[dict]:
    """Shared AMI / FLEURS path: read text columns, pick, then decode only the chosen clips' row groups."""
    import pyarrow.parquet as pq

    cands, loc = [], {}
    for fi, f in enumerate(files):
        with _open(f) as fh:
            pf = pq.ParquetFile(fh)
            for rg in range(pf.metadata.num_row_groups):
                for i, r in enumerate(pf.read_row_group(rg, columns=text_cols).to_pylist()):
                    row = make_row(r)
                    if row:
                        cands.append(row)
                        loc[row["id"]] = (fi, rg, i)
    chosen = select(cands, limit)
    want: dict[tuple[int, int], dict[int, dict]] = defaultdict(dict)
    for r in chosen:
        fi, rg, i = loc[r["id"]]
        want[(fi, rg)][i] = r
    out = []
    for (fi, rg), rows in sorted(want.items()):
        with _open(files[fi]) as fh:
            col = pq.ParquetFile(fh).read_row_group(rg, columns=["audio"]).column("audio")
            for i, r in sorted(rows.items()):
                rel = Path("audio") / f"{_safe(r['id'])}.flac"
                dst = root / name / rel
                if not dst.exists():
                    a = col[i].as_py() or {}
                    if not a.get("bytes"):
                        continue
                    M.write_flac(_decode(a["bytes"]), dst)
                out.append(r | {"audio_filepath": str(rel), "duration": round(_duration(dst), 3)})
    return out


def _duration(path: Path) -> float:
    import soundfile as sf

    return sf.info(str(path)).duration


def _safe(s: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", str(s)).strip("_")[-96:]


def build_ami(root: Path = ROOT, limit: int | None = None) -> list[dict]:
    def row(r):
        text = clean_ami(r.get("text", ""))
        if not text:
            return None
        return {"id": r["audio_id"], "text": text, "speaker": f"ami:{r['speaker_id']}", "group": "meetings",
                "meeting": r["meeting_id"]}

    return _parquet_set("ami", _hf_files(AMI_PARQUET), ["audio_id", "text", "speaker_id", "meeting_id"], row,
                        Path(root), limit)


def build_fleurs(root: Path = ROOT, limit: int | None = None) -> list[dict]:
    def row(r):
        text = clean_fleurs(r.get("raw_transcription"), r.get("transcription"))
        if not text:
            return None
        clip = Path(r.get("path") or "").stem or f"{r['id']}"
        # FLEURS has no speaker ids; balance over sentences instead (several readings per sentence).
        return {"id": f"{r['id']}_{clip}", "text": text, "speaker": f"fleurs:{r['id']}", "group": "read"}

    return _parquet_set("fleurs", _hf_files(FLEURS_PARQUET), ["id", "path", "raw_transcription", "transcription"],
                        row, Path(root), limit)


def build_librispeech(name: str, root: Path = ROOT, limit: int | None = None) -> list[dict]:
    subset = LIBRISPEECH_SUBSET[name]
    base = Path(root) / name
    src = _download_librispeech(subset, base / "raw")
    rows = []
    for trans in sorted(src.rglob("*.trans.txt")):
        for line in trans.read_text().splitlines():
            if not line.strip():
                continue
            uid, text = line.split(" ", 1)
            flac = trans.parent / f"{uid}.flac"
            if flac.exists():
                rows.append({"id": uid, "text": clean_librispeech(text), "speaker": f"librispeech:{uid.split('-')[0]}",
                             "group": "read", "audio_filepath": str(flac.relative_to(base))})
    out = []
    for r in select(rows, limit):  # LibriSpeech is already 16 kHz FLAC: referenced in place
        out.append(r | {"duration": round(_duration(base / r["audio_filepath"]), 3)})
    return out


def build_edacc(root: Path = ROOT, limit: int | None = None) -> list[dict]:
    from yappy.evalsets import edacc

    per_group = max(1, limit // EDACC_GROUPS) if limit else 150
    out = []
    for u in edacc.load(per_group=per_group, min_words=4):
        rel = Path("audio") / f"{_safe(u.id)}.flac"
        dst = Path(root) / "edacc" / rel
        if not dst.exists():
            M.write_flac(u.audio, dst)
        out.append({"id": u.id, "text": u.text, "speaker": f"edacc:{u.speaker}", "group": u.group,
                    "l1": u.l1, "audio_filepath": str(rel), "duration": round(u.seconds, 3)})
    return out


BUILDERS = {
    "edacc": build_edacc,
    "librispeech_clean": lambda root, limit: build_librispeech("librispeech_clean", root, limit),
    "librispeech_other": lambda root, limit: build_librispeech("librispeech_other", root, limit),
    "ami": build_ami,
    "fleurs": build_fleurs,
}


def materialize(name: str, root: Path = ROOT, limit: int | None = None) -> Path:
    """The set's manifest, building it on first use."""
    if name not in BUILDERS:
        raise ValueError(f"unknown public set {name!r}; choose from {', '.join(BUILDERS)}")
    path = manifest_path(name, root, limit)
    if path.exists():
        return path
    rows = BUILDERS[name](Path(root), limit)
    if not rows:
        raise RuntimeError(f"public set {name}: no clips materialized")
    M.write_jsonl(path, rows)
    print(f"  {name}: {len(rows)} clips, {sum(r['duration'] for r in rows) / 3600:.2f} h, "
          f"{len({r['speaker'] for r in rows})} speakers -> {path}", flush=True)
    return path


def load(path: Path) -> list[dict]:
    """Manifest rows with ``path`` resolved to an absolute audio path."""
    return [r | {"path": str(M.resolve(r, path))} for r in M.read_jsonl(path)]
