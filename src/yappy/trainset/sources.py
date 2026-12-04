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
  voxpopuli_en    other_l2 (european; full English train)  train only, budgeted by hours
  commonvoice     ... also other_l2 by region (south_asian, african, east_asian, european)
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

from yappy.trainset import manifest as M

# ----------------------------------------------------------------------------
# Licences (of the audio AND transcripts a source contributes)
# ----------------------------------------------------------------------------

CC0, CC_BY, APACHE = "CC0 1.0", "CC BY 4.0", "Apache-2.0"
CC_BY_SA = "CC BY-SA 4.0"
# What a release that can ship in a product may train on: licences that allow commercial use. ShareAlike
# (CC BY-SA) is allowed, but then the weights must be released under CC BY-SA 4.0 too (``weights_licence``).
# Non-commercial (NC) and no-derivatives (ND) licences are never allowed.
SHAREALIKE = frozenset({CC_BY_SA})
COMMERCIAL_OK = frozenset({CC0, CC_BY, APACHE, "CC BY 3.0", *SHAREALIKE})
APPLE_TTS = "macOS system voices (Apple licence: personal, non-commercial use)"
LICENSES = {
    "afrispeech": "CC BY-NC-SA 4.0",
    "commonvoice": CC0,
    "l2arctic": "CC BY-NC 4.0",
    "voxpopuli": CC0,
    "voxpopuli_en": CC0,  # the full English train set (European Parliament)
    "librispeech_pc": CC_BY,  # LibriSpeech audio + LibriSpeech-PC punctuated manifests
    "saa": "CC BY-NC-SA 2.0",
    "ami": CC_BY,
    "commands_tts": APPLE_TTS,
    "commands_splice": APPLE_TTS,  # bank commands are TTS too; the spliced speech adds its own licence
    "commands_kokoro": APACHE,  # Kokoro-82M (hexgrad/Kokoro-82M)
    "commands_kokoro_splice": APACHE,  # + the spliced speech's licence
}
try:  # more non-native English from Hugging Face and MDC (yappy.trainset.extras)
    from yappy.trainset.extras import licences as _extra_licences

    LICENSES |= _extra_licences()
except ImportError:  # pragma: no cover
    pass
COMMAND_TTS_SOURCES = ("commands_tts", "commands_kokoro")
COMMAND_SPLICE_SOURCES = ("commands_splice", "commands_kokoro_splice")
# Speaker-id prefix -> source, for spliced command clips (they carry the real speech's speaker).
SPEAKER_SOURCE = {"afrispeech": "afrispeech", "cv": "commonvoice", "l2arctic": "l2arctic",
                  "voxpopuli": "voxpopuli", "voxpopuli_en": "voxpopuli_en", "librispeech": "librispeech_pc", "saa": "saa",
                  "ami": "ami"}


def row_licenses(r: dict) -> list[str]:
    """Every licence a manifest row is bound by (unknown sources say so, and are not commercial-clean)."""
    out = [LICENSES.get(r["source"], f"unknown ({r['source']})")]
    if r["source"] in COMMAND_SPLICE_SOURCES:
        under = SPEAKER_SOURCE.get(str(r.get("speaker", "")).split(":")[0])
        out.append(LICENSES[under] if under else f"unknown speech ({r.get('speaker')})")
    return out


def commercial_ok(r: dict) -> bool:
    return all(l in COMMERCIAL_OK for l in row_licenses(r))


def weights_licence(licences) -> str:
    """The licence the trained weights must carry, given the training data's licences."""
    return CC_BY_SA if set(licences) & SHAREALIKE else CC_BY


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


def _convert_all(root: Path, jobs: list[tuple], workers: int, desc: str, tries: int = 4) -> list[float | None]:
    """Converted clips are skipped on a retry, so a pool killed part-way (Colab's out-of-memory killer
    takes one worker and breaks the pool) costs a restart, not the step. Retries use fewer workers."""
    from concurrent.futures.process import BrokenProcessPool

    for i in range(tries):
        try:
            return M.parallel_map(partial(_convert_job, root=root), jobs, workers, desc)
        except BrokenProcessPool:
            if i == tries - 1:
                raise
            workers = max(2, workers // 2)
            print(f"  {desc}: a worker was killed (out of memory?); resuming with {workers} workers", flush=True)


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


# Accented English outside the four target accents: kept as ``other_l2`` with a region label, so the
# release can be balanced across regions (and mix_report.json shows each). Checked only when
# ``cv_group`` found no target accent; Common Voice's coarse buckets ("indian", "african",
# "hongkong", ...) and its free-text labels both match.
CV_REGIONS = {
    "south_asian": r"india|pakistan|sri lanka|bangladesh|nepal|south asia",
    "african": r"africa|kenya|zimbabwe|namibia|uganda|tanzania|zambia|ethiopia|cameroon|botswana|malawi|rwanda",
    "east_asian": r"philippin|filipino|hong ?kong|singapore|malaysia|china|chinese|japan|korea|vietnam|thai|indonesia",
    "european": r"german|french|france|italian|italy|dutch|netherlands|swed|norw|danish|denmark|finnish|finland|"
                r"portug|greek|greece|swiss|austria|belgi|turk",
}
CV_AVG_SEC = 5.3  # when a release has no clip_durations.tsv


def cv_region(accents: str) -> str | None:
    a = accents.strip().lower()
    return next((k for k, rx in CV_REGIONS.items() if re.search(rx, a)), None)


def cv_classify(accents: str) -> tuple[str, str | None] | None:
    """(group, accent label) for a Common Voice accent field, or None to skip the clip."""
    g = cv_group(accents)
    if g == "nigerian":
        return g, cv_accent(accents)
    if g:
        return g, None
    region = cv_region(accents) if accents.strip() else None
    return ("other_l2", region) if region else None


def _budget_key(r: dict) -> str:
    return f"other_l2:{r['accent']}" if r["group"] == "other_l2" else r["group"]


def cv_pick(rows: list[dict], cv_dir: Path, durations: dict[str, float] | None = None,
            budgets: dict[str, float | None] | None = None, max_per_speaker: int = 200,
            native_per_speaker: int = 20, eval_frac: float = 0.10, dev_frac: float = 0.05) -> dict[str, list[dict]]:
    """Choose Common Voice clips (no audio needed): accent filter, per-speaker caps, our own speaker
    split, then hour budgets on the training side.

    ``budgets`` maps a group ("nigerian", "native", ...) or an other-L2 region ("other_l2:south_asian")
    to training hours; a missing key or None keeps everything. Durations come from CV's
    clip_durations.tsv when present (else ~5.3 s a clip), so the budget is met before anything is
    downloaded or converted. Other-L2 and native speakers get no eval split (their held-out speakers
    are added to train): the release only evaluates the target accents.
    """
    cols = list(rows[0]) if rows else []
    c_acc = [c for c in cols if c in ("accents", "accent")]
    picked, groups, west = [], Counter(), {}
    for r in rows:
        hit = next((x for c in c_acc if (x := cv_classify(r.get(c) or ""))), None)
        if not hit:
            continue
        g, label = hit
        text = M.clean_text(r["sentence"])
        if not text:
            continue
        groups[g if g != "other_l2" else f"other_l2:{label}"] += 1
        if g == "nigerian":
            west.setdefault(label, set()).add(r["client_id"])
        sec = (durations or {}).get(r["path"], CV_AVG_SEC)
        picked.append(M.row(Path("audio/commonvoice") / (Path(r["path"]).stem + ".flac"), text, sec,
                            f"cv:{r['client_id']}", "commonvoice", g, src=str(Path(cv_dir) / "clips" / r["path"]),
                            **({"accent": label} if label else {})))
    print(f"  commonvoice candidates: {dict(sorted(groups.items()))}", flush=True)
    print(f"  commonvoice west african speakers: {({k: len(v) for k, v in sorted(west.items())})}", flush=True)
    native = [r for r in picked if r["group"] == "native"]
    accented = [r for r in picked if r["group"] != "native"]
    picked = M.cap_per_speaker(accented, max_per_speaker) + M.cap_per_speaker(native, native_per_speaker)
    splits = M.speaker_split(picked, eval_frac, dev_frac)
    # Native and other-L2 speakers have no eval here (EdAcc's native group and the target accents do).
    splits["train"] += [r for r in splits["eval"] if r["group"] in ("native", "other_l2")]
    splits["eval"] = [r for r in splits["eval"] if r["group"] not in ("native", "other_l2")]
    if budgets:
        train, by_key = [], {}
        for r in splits["train"]:
            by_key.setdefault(_budget_key(r), []).append(r)
        for key, rs in sorted(by_key.items()):
            cap = budgets.get(key)
            if cap is None:
                train += rs
                continue
            rs.sort(key=lambda r: M.bucket(r["audio_filepath"], "cv-budget"))
            h = 0.0
            for r in rs:
                if h >= cap:
                    break
                train.append(r)
                h += r["duration"] / 3600
        splits["train"] = train
    for split, rs in splits.items():
        print(f"  commonvoice {split} picked: {M.summary(rs)}", flush=True)
    return splits


def read_cv(cv_dir: Path, tsv: str = "validated.tsv") -> tuple[list[dict], dict[str, float]]:
    """Rows of a Common Voice tsv, and clip durations (seconds) if the release has clip_durations.tsv."""
    cv_dir = Path(cv_dir)
    with (cv_dir / tsv).open(newline="") as fh:
        rows = list(csv.DictReader(fh, delimiter="\t", quoting=csv.QUOTE_NONE))
    durations = {}
    dur = cv_dir / "clip_durations.tsv"
    if dur.exists():
        with dur.open(newline="") as fh:
            for d in csv.DictReader(fh, delimiter="\t", quoting=csv.QUOTE_NONE):
                durations[d["clip"]] = float(d.get("duration[ms]") or d.get("duration") or 0) / 1000
    return rows, durations


def build_commonvoice(root: Path, cv_dir: Path, workers: int = 8, tsv: str = "validated.tsv",
                      max_per_speaker: int = 200, native_per_speaker: int = 20,
                      eval_frac: float = 0.10, dev_frac: float = 0.05,
                      budgets: dict[str, float | None] | None = None) -> dict[str, list[dict]]:
    """Accented English from a local Common Voice English release (``<cv_dir>/{validated.tsv, clips/}``).

    Our own speaker-hash split (not CV's), so every accent group gets held-out
    speakers. Prolific speakers are capped so no single voice dominates a group. Only the clips
    ``cv_pick`` chooses are converted; a clip missing from ``clips/`` is skipped.
    """
    rows, durations = read_cv(cv_dir, tsv)
    splits = cv_pick(rows, cv_dir, durations, budgets, max_per_speaker, native_per_speaker, eval_frac, dev_frac)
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


def build_voxpopuli_full(root: Path, hours: float = 250.0, per_speaker: int = 150, min_words: int = 4,
                         words_per_sec: float = 3.5, workers: int = 8,
                         shards: list[str] | None = None) -> dict[str, list[dict]]:
    """Full VoxPopuli English train set (CC0): ~500 h of European Parliament speeches, mostly by
    non-native European speakers. Train only, as ``other_l2`` with accent ``european`` (no per-speaker
    accent labels exist). Cased, punctuated ``raw_text``: no repunctuation needed.

    Whole row groups are taken in hash order until ``hours`` (estimated from word counts) is met,
    so the download is about ``hours`` / 500 of the 90 GB. ``per_speaker`` caps one MEP's clips.
    Rows without a speaker id are dropped (speaker-disjointness can't be checked for them); MEPs
    shared with the en_accented dev / eval speakers are removed from training by ``mix``.
    """
    from concurrent.futures import ThreadPoolExecutor

    import pyarrow.parquet as pq
    from huggingface_hub import HfFileSystem

    fs = HfFileSystem()
    shards = shards if shards is not None else sorted(fs.glob("datasets/facebook/voxpopuli/en/train-*.parquet"))

    def meta(si):
        pf = pq.ParquetFile(fs.open(shards[si]))
        return [((si, rg), pf.read_row_group(rg, columns=["audio_id", "raw_text", "speaker_id"]).to_pylist())
                for rg in range(pf.metadata.num_row_groups)]

    with ThreadPoolExecutor(workers) as ex:
        groups = [g for gs in ex.map(meta, range(len(shards))) for g in gs]
    groups.sort(key=lambda g: M.bucket(f"vp-rg:{Path(shards[g[0][0]]).name}:{g[0][1]}"))
    per_spk: Counter = Counter()
    want: dict[tuple, dict[str, dict]] = {}
    est = 0.0
    for loc, recs in groups:
        if est >= hours:
            break
        for r in recs:
            spk, text = str(r["speaker_id"] or ""), " ".join((r["raw_text"] or "").split())
            if spk in ("", "None") or len(text.split()) < min_words or per_spk[spk] >= per_speaker:
                continue
            per_spk[spk] += 1
            est += len(text.split()) / words_per_sec / 3600
            want.setdefault(loc, {})[r["audio_id"]] = M.row(
                Path("audio/voxpopuli_en") / f"{r['audio_id']}.flac", text, 0.0, f"voxpopuli:{spk}",
                "voxpopuli_en", "other_l2", accent="european")
    print(f"  voxpopuli_en: {sum(map(len, want.values()))} clips from {len(want)} row groups, ~{est:.0f} h "
          f"estimated, {len(per_spk)} speakers", flush=True)

    def convert(item):
        (si, rg), by_id = item
        out = []
        t = pq.ParquetFile(fs.open(shards[si])).read_row_group(rg, columns=["audio_id", "audio"])
        ids = t.column("audio_id").to_pylist()
        audio = t.column("audio")
        del t
        for k, aid in enumerate(ids):
            r = by_id.get(aid)
            if r is None:
                continue
            try:
                d = M.convert(audio[k].as_py()["bytes"], root / r["audio_filepath"])
            except Exception as e:  # noqa: BLE001
                print(f"  skip {aid}: {e}", flush=True)
                d = None
            if d:
                out.append({**r, "duration": round(d, 3)})
        return out

    # Each thread holds a ~430 MB row group: 3 at a time keeps this step to ~3 GB.
    with ThreadPoolExecutor(min(workers, 3)) as ex:
        rows = [r for rs in ex.map(convert, sorted(want.items())) for r in rs]
    return _save(root, "voxpopuli_en", {"train": rows, "dev": [], "eval": []})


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
# Spelled-out acronyms ("l. c. d.", "t. v.", "l. e. d. s") -> "LCD", "TV", "LEDs", as Parakeet writes them.
_AMI_ACRONYM = re.compile(r"(?<![a-z'])((?:[a-z]\. ?){2,})(s\b)?")
# False starts: a lone letter (not "a" or "I") or "th" is a word cut off mid-way ("we d we just need").
_AMI_FRAGMENTS = {*"bcdefghjklmnopqrstuvwxyz", "th"}


def ami_text(raw: str, min_words: int = 2) -> str | None:
    """AMI's ALL-CAPS, unpunctuated transcript -> lower case without fillers or false starts ("I" and
    acronyms restored), or None.

    The result is what ``python -m yappy.trainset.repunct`` projects the base model's casing and punctuation onto
    (kept as ``text_orig``); until then the row's ``text`` is the sentence-cased fallback.
    """
    text = _AMI_ACRONYM.sub(lambda m: re.sub(r"[^a-z]", "", m.group(1)).upper() + (m.group(2) or "") + " ",
                            raw.lower())
    words = [w for w in text.split() if w.strip(".,?!") not in AMI_FILLERS | _AMI_FRAGMENTS]
    if len(words) < min_words:
        return None
    return M.clean_text(_AMI_I.sub("I", " ".join(words)))


def _ami_rows(meta: list[dict], min_words: int) -> list[dict]:
    from yappy.trainset.punct import project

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
    Run ``python -m yappy.trainset.repunct --manifests ami_train.jsonl ami_dev.jsonl`` on the GPU box afterwards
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
