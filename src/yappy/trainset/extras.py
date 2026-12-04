"""More non-native English with transcripts, from Hugging Face and the Mozilla Data Collective.

One builder per storage layout, driven by ``EXTRAS``:
  parquet     a Hub dataset in parquet (Nigerian English, speechocean762, NPTEL, Earnings-22, Svarah):
              text and speaker columns are read first, the rows are chosen (filters, per-speaker cap,
              hour budget), and only the row groups holding them are fetched for audio
  webdataset  a Hub dataset of tar shards with ``<key>.mp3`` + ``<key>.json`` (Myanmar English)
  mdc         a Mozilla Data Collective tarball of audio + a TSV of transcripts (learner corpora);
              needs ``MDC_API_KEY`` and the dataset's terms accepted once on its MDC page

Every row gets the group it belongs to (``nigerian``, ``spanish``, ``eastern_european``, or
``other_l2`` with an accent region) and its source's licence (``sources.LICENSES``). Splits are by
speaker: the target accent groups get held-out dev and eval speakers, the rest train + dev.
Transcripts in capitals or without punctuation are marked ``needs_repunct`` and go through
``python -m yappy.trainset.repunct`` (``REPUNCT``).

EdAcc never appears here: it is the bake-off's eval set. Earnings-22 is a public test set too, so
a model trained on it must not report Earnings-22 numbers.
"""

from __future__ import annotations

import csv
import io
import json
import os
import re
import shutil
import tarfile
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

from yappy.trainset import manifest as M

CC_BY_SA = "CC BY-SA 4.0"
TARGETS = ("nigerian", "spanish", "arabic", "eastern_european")


@dataclass
class Extra:
    name: str              # manifest / source name
    kind: str              # parquet | webdataset | mdc
    repo: str              # Hub repo, or MDC dataset id
    licence: str
    group: str             # default group (TARGETS, or other_l2)
    accent: str | None = None
    files: str = "data/*.parquet"  # parquet / tar shards inside the repo (glob)
    text: str = "text"
    speaker: str | None = None     # column; None = one speaker per row's id column
    id_col: str | None = None
    filters: dict = field(default_factory=dict)  # column -> callable(value) -> bool
    group_by: str | None = None    # column whose value maps to (group, accent) via ``group_map``
    group_map: dict = field(default_factory=dict)
    hours: float = 0.0             # 0 = everything that passes the filters
    per_speaker: int = 300
    needs_repunct: bool = False
    url: str = ""                  # where it comes from, for the model card
    # Terms beyond the licence that ask for the owner's permission before commercial use. Such a set
    # is skipped unless the config lists it under "permitted" (once that permission is in hand).
    permission: str = ""


def _adult(age) -> bool:
    try:
        return int(age) >= 16
    except (TypeError, ValueError):
        return True


# Earnings-22 labels calls by the company's country, not the speaker's accent: analysts on the line
# are often native speakers. Native-English countries are left out; the rest map to the nearest group.
_E22 = {"Spain": ("spanish", "spain"), "Colombia": ("spanish", "colombia"), "Chile": ("spanish", "chile"),
        "Argentina": ("spanish", "argentina"), "Poland": ("eastern_european", "poland"),
        "Russia": ("eastern_european", "russia"), "Nigeria": ("nigerian", "nigerian"),
        "Ghana": ("nigerian", "ghanaian"), "India": ("other_l2", "south_asian"),
        "Japan": ("other_l2", "east_asian"), "South Korea": ("other_l2", "east_asian"),
        "China": ("other_l2", "east_asian"), "Indonesia": ("other_l2", "east_asian"),
        "Turkey": ("other_l2", "european"), "France": ("other_l2", "european"), "Italy": ("other_l2", "european"),
        "Germany": ("other_l2", "european"), "Sweden": ("other_l2", "european"), "Denmark": ("other_l2", "european"),
        "Portugal": ("other_l2", "european"), "Brazil": ("other_l2", "european"), "Greece": ("other_l2", "european")}

EXTRAS = {e.name: e for e in [
    Extra("nigerian_english", "parquet", "benjaminogbonna/nigerian_accented_english_dataset", "Apache-2.0",
          "nigerian", "nigerian", text="sentence", speaker="client_id",
          url="https://huggingface.co/datasets/benjaminogbonna/nigerian_accented_english_dataset"),
    Extra("speechocean", "parquet", "mispeech/speechocean762", "Apache-2.0", "other_l2", "east_asian",
          text="text", speaker="speaker", filters={"age": _adult}, needs_repunct=True,
          url="https://huggingface.co/datasets/mispeech/speechocean762"),
    Extra("svarah", "parquet", "ai4bharat/Svarah", "CC BY 4.0", "other_l2", "south_asian",
          text="text", url="https://huggingface.co/datasets/ai4bharat/Svarah"),
    Extra("nptel", "parquet", "skbose/indian-english-nptel-v0", "CC BY 3.0", "other_l2", "south_asian",
          files="data/train-*.parquet", text="transcription", speaker="speaker_name", hours=40.0, per_speaker=150,
          needs_repunct=True, url="https://github.com/AI4Bharat/NPTEL2020-Indian-English-Speech-Dataset"),
    Extra("earnings22", "parquet", "distil-whisper/earnings22", CC_BY_SA, "other_l2", files="chunked/*.parquet",
          text="transcription", speaker="file_id", group_by="file_id", per_speaker=400,
          url="https://huggingface.co/datasets/revdotcom/earnings22"),
    Extra("myanmar_english", "webdataset", "freococo/myanmar-english-accent-speech", "CC0 1.0", "other_l2",
          "east_asian", files="train/*.tar", text="transcript", needs_repunct=True,
          url="https://huggingface.co/datasets/freococo/myanmar-english-accent-speech"),
    # Our only real Spanish-L1 source, 8 speakers reading ~850 sentences each: keep them all (the
    # default cap of 300 per speaker threw away two thirds of it).
    Extra("mexico_learners", "mdc", "cmo29suhm00gjo2078rhmqn3p", CC_BY_SA, "spanish", "mexico", per_speaker=2000,
          url="https://mozilladatacollective.com/datasets/cmo29suhm00gjo2078rhmqn3p"),
    Extra("indolearner", "mdc", "cmtr89f6505ilo107jwdqu6zg", CC_BY_SA, "other_l2", "east_asian",
          url="https://mozilladatacollective.com/datasets/cmtr89f6505ilo107jwdqu6zg",
          permission="scientific, academic and educational use only; commercial derivatives need an email "
                     "to the owners"),
    Extra("bahana", "mdc", "cmrxfn05r014znu07ub3muel9", CC_BY_SA, "other_l2", "east_asian",
          url="https://mozilladatacollective.com/datasets/cmrxfn05r014znu07ub3muel9",
          permission="commercial use needs the owner's written permission and compensation, and only for "
                     "companies under $10M a year"),
]}
REPUNCT = [f"{e.name}_{s}.jsonl" for e in EXTRAS.values() if e.needs_repunct for s in ("train", "dev")]


def licences() -> dict[str, str]:
    return {e.name: e.licence for e in EXTRAS.values()}


def speaker_of(e: Extra, rec: dict) -> str:
    key = e.speaker or e.id_col
    return f"{e.name}:{rec.get(key) if key else ''}"


def classify(e: Extra, rec: dict, e22: dict | None = None) -> tuple[str, str | None] | None:
    if e.name == "earnings22":
        return _E22.get((e22 or {}).get(str(rec.get("file_id"))))
    return e.group, e.accent


def split_rows(rows: list[dict], eval_frac: float = 0.10, dev_frac: float = 0.05) -> dict[str, list[dict]]:
    """By speaker. Only target accents get eval speakers; other groups' would-be eval speakers train."""
    out = M.speaker_split(rows, eval_frac, dev_frac, salt="extras")
    out["train"] += [r for r in out["eval"] if r["group"] not in TARGETS]
    out["eval"] = [r for r in out["eval"] if r["group"] in TARGETS]
    if len({r["speaker"] for r in rows}) < 3:  # too few speakers to hold any out
        out = {"train": rows, "dev": [], "eval": []}
    return out


def choose(e: Extra, rows: list[dict]) -> list[dict]:
    """Per-speaker cap, then the hour budget (by hash, so a re-run picks the same rows)."""
    rows = M.cap_per_speaker(rows, e.per_speaker, salt=f"extras:{e.name}")
    if e.hours:
        rows.sort(key=lambda r: M.bucket(r["audio_filepath"], f"extras:{e.name}"))
        keep, h = [], 0.0
        for r in rows:
            if h >= e.hours:
                break
            keep.append(r)
            h += r["duration"] / 3600 if r["duration"] else 5.0 / 3600
        rows = keep
    return rows


# Hesitations are not dictation: drop them (and the comma after), as the AMI builder does.
_FILLER = re.compile(r"(?i),?\s*(?<![\w'-])(?:uh+|um+|umm|uhm|erm|er|hmm+|mm+|ah)(?![\w'-])(?:[,.](?=\s|$))?")


def _text(raw) -> str | None:
    if raw is None:
        return None
    text = " ".join(_FILLER.sub(" ", " ".join(str(raw).split())).split()).strip(" ,")
    if text[:1].islower() and str(raw).lstrip()[:1].isupper():
        text = text[0].upper() + text[1:]  # "Uh, there are ..." -> "There are ..."
    return M.clean_text(text) if text else None


def _row(e: Extra, key: str, text: str, spk: str, hit: tuple[str, str | None], dur: float = 0.0, **extra) -> dict:
    group, accent = hit
    safe = re.sub(r"[^A-Za-z0-9._-]+", "_", key)[:120]
    return M.row(Path("audio") / e.name / f"{safe}.flac", text, dur, spk, e.name, group,
                 **({"accent": accent} if accent else {}), **extra)


# ----------------------------------------------------------------------------
# Hub parquet
# ----------------------------------------------------------------------------


def _hf():
    from huggingface_hub import HfFileSystem

    return HfFileSystem(token=os.environ.get("HF_TOKEN") or None)


def build_parquet(root: Path, e: Extra, workers: int = 8, shards: list[str] | None = None) -> dict[str, list[dict]]:
    from concurrent.futures import ThreadPoolExecutor

    import pyarrow.parquet as pq

    fs = _hf()
    shards = shards if shards is not None else sorted(fs.glob(f"datasets/{e.repo}/{e.files}"))
    if not shards:
        raise FileNotFoundError(f"{e.name}: no files match {e.repo}/{e.files} (gated? accept its terms with HF_TOKEN)")
    e22 = _earnings22_countries(fs) if e.name == "earnings22" else None
    cols0 = pq.ParquetFile(fs.open(shards[0])).schema_arrow.names
    want_cols = [c for c in {e.text, e.speaker, e.id_col, "file_id", "segment_id", "path", "file_name", "duration",
                             *e.filters} if c and c in cols0]
    if e.text not in cols0:
        raise KeyError(f"{e.name}: no text column {e.text!r}; columns are {cols0}")

    def meta(si):
        pf = pq.ParquetFile(fs.open(shards[si]))
        return [((si, rg), pf.read_row_group(rg, columns=want_cols).to_pylist()) for rg in range(pf.metadata.num_row_groups)]

    with ThreadPoolExecutor(workers) as ex:
        groups = [g for gs in ex.map(meta, range(len(shards))) for g in gs]
    cand = []
    for (si, rg), recs in groups:
        for i, rec in enumerate(recs):
            if not all(f(rec.get(c)) for c, f in e.filters.items()):
                continue
            hit = classify(e, rec, e22)
            text = _text(rec.get(e.text))
            if not hit or not text or len(text.split()) < 2:
                continue
            key = "_".join(str(rec[c]) for c in ("file_id", "segment_id") if c in rec) or f"{si}_{rg}_{i}"
            spk = speaker_of(e, rec) if (e.speaker and rec.get(e.speaker)) else f"{e.name}:{key}"
            cand.append(_row(e, key, text, spk, hit, float(rec.get("duration") or 0.0), _loc=(si, rg, i)))
    if e.hours:  # whole row groups in hash order until the budget: reads a fraction of a big dataset
        by_group: dict[tuple, list[dict]] = {}
        for r in cand:
            by_group.setdefault(r["_loc"][:2], []).append(r)
        order = sorted(by_group, key=lambda g: M.bucket(f"{e.name}:{g}", "extras-rg"))
        picked, h = [], 0.0
        for g in order:
            if h >= e.hours * 1.5:  # headroom for the per-speaker cap
                break
            picked += by_group[g]
            h += sum(r["duration"] or 5.0 for r in by_group[g]) / 3600
        cand = picked
    rows = choose(e, cand)
    print(f"  {e.name}: {len(cand)} candidates, {len(rows)} chosen from {len({r['_loc'][:2] for r in rows})} row groups, "
          f"{len({r['speaker'] for r in rows})} speakers", flush=True)
    want: dict[tuple, dict[int, dict]] = {}
    for r in rows:
        si, rg, i = r.pop("_loc")
        want.setdefault((si, rg), {})[i] = r
    for r in cand:
        r.pop("_loc", None)
    audio_col = audio_column(pq.ParquetFile(fs.open(shards[0])).schema_arrow)

    def convert(item):
        import pyarrow as pa

        (si, rg), by_i = item
        out = []
        idx = sorted(by_i)
        col = pq.ParquetFile(fs.open(shards[si])).read_row_group(rg, columns=[audio_col]).column(0)
        taken = col.take(pa.array(idx)).to_pylist()  # only the chosen clips leave Arrow
        del col
        for i, a in zip(idx, taken):
            r = by_i[i]
            try:
                d = M.convert(a["bytes"] if isinstance(a, dict) else a, root / r["audio_filepath"])
            except Exception as ex:  # noqa: BLE001  one bad clip must not sink the source
                print(f"  skip {r['audio_filepath']}: {ex}", flush=True)
                d = None
            if d:
                out.append({**r, "duration": round(d, 3)})
        return out

    # Each thread holds one row group's audio column (can be ~0.5 GB): 3 at a time.
    with ThreadPoolExecutor(min(workers, 3)) as ex:
        done = [r for rs in ex.map(convert, sorted(want.items())) for r in rs]
    return _save(root, e, split_rows(done))


def audio_column(schema) -> str:
    """The column holding audio: by name if it has a usual one, else the struct with a ``bytes`` field
    (Hugging Face's Audio feature), whatever the dataset calls it."""
    import pyarrow as pa

    for name in ("audio", "mp3", "wav", "flac"):
        if name in schema.names:
            return name
    for f in schema:
        if pa.types.is_struct(f.type) and any(sub.name == "bytes" for sub in f.type):
            return f.name
    raise KeyError(f"no audio column in {schema.names}")


def _earnings22_countries(fs) -> dict[str, str]:
    import pyarrow.parquet as pq

    out = {}
    for f in sorted(fs.glob("datasets/distil-whisper/earnings22/full/*.parquet")):
        for r in pq.read_table(fs.open(f), columns=["file_id", "country_by_ticker"]).to_pylist():
            out[str(r["file_id"])] = r["country_by_ticker"]
    return out


# ----------------------------------------------------------------------------
# Hub webdataset (tar shards of <key>.<audio> + <key>.json)
# ----------------------------------------------------------------------------


def build_webdataset(root: Path, e: Extra, shards: list[str] | None = None) -> dict[str, list[dict]]:
    fs = _hf()
    shards = shards if shards is not None else sorted(fs.glob(f"datasets/{e.repo}/{e.files}"))
    rows = []
    for s in shards:
        pending: dict[str, dict] = {}
        with fs.open(s, block_size=1 << 22) as fh, tarfile.open(fileobj=fh, mode="r|") as tf:
            for m in tf:
                if not m.isfile():
                    continue
                key, ext = m.name.rsplit(".", 1) if "." in m.name else (m.name, "")
                item = pending.setdefault(key, {})
                data = tf.extractfile(m).read()
                item["json" if ext == "json" else "audio" if ext in ("mp3", "wav", "flac", "ogg") else ext] = data
                if "json" in item and "audio" in item:
                    meta = json.loads(item["json"])
                    text = _text(meta.get(e.text))
                    if text and len(text.split()) >= 2:
                        r = _row(e, f"{Path(s).stem}_{key}", text, f"{e.name}:{meta.get('speaker', '')}",
                                 (e.group, e.accent))
                        try:
                            d = M.convert(item["audio"], root / r["audio_filepath"])
                        except Exception as ex:  # noqa: BLE001  a corrupt clip must not sink the source
                            print(f"  skip {key}: {str(ex)[:80]}", flush=True)
                            d = None
                        if d:
                            rows.append({**r, "duration": round(d, 3)})
                    pending.pop(key, None)
    # No speaker ids: one corpus voice set, so it all trains (no held-out speakers to split by).
    return _save(root, e, {"train": choose(e, rows), "dev": [], "eval": []})


# ----------------------------------------------------------------------------
# Mozilla Data Collective tarballs (audio + TSV)
# ----------------------------------------------------------------------------

_AUDIO_EXT = (".wav", ".mp3", ".webm", ".flac", ".ogg", ".opus", ".m4a")


def _pick_col(cols: list[str], *needles: str) -> str | None:
    low = {c.lower().strip(): c for c in cols}
    for n in needles:
        for k, c in low.items():
            if k == n:
                return c
    for n in needles:
        for k, c in low.items():
            if n in k:
                return c
    return None


def parse_learner_tables(tables: dict[str, str], audio: set[str]) -> list[tuple[str, str, str]]:
    """(audio member, transcript, speaker) from an MDC corpus's TSV/CSV files.

    Column names differ between corpora, so they are matched loosely (path / file / audio,
    sentence / text / transcript, client_id / speaker); an audio path is resolved against the
    archive by file name, with or without its extension.
    """
    by_name: dict[str, str] = {}
    for a in audio:
        by_name.setdefault(Path(a).name.lower(), a)
        by_name.setdefault(Path(a).stem.lower(), a)
    out = []
    for name, content in tables.items():
        before = len(out)
        delim = "\t" if name.endswith(".tsv") or content.count("\t") > content.count(",") else ","
        rdr = csv.DictReader(io.StringIO(content), delimiter=delim, quoting=csv.QUOTE_MINIMAL)
        cols = rdr.fieldnames or []
        pcol = _pick_col(cols, "path", "file_name", "filename", "file", "audio", "clip", "wav")
        tcol = _pick_col(cols, "sentence", "transcript", "transcription", "text", "prompt")
        scol = _pick_col(cols, "client_id", "speaker_id", "speaker", "participant", "user")
        if not pcol or not tcol:
            print(f"  {name}: no path/text columns in {cols}; skipped", flush=True)
            continue
        for r in rdr:
            p = (r.get(pcol) or "").strip()
            hit = by_name.get(Path(p).name.lower()) or by_name.get(Path(p).stem.lower())
            if hit and (r.get(tcol) or "").strip():
                spk = (r.get(scol) or "").strip() if scol else ""
                out.append((hit, r[tcol], spk or Path(hit).parent.name))
        if len(out) == before:  # say why, so the next run can be fixed without the data at hand
            rows = list(csv.DictReader(io.StringIO(content), delimiter=delim))[:2]
            print(f"  {name}: no row matched an audio file; columns {cols}, path column {pcol!r}, "
                  f"text column {tcol!r}; rows {rows}; files {sorted(by_name)[:4]}", flush=True)
    return out


def build_mdc(root: Path, e: Extra, src: str | None = None) -> dict[str, list[dict]]:
    """Download the corpus once (1-2 GB), read its tables, convert the clips they transcribe."""
    if src is None:
        from yappy.trainset.curate import mdc_download_url

        key = os.environ.get("MDC_API_KEY", "")
        if not key:
            raise SystemExit(f"{e.name}: MDC_API_KEY is not set")
        src = mdc_download_url(e.repo, key)
    tmp = Path(tempfile.mkdtemp(prefix=f"{e.name}-", dir=root))
    try:
        arc = tmp / "corpus.tar"
        if src.startswith(("http://", "https://")):
            import urllib.request

            with urllib.request.urlopen(urllib.request.Request(src, headers={"User-Agent": "yappy-curate"}),
                                        timeout=600) as r, arc.open("wb") as f:
                shutil.copyfileobj(r, f, 1 << 22)
        else:
            shutil.copy2(src, arc)
        with tarfile.open(arc) as tf:
            tf.extractall(tmp / "x", filter="data")
        files = [p for p in (tmp / "x").rglob("*") if p.is_file()]
        audio = {str(p) for p in files if p.suffix.lower() in _AUDIO_EXT}
        tables = {p.name: p.read_text(errors="replace") for p in files if p.suffix.lower() in (".tsv", ".csv")}
        items = parse_learner_tables(tables, audio)
        print(f"  {e.name}: {len(audio)} audio files, {len(tables)} tables, {len(items)} transcribed clips, "
              f"{len({s for *_, s in items})} speakers", flush=True)
        rows = []
        for a, text, spk in items:
            text = _text(text)
            if not text or len(text.split()) < 2:
                continue
            r = _row(e, Path(a).stem, text, f"{e.name}:{spk}", (e.group, e.accent))
            try:
                d = M.convert(Path(a), root / r["audio_filepath"])
            except Exception as ex:  # noqa: BLE001
                print(f"  skip {Path(a).name}: {ex}", flush=True)
                d = None
            if d:
                rows.append({**r, "duration": round(d, 3)})
        return _save(root, e, split_rows(choose(e, rows)))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _save(root: Path, e: Extra, splits: dict[str, list[dict]]) -> dict[str, list[dict]]:
    from yappy.trainset.sources import _save as save

    return save(Path(root), e.name, splits)


def build(root: Path, name: str, workers: int = 8) -> dict[str, list[dict]]:
    e = EXTRAS[name]
    root = Path(root)
    if e.kind == "parquet":
        return build_parquet(root, e, workers)
    if e.kind == "webdataset":
        return build_webdataset(root, e)
    return build_mdc(root, e)
