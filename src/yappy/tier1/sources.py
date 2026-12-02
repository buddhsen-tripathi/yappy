"""Source builders: raw corpora -> 16 kHz FLAC + per-source train/dev/eval manifests.

Each ``build_*`` writes ``<root>/<source>_<split>.jsonl`` and its audio under
``<root>/audio/<source>/``, and returns ``{split: rows}``. All manifests sit
in one flat ``<root>`` so the relative audio paths have no ``..``.

  source          groups                                   splits
  afrispeech      nigerian (country == NG)                 official train / dev / test(=eval)
  commonvoice     spanish, arabic, eastern_european,       by speaker hash: eval 10%, dev 5%
                  nigerian (Nigerian + West African),
                  native (US/England, replay)
  l2arctic        arabic, spanish, other_l2                held-out speakers AND held-out prompts
                                                           (every speaker reads the same prompts)
  voxpopuli       spanish, eastern_european, other_l2      by speaker: train 60%, dev 20%, eval 20%
                                                           (raw text: repunctuate before training)
  librispeech_pc  native (replay, punctuated)              train-clean-* = train, dev-clean = dev
  saa             arabic, nigerian, spanish, e. european   eval only (Speech Accent Archive:
                                                           one paragraph, many speakers)
  ami             conversational (meetings, ihm mics)      official train / validation(=dev) / test(=eval)

Every source's licence is in ``LICENSES``; ``mix --commercial-only`` keeps only CC0 / CC BY 4.0 speech
and Apache-2.0 synthetic speech (the Kokoro command clips).

EdAcc never appears here. It stays the bake-off's eval set.
"""

from __future__ import annotations

import csv
import re
import tarfile
from collections import Counter
from functools import partial
from pathlib import Path

from yappy.tier1 import manifest as M

# ----------------------------------------------------------------------------
# Licences (of the audio AND transcripts a source contributes)
# ----------------------------------------------------------------------------

CC0, CC_BY, APACHE = "CC0 1.0", "CC BY 4.0", "Apache-2.0"
# What a commercially usable release may train on: CC0 / CC BY 4.0 speech, plus synthetic speech from
# an Apache-2.0 TTS model (Kokoro-82M) whose output carries no further restriction.
COMMERCIAL_OK = frozenset({CC0, CC_BY, APACHE})
APPLE_TTS = "macOS system voices (Apple licence: personal, non-commercial use)"
LICENSES = {
    "afrispeech": "CC BY-NC-SA 4.0",
    "commonvoice": CC0,
    "l2arctic": "CC BY-NC 4.0",
    "voxpopuli": CC0,
    "librispeech_pc": CC_BY,  # LibriSpeech audio + LibriSpeech-PC punctuated manifests
    "saa": "CC BY-NC-SA 2.0",
    "ami": CC_BY,
    "commands_tts": APPLE_TTS,
    "commands_splice": APPLE_TTS,  # bank commands are TTS too; the spliced speech adds its own licence
    "commands_kokoro": APACHE,  # Kokoro-82M (hexgrad/Kokoro-82M)
    "commands_kokoro_splice": APACHE,  # + the spliced speech's licence
}
COMMAND_TTS_SOURCES = ("commands_tts", "commands_kokoro")
COMMAND_SPLICE_SOURCES = ("commands_splice", "commands_kokoro_splice")
# Speaker-id prefix -> source, for spliced command clips (they carry the real speech's speaker).
SPEAKER_SOURCE = {"afrispeech": "afrispeech", "cv": "commonvoice", "l2arctic": "l2arctic",
                  "voxpopuli": "voxpopuli", "librispeech": "librispeech_pc", "saa": "saa", "ami": "ami"}


def row_licenses(r: dict) -> list[str]:
    """Every licence a manifest row is bound by (unknown sources say so, and are not commercial-clean)."""
    out = [LICENSES.get(r["source"], f"unknown ({r['source']})")]
    if r["source"] in COMMAND_SPLICE_SOURCES:
        under = SPEAKER_SOURCE.get(str(r.get("speaker", "")).split(":")[0])
        out.append(LICENSES[under] if under else f"unknown speech ({r.get('speaker')})")
    return out


def commercial_ok(r: dict) -> bool:
    return all(l in COMMERCIAL_OK for l in row_licenses(r))


# ----------------------------------------------------------------------------
# Shared
# ----------------------------------------------------------------------------


def _save(root: Path, source: str, splits: dict[str, list[dict]]) -> dict[str, list[dict]]:
    M.assert_speaker_disjoint(splits)
    for split, rows in splits.items():
        if rows:
            M.write_jsonl(root / f"{source}_{split}.jsonl", rows)
        print(f"  {source} {split}: {M.summary(rows)}", flush=True)
    return splits


def _convert_job(job: tuple, root: Path) -> float | None:
    src, rel = job
    try:
        return M.convert(src, root / rel)
    except Exception as e:  # a corrupt clip shouldn't kill a 100k-clip job
        print(f"  skip {src if isinstance(src, str | Path) else rel}: {e}", flush=True)
        return None


def _convert_all(root: Path, jobs: list[tuple], workers: int, desc: str) -> list[float | None]:
    return M.parallel_map(partial(_convert_job, root=root), jobs, workers, desc)


def _pick(cols: list[str], *names: str) -> str:
    low = {c.lower(): c for c in cols}
    for n in names:
        if n in low:
            return low[n]
    raise KeyError(f"none of {names} in columns {cols}")


def _dev_eval_by_speaker(rows: list[dict], tag: str, dev_frac: float = 0.5) -> dict[str, list[dict]]:
    """Split a held-out-only source into dev and eval by speaker hash (never train).

    L2-ARCTIC has no dev speakers and Common Voice may be missing, so without this the Spanish,
    Arabic and Eastern European dev sets (per-group val WER during training) would be empty.
    """
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for r in rows:
        out["dev" if M.bucket(r["speaker"], f"{tag}-dev") < dev_frac else "eval"].append(r)
    return out


# ----------------------------------------------------------------------------
# AfriSpeech-200 (Nigerian)
# ----------------------------------------------------------------------------

AFRISPEECH_REPO = "intronhealth/afrispeech-200"  # gated: accept the terms on the HF page first


def build_afrispeech(root: Path, workers: int = 8, splits=("train", "dev", "test"),
                     domains=("general", "clinical"), keep_archives: bool = False) -> dict[str, list[dict]]:
    """Nigerian-accented English from AfriSpeech-200 (rows with country NG).

    Uses the official splits; their speakers are checked to be disjoint and any
    overlap is removed from train.
    """
    from huggingface_hub import HfApi, hf_hub_download

    raw = root / "raw" / "afrispeech"
    files = HfApi().list_repo_files(AFRISPEECH_REPO, repo_type="dataset")
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for split in splits:
        # Per-accent transcript CSVs: transcripts/<accent>/<split>.csv
        csvs = [f for f in files if re.fullmatch(rf"transcripts/[^/]+/{split}\.csv", f)]
        if not csvs:
            raise FileNotFoundError(f"no transcripts/*/{split}.csv in {AFRISPEECH_REPO}; layout changed?")
        rows_by_accent: dict[str, list[dict]] = {}
        for f in csvs:
            with open(hf_hub_download(AFRISPEECH_REPO, f, repo_type="dataset"), newline="") as fh:
                rows = list(csv.DictReader(fh))
            if not rows:
                continue
            cols = list(rows[0])
            c_country = _pick(cols, "country")
            ng = [r for r in rows if r[c_country].strip().upper() in {"NG", "NIGERIA"}]
            if ng:
                rows_by_accent[f.split("/")[1]] = ng
        print(f"  afrispeech {split}: {sum(map(len, rows_by_accent.values()))} NG rows "
              f"in {len(rows_by_accent)} accents", flush=True)

        jobs, metas = [], []
        for accent, rows in sorted(rows_by_accent.items()):
            tars = [f for f in files if f.startswith(f"audio/{accent}/{split}/") and f.endswith(".tar.gz")]
            index: dict[str, Path] = {}
            for t in tars:
                dest = raw / accent / split
                marker = dest / (Path(t).name + ".done")
                if not marker.exists():
                    p = Path(hf_hub_download(AFRISPEECH_REPO, t, repo_type="dataset"))
                    dest.mkdir(parents=True, exist_ok=True)
                    with tarfile.open(p) as tf:
                        tf.extractall(dest, filter="data")
                    marker.touch()
                    if not keep_archives:
                        p.unlink(missing_ok=True)
            for p in (raw / accent / split).rglob("*"):
                if p.suffix.lower() in {".wav", ".flac", ".mp3"}:
                    index[p.name] = p
                    index[p.stem] = p
            cols = list(rows[0])
            c_path = _pick(cols, "path", "audio_paths", "audio_path", "file", "filename")
            c_text = _pick(cols, "transcript", "text", "sentence")
            c_spk = _pick(cols, "speaker_id", "user_ids", "user_id", "speaker")
            c_dom = next((c for c in cols if c.lower() == "domain"), None)
            c_id = next((c for c in cols if c.lower() in {"audio_id", "audio_ids"}), None)
            missing = 0
            for r in rows:
                if c_dom and r[c_dom].strip().lower() not in domains:
                    continue
                name = Path(r[c_path].strip()).name
                src = index.get(name) or index.get(Path(name).stem) or (index.get(r[c_id]) if c_id else None)
                if src is None:
                    missing += 1
                    continue
                text = M.clean_text(r[c_text])
                if not text:
                    continue
                rel = Path("audio/afrispeech") / accent / split / (src.stem + ".flac")
                jobs.append((str(src), str(rel)))
                metas.append((rel, text, f"afrispeech:{r[c_spk].strip()}", accent, r[c_dom] if c_dom else ""))
            if rows and missing / len(rows) > 0.1:
                raise RuntimeError(f"afrispeech {accent}/{split}: {missing}/{len(rows)} rows have no audio file. "
                                   f"Columns: {cols}. Check the path column against the extracted files in {raw}.")
        durs = _convert_all(root, jobs, workers, f"afrispeech {split}")
        name = "eval" if split == "test" else split
        out[name] += [M.row(rel, text, d, spk, "afrispeech", "nigerian", accent=acc, domain=dom)
                      for (rel, text, spk, acc, dom), d in zip(metas, durs) if d]

    held = {r["speaker"] for r in out["dev"] + out["eval"]}
    overlap = [r for r in out["train"] if r["speaker"] in held]
    if overlap:
        print(f"  afrispeech: {len(overlap)} train clips share a speaker with dev/test; dropped", flush=True)
        out["train"] = [r for r in out["train"] if r["speaker"] not in held]
    dev_spk = {r["speaker"] for r in out["dev"]}
    out["eval"] = [r for r in out["eval"] if r["speaker"] not in dev_spk]
    return _save(root, "afrispeech", out)


# Ungated parquet mirrors of AfriSpeech-200 that keep the original metadata (speaker_id, accent, country,
# official train/validation/test splits). Use while the intronhealth gate is pending; same licence
# (CC BY-NC-SA 4.0, non-commercial). Yoruba, Igbo and Hausa are the three largest Nigerian accents.
AFRISPEECH_MIRRORS = ("robello2/afrispeech-yoruba", "robello2/afrispeech-igbo", "robello2/afrispeech-hausa")
NIGERIAN_ACCENTS = {"yoruba", "igbo", "hausa", "idoma", "tiv", "ebira", "igala", "urhobo", "isoko", "ijaw",
                    "ibibio", "efik", "edo", "esan", "nupe", "fulani", "kanuri", "pidgin", "nigerian pidgin"}
_MIRROR_SPLITS = {"train": "train", "validation": "dev", "dev": "dev", "test": "eval"}


def _afrispeech_rowgroup(job: tuple) -> list[dict]:
    path, rg, root = job
    import pyarrow.parquet as pq

    out = []
    for r in pq.ParquetFile(path).read_row_group(rg).to_pylist():
        accent = (r.get("accent") or "unknown").strip().lower()
        # ``country`` is where the speaker lives (Yoruba speakers in the US, ...); the accent is what counts.
        if accent not in NIGERIAN_ACCENTS and (r.get("country") or "").strip().upper() not in {"NG", "NIGERIA"}:
            continue
        text = M.clean_text(r.get("transcript") or r.get("text") or "")
        audio = r.get("audio") or {}
        if not text or not (audio.get("bytes") or audio.get("array") is not None):
            continue
        aid = re.sub(r"[^A-Za-z0-9]+", "_", r.get("audio_id") or r.get("path") or "")[-64:].strip("_")
        rel = Path("audio/afrispeech") / accent / f"{aid}.flac"
        try:
            if audio.get("bytes"):
                d = M.convert(audio["bytes"], Path(root) / rel)
            else:  # decoded samples (datasets Audio feature saved as array + sampling_rate)
                import numpy as np

                x = M.to_16k(np.asarray(audio["array"], np.float32), int(audio["sampling_rate"]))
                d = len(x) / M.SAMPLE_RATE
                if M.MIN_SEC <= d <= M.MAX_SEC:
                    M.write_flac(x, Path(root) / rel)
                else:
                    d = None
        except Exception:  # noqa: BLE001  (one undecodable clip must not sink the row group)
            d = None
        if d:
            out.append({"rel": str(rel), "text": text, "d": d, "spk": str(r["speaker_id"]).strip(), "accent": accent})
    return out


def build_afrispeech_mirror(root: Path, repos=AFRISPEECH_MIRRORS, workers: int = 16) -> dict[str, list[dict]]:
    """Nigerian AfriSpeech-200 from the ungated parquet mirrors; same splits and checks as ``build_afrispeech``."""
    import pyarrow.parquet as pq
    from huggingface_hub import snapshot_download

    jobs, splits = [], []
    for repo in repos:
        local = Path(snapshot_download(repo, repo_type="dataset", allow_patterns=["data/*.parquet"],
                                       local_dir=root / "raw" / "afrispeech_mirror" / repo.split("/")[1]))
        for f in sorted(local.glob("data/*.parquet")):
            split = _MIRROR_SPLITS.get(f.name.split("-")[0])
            if split is None:
                continue
            for rg in range(pq.ParquetFile(f).metadata.num_row_groups):
                jobs.append((str(f), rg, str(root)))
                splits.append(split)
    print(f"  afrispeech mirror: {len(jobs)} row groups from {len(repos)} repos", flush=True)
    results = M.parallel_map(_afrispeech_rowgroup, jobs, workers, "afrispeech", chunksize=1)
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for split, rows in zip(splits, results):
        out[split] += [M.row(r["rel"], r["text"], r["d"], f"afrispeech:{r['spk']}", "afrispeech", "nigerian",
                             accent=r["accent"], mirror=True) for r in rows]
    held = {r["speaker"] for r in out["dev"] + out["eval"]}
    overlap = [r for r in out["train"] if r["speaker"] in held]
    if overlap:
        print(f"  afrispeech: {len(overlap)} train clips share a speaker with dev/test; dropped", flush=True)
        out["train"] = [r for r in out["train"] if r["speaker"] not in held]
    dev_spk = {r["speaker"] for r in out["dev"]}
    out["eval"] = [r for r in out["eval"] if r["speaker"] not in dev_spk]
    return _save(root, "afrispeech", out)


# ----------------------------------------------------------------------------
# Common Voice English (accent-filtered; local download from the Mozilla Data Collective)
# ----------------------------------------------------------------------------

# Nigerian and wider West African English. Common Voice's accent field is free text naming a country,
# a language or the region. The group keeps the name "nigerian" (that is the target), and each row
# records which label matched (``accent``), so mix_report.json shows speakers and hours per label.
CV_WEST_AFRICAN = {
    "nigerian": r"nigeria|naija",
    "yoruba": r"yoruba",
    "igbo": r"igbo|\bibo\b",
    "hausa": r"hausa",
    "pidgin": r"pidgin",
    "ghanaian": r"ghana|\bakan\b|\btwi\b",
    "sierra leonean": r"sierra leon",
    "liberian": r"liberia",
    "gambian": r"gambia",
    "west african": r"west africa",
}
CV_GROUPS = {
    "nigerian": "|".join(CV_WEST_AFRICAN.values()),
    "spanish": r"spain|spanish|castil|catal|latin ameri|mexic|argentin|colombia|chile|peru|venezuel|"
               r"ecuador|bolivia|uruguay|paraguay|cuba|dominican|puerto ric|guatemal|hondur|salvador|"
               r"nicaragua|costa ric|panam",
    "arabic": r"arab|egypt|saudi|morocc|algeri|tunisia|leban|jordan|syria|iraq|emirat|kuwait|qatar|"
              r"bahrain|yemen|sudan|libya|palestin|gulf",
    "eastern_european": r"russia|ukrain|poland|polish|romania|bulgaria|lithuania|latvia|eston|czech|"
                        r"slovak|hungar|serbia|croatia|bosnia|macedonia|montenegr|belarus|sloven|"
                        r"albania|moldov|eastern europe",
}
CV_NATIVE = {"united states english", "england english"}


def cv_group(accents: str) -> str | None:
    """Map Common Voice's free-text accent field to a group; None if unmatched or ambiguous."""
    a = accents.strip().lower()
    if not a:
        return None
    if a in CV_NATIVE:
        return "native"
    hits = [g for g, rx in CV_GROUPS.items() if re.search(rx, a)]
    return hits[0] if len(hits) == 1 else None


def cv_accent(accents: str) -> str | None:
    """The West African label an accent field matched first ("Ghanaian English" -> "ghanaian")."""
    a = accents.strip().lower()
    return next((k for k, rx in CV_WEST_AFRICAN.items() if re.search(rx, a)), None)


def build_commonvoice(root: Path, cv_dir: Path, workers: int = 8, tsv: str = "validated.tsv",
                      max_per_speaker: int = 200, native_per_speaker: int = 20,
                      eval_frac: float = 0.10, dev_frac: float = 0.05) -> dict[str, list[dict]]:
    """Accented English from a local Common Voice English release (``<cv_dir>/{validated.tsv, clips/}``).

    Our own speaker-hash split (not CV's), so every accent group gets held-out
    speakers. Prolific speakers are capped so no single voice dominates a group.
    """
    cv_dir = Path(cv_dir)
    with (cv_dir / tsv).open(newline="") as fh:
        rows = list(csv.DictReader(fh, delimiter="\t", quoting=csv.QUOTE_NONE))
    cols = list(rows[0])
    c_acc = [c for c in cols if c in ("accents", "accent")]
    picked, groups, west = [], Counter(), {}
    for r in rows:
        acc = next((v for c in c_acc if cv_group(v := r.get(c) or "")), "")
        g = cv_group(acc) if acc else None
        if not g:
            continue
        text = M.clean_text(r["sentence"])
        if not text:
            continue
        groups[g] += 1
        extra = {}
        if g == "nigerian":
            extra["accent"] = cv_accent(acc)
            west.setdefault(extra["accent"], set()).add(r["client_id"])
        picked.append(M.row(Path("audio/commonvoice") / (Path(r["path"]).stem + ".flac"), text, 0.0,
                            f"cv:{r['client_id']}", "commonvoice", g, src=str(cv_dir / "clips" / r["path"]), **extra))
    print(f"  commonvoice: {dict(groups)} candidate clips", flush=True)
    print(f"  commonvoice west african speakers: {({k: len(v) for k, v in sorted(west.items())})}", flush=True)
    native = [r for r in picked if r["group"] == "native"]
    accented = [r for r in picked if r["group"] != "native"]
    picked = M.cap_per_speaker(accented, max_per_speaker) + M.cap_per_speaker(native, native_per_speaker)
    splits = M.speaker_split(picked, eval_frac, dev_frac)
    # Native speakers are replay data only: no native eval (EdAcc's native group covers that).
    splits["train"] += [r for r in splits["eval"] if r["group"] == "native"]
    splits["eval"] = [r for r in splits["eval"] if r["group"] != "native"]
    out = {}
    for split, rs in splits.items():
        durs = _convert_all(root, [(r["src"], r["audio_filepath"]) for r in rs], workers, f"commonvoice {split}")
        out[split] = [{k: v for k, v in r.items() if k != "src"} | {"duration": round(d, 3)}
                      for r, d in zip(rs, durs) if d]
    return _save(root, "commonvoice", out)


# ----------------------------------------------------------------------------
# L2-ARCTIC (Arabic, Spanish, + other L1s)
# ----------------------------------------------------------------------------

L2ARCTIC_SPEAKERS = {
    "arabic": ["ABA", "SKA", "YBAA", "ZHAA"],
    "spanish": ["EBVS", "ERMS", "MBMPS", "NJS"],
    "other_l2": ["ASI", "RRBI", "SVBI", "TNI",      # Hindi
                 "HJK", "HKK", "YDCK", "YKWK",      # Korean
                 "BWC", "LXC", "NCC", "TXHC",       # Mandarin
                 "HQTV", "PNV", "THV", "TLV"],      # Vietnamese
}
# Arabic-accented English is scarce in public data: L2-ARCTIC's 4 Arabic speakers are the only real
# Arabic training audio we have (GLOBE/Common Voice have ~0 Arabic-labelled speakers). So only one
# Arabic speaker is held out; Arabic eval breadth comes from the Speech Accent Archive (~100 Arabic
# speakers, eval-only) and EdAcc. One Spanish speaker is held out (EdAcc already covers Spanish).
L2ARCTIC_EVAL = ("YBAA", "NJS")


def build_l2arctic(root: Path, l2_dir: Path, workers: int = 8, eval_speakers=L2ARCTIC_EVAL,
                   eval_prompt_frac: float = 0.25) -> dict[str, list[dict]]:
    """L2-ARCTIC (``<l2_dir>/<SPK>/wav/*.wav`` + ``<SPK>/transcript/*.txt``).

    Also accepts the Kaggle mirror's nested layout (``<l2_dir>/<SPK>/<SPK>/wav``):
    ``kaggle datasets download omzack/l2arctic-speech-corpus`` (full corpus, CC BY-NC 4.0,
    no TAMU approval wait).

    Every speaker reads the same ARCTIC prompts, so the split is speaker- AND
    prompt-disjoint: held-out speakers read only held-out prompts, training
    speakers only the rest.
    """
    l2_dir = Path(l2_dir)
    group_of = {s: g for g, ss in L2ARCTIC_SPEAKERS.items() for s in ss}
    jobs, metas = [], []
    for spk, group in group_of.items():
        d = next((c for c in (l2_dir / spk, l2_dir / spk / spk) if (c / "wav").is_dir()), l2_dir / spk)
        if not (d / "wav").is_dir():
            print(f"  l2arctic: {spk} missing, skipped", flush=True)
            continue
        held_spk = spk in eval_speakers
        for wav in sorted((d / "wav").glob("*.wav")):
            held_prompt = M.bucket(f"l2arctic-prompt:{wav.stem}") < eval_prompt_frac
            if held_spk != held_prompt:
                continue
            txt = d / "transcript" / f"{wav.stem}.txt"
            text = M.clean_text(txt.read_text()) if txt.exists() else None
            if not text:
                continue
            rel = Path("audio/l2arctic") / spk / f"{wav.stem}.flac"
            jobs.append((str(wav), str(rel)))
            metas.append(("eval" if held_spk else "train", rel, text, f"l2arctic:{spk}", group))
    durs = _convert_all(root, jobs, workers, "l2arctic")
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for (split, rel, text, spk, group), d in zip(metas, durs):
        if d:
            out[split].append(M.row(rel, text, d, spk, "l2arctic", group, prompt=Path(rel).stem))
    return _save(root, "l2arctic", out)


# ----------------------------------------------------------------------------
# VoxPopuli en_accented (speaker split: train / dev / eval)
# ----------------------------------------------------------------------------

VOX_GROUPS = {"en_es": "spanish", "en_pl": "eastern_european", "en_ro": "eastern_european",
              "en_cs": "eastern_european", "en_sk": "eastern_european", "en_hu": "eastern_european",
              "en_hr": "eastern_european", "en_lt": "eastern_european", "en_sl": "eastern_european",
              "en_et": "eastern_european"}  # en_de/fr/it/nl/fi -> other_l2


def build_voxpopuli(root: Path, per_group: int = 0, per_speaker: int = 200, min_words: int = 4,
                    include_other: bool = True, train_frac: float = 0.6, dev_frac: float = 0.2,
                    ) -> dict[str, list[dict]]:
    """VoxPopuli accented-English test set (CC0), split by speaker: 60% train, 20% dev, 20% eval.

    It is the only public Eastern European-accented English that needs no login (L2-ARCTIC has no
    Eastern European speakers; Common Voice needs a Mozilla Data Collective account). ``per_group``
    0 keeps every clip; ``per_speaker`` caps how much one MEP contributes.

    Reads the text columns first, then only the row groups holding the chosen
    clips, so a capped build downloads a fraction of the 5 GB.
    """
    import pyarrow.parquet as pq
    from huggingface_hub import HfFileSystem

    fs = HfFileSystem()
    shards = sorted(fs.glob("datasets/facebook/voxpopuli/en_accented/test-*.parquet"))
    meta = []
    for si, s in enumerate(shards):
        pf = pq.ParquetFile(fs.open(s))
        for rg in range(pf.metadata.num_row_groups):
            t = pf.read_row_group(rg, columns=["audio_id", "raw_text", "speaker_id", "accent"]).to_pylist()
            meta += [(si, rg, r) for r in t]
    cand = []
    for si, rg, r in meta:
        g = VOX_GROUPS.get(r["accent"], "other_l2" if include_other else None)
        text = " ".join((r["raw_text"] or "").split())
        if g and len(text.split()) >= min_words:
            cand.append(M.row(Path("audio/voxpopuli") / f"{r['audio_id']}.flac", text, 0.0,
                              f"voxpopuli:{r['speaker_id']}", "voxpopuli", g, accent=r["accent"], _loc=(si, rg)))
    chosen = []
    for g in sorted({r["group"] for r in cand}):
        rs = M.cap_per_speaker([r for r in cand if r["group"] == g], per_speaker)
        rs.sort(key=lambda r: M.bucket(r["audio_filepath"]))
        chosen += rs[:per_group] if per_group else rs
    want: dict[tuple, dict[str, dict]] = {}
    for r in chosen:
        want.setdefault(r.pop("_loc"), {})[Path(r["audio_filepath"]).stem] = r
    rows = []
    for (si, rg), by_id in sorted(want.items()):
        t = pq.ParquetFile(fs.open(shards[si])).read_row_group(rg, columns=["audio_id", "audio"]).to_pylist()
        for x in t:
            r = by_id.get(x["audio_id"])
            if r is None:
                continue
            d = M.convert(x["audio"]["bytes"], root / r["audio_filepath"])
            if d:
                rows.append({**r, "duration": round(d, 3)})
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for r in rows:
        b = M.bucket(r["speaker"], "voxpopuli-split")
        out["train" if b < train_frac else "dev" if b < train_frac + dev_frac else "eval"].append(r)
    return _save(root, "voxpopuli", out)


# ----------------------------------------------------------------------------
# LibriSpeech-PC (punctuated clean English replay)
# ----------------------------------------------------------------------------

# OpenSLR mirrors come and go (elda stopped answering and us.openslr.org has a bad certificate, Dec 2026),
# so try each in turn. magicdatatech redirects to the Hugging Face CDN: ~47 MB/s from a cloud box vs
# ~0.5 MB/s from www / trmal.
OPENSLR_MIRRORS = ("https://openslr.magicdatatech.com", "https://www.openslr.org", "https://openslr.trmal.net",
                   "https://openslr.elda.org")
LSPC_MANIFESTS = "/resources/145/manifests.tar.gz"
LIBRISPEECH = "/resources/12/{subset}.tar.gz"


def _fetch(path: str, dst: Path, mirrors=OPENSLR_MIRRORS, timeout: float = 60) -> Path:
    """Download mirror + path to dst. A stalled socket times out and the next mirror is tried."""
    import urllib.request

    if dst.exists():
        return dst
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_suffix(dst.suffix + ".part")
    errors = []
    for base in mirrors:
        url = base + path
        print(f"  downloading {url}", flush=True)
        try:
            with urllib.request.urlopen(url, timeout=timeout) as r, open(tmp, "wb") as f:
                total = int(r.headers.get("Content-Length") or 0)
                done, step = 0, 100 << 20
                while chunk := r.read(1 << 20):
                    f.write(chunk)
                    done += len(chunk)
                    if done % step < len(chunk):
                        print(f"    {done >> 20} / {total >> 20 or '?'} MB", flush=True)
            if total and tmp.stat().st_size != total:
                raise OSError(f"truncated: {tmp.stat().st_size} of {total} bytes")
            tmp.rename(dst)
            return dst
        except Exception as e:  # noqa: BLE001  (try the next mirror)
            errors.append(f"{base}: {e}")
            print(f"    failed ({e}); trying the next mirror", flush=True)
            tmp.unlink(missing_ok=True)
    raise RuntimeError("all mirrors failed:\n  " + "\n  ".join(errors))


def build_librispeech_pc(root: Path, train_subsets=("train-clean-100", "train-clean-360"),
                         dev_subset: str = "dev-clean", keep_archives: bool = False) -> dict[str, list[dict]]:
    """Clean native read speech with restored punctuation and case, for replay.

    LibriSpeech audio is already 16 kHz FLAC, so it is referenced in place.
    """
    raw = root / "raw"
    mtar = _fetch(LSPC_MANIFESTS, raw / "librispeech_pc_manifests.tar.gz")
    mdir = raw / "librispeech_pc"
    if not mdir.exists():
        with tarfile.open(mtar) as tf:
            tf.extractall(mdir, filter="data")
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for split, subsets in (("train", train_subsets), ("dev", (dev_subset,))):
        for sub in subsets:
            if not (raw / "LibriSpeech" / sub).exists():
                arc = _fetch(LIBRISPEECH.format(subset=sub), raw / f"{sub}.tar.gz")
                with tarfile.open(arc) as tf:
                    tf.extractall(raw, filter="data")  # -> raw/LibriSpeech/<sub>/...
                if not keep_archives:
                    arc.unlink()
            for r in M.read_jsonl(mdir / f"{sub}.json"):
                text = M.clean_text(r["text"])
                if not text or not M.MIN_SEC <= r["duration"] <= M.MAX_SEC:
                    continue
                spk = r["audio_filepath"].split("/")[1]
                out[split].append(M.row(Path("raw/LibriSpeech") / r["audio_filepath"], text, r["duration"],
                                        f"librispeech:{spk}", "librispeech_pc", "native"))
    return _save(root, "librispeech_pc", out)


# ----------------------------------------------------------------------------
# Speech Accent Archive (held out: dev + eval speakers, never train)
# ----------------------------------------------------------------------------

SAA_TEXT = ("Please call Stella. Ask her to bring these things with her from the store: six spoons of fresh "
            "snow peas, five thick slabs of blue cheese, and maybe a snack for her brother Bob. We also need "
            "a small plastic snake and a big toy frog for the kids. She can scoop these things into three red "
            "bags, and we will go meet her Wednesday at the train station.")
SAA_GROUPS = {
    "arabic": {"arabic"},
    "nigerian": {"yoruba", "igbo", "hausa", "nigerian pidgin", "pidgin", "edo", "ibibio", "efik", "urhobo",
                 "ijaw", "tiv", "fulfulde", "kanuri", "nupe", "igala", "idoma"},
    "spanish": {"spanish", "catalan", "basque", "galician"},
    "eastern_european": {"russian", "ukrainian", "polish", "romanian", "bulgarian", "lithuanian", "latvian",
                         "estonian", "czech", "slovak", "hungarian", "serbian", "croatian", "bosnian",
                         "macedonian", "belarusan", "belarusian", "slovenian", "albanian", "moldovan"},
}


def build_saa(root: Path, saa_dir: Path) -> dict[str, list[dict]]:
    """Speech Accent Archive (Kaggle ``rtatman/speech-accent-archive``), held out: half the speakers dev, half eval.

    Every speaker reads the same ~25 s paragraph. Nigerian = a Nigerian L1, or
    born in Nigeria. Never used for training (and the paragraph is checked to
    be absent from training text by ``mix``).
    """
    saa_dir = Path(saa_dir)
    with (saa_dir / "speakers_all.csv").open(newline="") as fh:
        rows = list(csv.DictReader(fh))
    group_of = {l: g for g, ls in SAA_GROUPS.items() for l in ls}
    clips = {p.stem: p for p in saa_dir.rglob("*.mp3")}
    out = []
    for r in rows:
        lang = (r.get("native_language") or "").strip().lower()
        g = group_of.get(lang)
        if not g and "nigeria" in (r.get("birthplace", "") + r.get("country", "")).lower():
            g = "nigerian"
        src = clips.get((r.get("filename") or "").strip())
        if not g or src is None:
            continue
        rel = Path("audio/saa") / f"{src.stem}.flac"
        d = M.convert(str(src), root / rel, max_sec=60.0)  # the paragraph runs ~20-40 s
        if d:
            out.append(M.row(rel, SAA_TEXT, d, f"saa:{r.get('speakerid') or src.stem}", "saa", g, l1=lang))
    return _save(root, "saa", _dev_eval_by_speaker(out, "saa"))


# ----------------------------------------------------------------------------
# AMI Meetings, ihm (close-talk headset mics): conversational English, CC BY 4.0
# ----------------------------------------------------------------------------

AMI_REPO = "edinburghcstr/ami"
_AMI_SPLITS = {"train": "train", "validation": "dev", "test": "eval"}
# Backchannels and hesitations. Dictation should drop them, so they come out of the targets (the
# audio keeps them); a segment that was only fillers is dropped.
AMI_FILLERS = {"um", "uh", "umm", "uhm", "hmm", "mm", "mmm", "mm-hmm", "uh-huh", "huh", "er", "erm", "ah", "eh"}
_AMI_I = re.compile(r"\bi(?=$|\s|')")  # "i", "i'm", "i've": lower-cased AMI text loses the pronoun's capital


def ami_text(raw: str, min_words: int = 2) -> str | None:
    """AMI's ALL-CAPS, unpunctuated transcript -> lower case without fillers ("I" restored), or None.

    The result is what ``train/repunctuate.py`` projects the base model's casing and punctuation onto
    (kept as ``text_orig``); until then the row's ``text`` is the sentence-cased fallback.
    """
    words = [w for w in raw.lower().split() if w.strip(".,?!") not in AMI_FILLERS]
    if len(words) < min_words:
        return None
    return M.clean_text(_AMI_I.sub("I", " ".join(words)))


def _ami_rows(meta: list[dict], min_words: int) -> list[dict]:
    from yappy.tier1.punct import project

    rows = []
    for r in meta:
        text = ami_text(r["text"] or "", min_words)
        if not text or not M.MIN_SEC <= r["end_time"] - r["begin_time"] <= M.MAX_SEC:
            continue
        rows.append(M.row(Path("audio/ami") / f"{r['audio_id']}.flac", project(text, "")[0], 0.0,
                          f"ami:{r['speaker_id']}", "ami", "conversational", text_orig=text,
                          meeting=r["meeting_id"], _loc=r["_loc"], _sec=r["end_time"] - r["begin_time"]))
    return rows


def build_ami(root: Path, train_hours: float = 0.0, per_speaker: int = 400, min_words: int = 2,
              shards: list[str] | None = None) -> dict[str, list[dict]]:
    """AMI ihm from the Hub parquet: official train / validation (dev) / test (eval) meetings.

    Reads the text columns first, then only the row groups holding the chosen segments (like
    VoxPopuli), so ``train_hours`` (0 = everything, ~80 h) bounds the download. AMI's ASR partition
    keeps speakers apart; any speaker still shared is dropped from train (and from dev, vs eval).
    Run ``train/repunctuate.py --manifests ami_train.jsonl ami_dev.jsonl`` on the GPU box afterwards
    so the targets carry Parakeet's casing and punctuation.
    """
    import pyarrow.parquet as pq
    from huggingface_hub import HfFileSystem

    fs = HfFileSystem()
    shards = shards if shards is not None else sorted(fs.glob(f"datasets/{AMI_REPO}/ihm/*.parquet"))
    meta: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for si, s in enumerate(shards):
        split = _AMI_SPLITS.get(Path(s).name.split("-")[0])
        if split is None:
            continue
        pf = pq.ParquetFile(fs.open(s))
        cols = ["meeting_id", "audio_id", "text", "begin_time", "end_time", "speaker_id"]
        for rg in range(pf.metadata.num_row_groups):
            meta[split] += [r | {"_loc": (si, rg)} for r in pf.read_row_group(rg, columns=cols).to_pylist()]
    chosen: dict[str, list[dict]] = {}
    for split, rs in meta.items():
        rows = M.cap_per_speaker(_ami_rows(rs, min_words), per_speaker) if split == "train" else _ami_rows(rs, min_words)
        if split == "train" and train_hours:
            rows.sort(key=lambda r: M.bucket(r["audio_filepath"]))
            keep, h = [], 0.0
            for r in rows:
                if h >= train_hours:
                    break
                keep.append(r)
                h += r["_sec"] / 3600
            rows = keep
        chosen[split] = rows
    want: dict[tuple, dict[str, tuple[str, dict]]] = {}
    for split, rows in chosen.items():
        for r in rows:
            r.pop("_sec")
            want.setdefault(r.pop("_loc"), {})[Path(r["audio_filepath"]).stem] = (split, r)
    out: dict[str, list[dict]] = {"train": [], "dev": [], "eval": []}
    for (si, rg), by_id in sorted(want.items()):
        for x in pq.ParquetFile(fs.open(shards[si])).read_row_group(rg, columns=["audio_id", "audio"]).to_pylist():
            hit = by_id.get(x["audio_id"])
            if hit is None:
                continue
            split, r = hit
            try:
                d = M.convert(x["audio"]["bytes"], root / r["audio_filepath"])
            except Exception as e:  # noqa: BLE001  (one undecodable segment must not sink the build)
                print(f"  skip {x['audio_id']}: {e}", flush=True)
                d = None
            if d:
                out[split].append({**r, "duration": round(d, 3)})
    eval_spk = {r["speaker"] for r in out["eval"]}
    out["dev"] = [r for r in out["dev"] if r["speaker"] not in eval_spk]
    held = eval_spk | {r["speaker"] for r in out["dev"]}
    shared = [r for r in out["train"] if r["speaker"] in held]
    if shared:
        print(f"  ami: {len(shared)} train segments share a speaker with dev/test; dropped", flush=True)
        out["train"] = [r for r in out["train"] if r["speaker"] not in held]
    return _save(root, "ami", out)
