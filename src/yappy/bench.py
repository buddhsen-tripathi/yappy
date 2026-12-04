"""ASR bake-off: accented WER, short clips, commands, latency and memory.

    uv run yappy-bench                          # full roster, default sizes
    uv run yappy-bench --models whisper-base --per-group 20 --short-per-group 10   # smoke test

Memory rules (16 GB machine): the parent process only coordinates. Data
preparation and every model run in their own subprocess, one at a time, so at
most one model is ever loaded.

Eval sets
  accented  EdAcc clips with 4+ content words, per accent group (all speakers held out)
  short     EdAcc clips with 1-4 content words (error rates spike on short clips)
  commands  synthetic `say` clips (see data/commands_synth.py): parser + wake word only
  extra     optional: held-out training-set manifests (--eval-manifest data/trainset/eval_*.jsonl), e.g.
            AfriSpeech NG test, L2-ARCTIC held-out Arabic speakers, Speech Accent Archive

Local exports run like any model: --models parakeet-coreml:exports/yappy-0.1-beta-coreml

Public benchmarks (``--public``): EdAcc, LibriSpeech test-clean / test-other, AMI ihm test, FLEURS
en_us test and the Yappy Command Suite, plus bundle size, memory and latency. Writes
results/<run>/public_report.md, a leaderboard ready for README.md and docs/MODEL_CARD.md:

    uv run yappy-bench --public --models parakeet-coreml:exports/yappy-0.1-beta-coreml parakeet-tdt-0.6b-v3
    uv run yappy-bench --public --public-limit 200 --public-sets librispeech_clean ami   # quick subset
    uv run yappy-bench public-report results/<run>                                       # re-render
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pickle
import re
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime
from pathlib import Path

CACHE = Path("data/cache")
RESULTS = Path("results")
LATENCY_BINS = {"~1s": (0.5, 2.0), "~5s": (3.5, 6.5), "~15s": (12.0, 18.0)}


# ----------------------------------------------------------------------------
# Data (prepared in a subprocess, cached as pickles)
# ----------------------------------------------------------------------------


def _cache_path(kind: str, n: int) -> Path:
    return CACHE / f"edacc_{kind}_{n}.pkl"


def _extra_cache(manifests: list[Path], n: int) -> Path:
    key = hashlib.sha1("|".join(sorted(str(Path(m).resolve()) for m in manifests)).encode()).hexdigest()[:10]
    return CACHE / f"extra_{key}_{n}.pkl"


def prepare(per_group: int, short_per_group: int, manifests: list[Path] = (), extra_per_group: int = 150) -> None:
    from yappy.evalsets import commands_synth, edacc

    CACHE.mkdir(parents=True, exist_ok=True)
    p = _cache_path("accented", per_group)
    if not p.exists():
        p.write_bytes(pickle.dumps(edacc.load(per_group=per_group, min_words=4)))
    p = _cache_path("short", short_per_group)
    if not p.exists():
        p.write_bytes(pickle.dumps(edacc.load(per_group=short_per_group, min_words=1, max_words=4, max_sec=6)))
    commands_synth.load()
    if manifests:
        from yappy.evalsets import manifest_eval

        p = _extra_cache(manifests, extra_per_group)
        if not p.exists():
            p.write_bytes(pickle.dumps(manifest_eval.load(manifests, extra_per_group)))


def _safe(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("_")


# ----------------------------------------------------------------------------
# Worker: one model, one process
# ----------------------------------------------------------------------------


def _norm_arg(s: str) -> str:
    return re.sub(r"[^a-z0-9 ]", "", s.lower()).strip()


def _actions_match(got: list[tuple[str, str]], want: list[list[str]]) -> bool:
    from rapidfuzz import fuzz

    if [k for k, _ in got] != [k for k, _ in want]:
        return False
    for (_, a), (_, b) in zip(got, want):
        a, b = _norm_arg(a), _norm_arg(b)
        if a != b and fuzz.ratio(a, b) < 85:
            return False
    return True


def _wired_mb() -> float:
    out = subprocess.run(["vm_stat"], capture_output=True, text=True).stdout
    page = int(re.search(r"page size of (\d+)", out).group(1))
    return int(re.search(r"Pages wired down:\s+(\d+)", out).group(1)) * page / 1e6


def _load_and_probe(model_name: str, cmds: list[dict]):
    """Load the model and measure what it adds: (model, first-call seconds, memory dict, supports_boost)."""
    import numpy as np

    from yappy import asr
    from yappy.audio import load_file
    from yappy.boosting import APP_KEYTERMS
    from yappy.memstat import footprint_mb, peak_footprint_mb

    runtime_mb, wired0 = footprint_mb(), _wired_mb()
    model = asr.get(model_name)
    probe = np.concatenate([load_file(c["path"]) for c in cmds[:8]])[: 15 * 16000]
    t0 = time.perf_counter()
    model.transcribe(probe)  # load weights, compile
    load_s = time.perf_counter() - t0
    boost = getattr(model, "supports_boost", True)
    for _ in range(2):
        model.transcribe(probe, APP_KEYTERMS if boost else None, english_only=True)
    time.sleep(0.5)
    model_process_mb = peak_footprint_mb() - runtime_mb
    wired_delta_mb = _wired_mb() - wired0
    # Neural Engine weights are wired by the kernel and not charged to this process.
    # MLX/Metal buffers are already in the footprint (their wired pages would double count).
    uses_ane = isinstance(model, asr.ParakeetCoreML)
    est_model_mb = model_process_mb + (max(0.0, wired_delta_mb) if uses_ane else 0.0)
    print(f"  {model_name}: model ~{est_model_mb:.0f} MB (process +{model_process_mb:.0f}, "
          f"wired +{wired_delta_mb:.0f}, runtime {runtime_mb:.0f})", flush=True)
    mem = {"runtime_mb": runtime_mb, "model_process_mb": model_process_mb, "wired_delta_mb": wired_delta_mb,
           "uses_ane": uses_ane, "est_model_mb": est_model_mb}
    return model, load_s, mem, boost


def worker(model_name: str, per_group: int, short_per_group: int, out: Path, boost_wer: bool,
           manifests: list[Path] = (), extra_per_group: int = 150) -> None:
    from yappy.audio import load_file
    from yappy.boosting import APP_KEYTERMS
    from yappy.commands import route
    from yappy.evalsets import commands_synth
    from yappy.memstat import peak_footprint_mb
    from yappy.normalize import normalize

    # Import every runtime first, so the baseline is the same for all models
    # (coremltools pulls in torch: ~250 MB that a Swift app would not carry).
    import coremltools  # noqa: F401
    import mlx.core  # noqa: F401
    import parakeet_mlx  # noqa: F401

    cmds = commands_synth.load()

    # 1. Memory probe, before any eval data is loaded: model + a ~15 s clip.
    model, load_s, mem, boost = _load_and_probe(model_name, cmds)

    # 2. Eval sets.
    accented = pickle.loads(_cache_path("accented", per_group).read_bytes())
    short = pickle.loads(_cache_path("short", short_per_group).read_bytes())
    extra = pickle.loads(_extra_cache(manifests, extra_per_group).read_bytes()) if manifests else []

    def run_set(utts, keyterms=None, english_only=False):
        rows = []
        for i, u in enumerate(utts):
            t = time.perf_counter()
            tr = model.transcribe(u.audio, keyterms, english_only)
            ms = (time.perf_counter() - t) * 1000
            rows.append({"id": u.id, "group": u.group, "speaker": u.speaker, "source": u.l1, "sec": u.seconds, "ms": ms,
                         "ref": normalize(u.text), "hyp": normalize(tr.text)})
            if (i + 1) % 250 == 0:
                print(f"  {model_name}: {i + 1}/{len(utts)}", flush=True)
        return rows

    def run_commands(keyterms, english_only=False):
        rows = []
        for c in cmds:
            audio = load_file(c["path"])
            t = time.perf_counter()
            tr = model.transcribe(audio, keyterms, english_only)
            p = route(tr, audio)
            ms = (time.perf_counter() - t) * 1000
            got = [(a.kind.value, a.arg) for a in p.actions]
            rows.append({"accent": c["accent"], "say": c["say"], "want": c["actions"], "raw": tr.text,
                         "got": got, "ok": _actions_match(got, c["actions"]), "sec": len(audio) / 16000, "ms": ms})
        return rows

    result = {
        "model": model_name, "load_s": load_s, "mem": mem,
        "accented": run_set(accented),
        "short": run_set(short),
        "commands": run_commands(None),
        "commands_english": run_commands(None, english_only=True),
        "supports_boost": boost,
        "decoding": getattr(model, "decoding", None) or {},
    }
    if extra:
        result["extra"] = run_set(extra)
    if boost:
        result["commands_boost"] = run_commands(APP_KEYTERMS, english_only=True)
    if boost_wer and boost:
        # The shipping configuration: English-only + phrase boost, always on.
        result["accented_boost"] = run_set(accented, APP_KEYTERMS, english_only=True)
        result["short_boost"] = run_set(short, APP_KEYTERMS, english_only=True)
        if extra:
            result["extra_boost"] = run_set(extra, APP_KEYTERMS, english_only=True)
    result["peak_footprint_mb"] = peak_footprint_mb()
    out.write_text(json.dumps(result))
    print(f"  {model_name}: done. peak footprint {result['peak_footprint_mb']:.0f} MB (eval data included)", flush=True)


# ----------------------------------------------------------------------------
# Report
# ----------------------------------------------------------------------------


def _wer(rows) -> float:
    import jiwer

    pairs = [(r["ref"], r["hyp"]) for r in rows if r["ref"]]
    if not pairs:
        return float("nan")
    ref, hyp = zip(*pairs)
    return jiwer.wer(list(ref), list(hyp))


def _pct(x: float) -> str:
    return "n/a" if x != x else f"{x:.1%}"


def _p(values, q) -> float:
    import numpy as np

    return float(np.percentile(values, q)) if values else float("nan")


def report(run_dir: Path) -> str:
    from yappy import boosting

    results = [json.loads(p.read_text()) for p in sorted(run_dir.glob("*.json"))]
    if not results:
        return "no results"
    groups = sorted({r["group"] for m in results for r in m["accented"]})
    accented = [g for g in groups if g != "native_us_uk"]
    L: list[str] = [f"# ASR bake-off: {run_dir.name}", ""]

    def by_group(rows):
        d = defaultdict(list)
        for r in rows:
            d[r["group"]].append(r)
        return d

    # 1. Accented WER
    L += ["## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)", "",
          "| model | " + " | ".join(groups) + " | **accented avg** |", "|" + "---|" * (len(groups) + 2)]
    for m in results:
        bg = by_group(m["accented"])
        w = {g: _wer(bg[g]) for g in groups}
        avg = sum(w[g] for g in accented) / len(accented)
        L.append(f"| {m['model']} | " + " | ".join(_pct(w[g]) for g in groups) + f" | **{_pct(avg)}** |")
    m0 = results[0]
    spk = {g: len({r["speaker"] for r in by_group(m0["accented"])[g]}) for g in groups}
    n = {g: len(by_group(m0["accented"])[g]) for g in groups}
    L += ["", f"Clips per group: {n}. Speakers per group: {spk}.", ""]

    # 1b. Expanded held-out eval (training-set manifests)
    with_extra = [m for m in results if m.get("extra")]
    if with_extra:
        xg = sorted({r["group"] for m in with_extra for r in m["extra"]})
        L += ["## 1b. Expanded held-out eval (training-set manifests: speakers never trained on)", "",
              "| model | " + " | ".join(xg) + " | avg |", "|" + "---|" * (len(xg) + 2)]
        for m in with_extra:
            bg = by_group(m["extra"])
            w = {g: _wer(bg[g]) for g in xg}
            L.append(f"| {m['model']} | " + " | ".join(_pct(w[g]) for g in xg)
                     + f" | {_pct(sum(w.values()) / len(w))} |")
        m0x = with_extra[0]
        src = defaultdict(set)
        for r in m0x["extra"]:
            src[r["group"]].add(r.get("source", "?"))
        spk_x = {g: len({r["speaker"] for r in by_group(m0x["extra"])[g]}) for g in xg}
        L += ["", f"Speakers per group: {spk_x}. Sources: {dict((g, sorted(v)) for g, v in src.items())}.", ""]

    # 2. Short clips
    L += ["## 2. Short clips (1-4 words)", "",
          "| model | " + " | ".join(groups) + " | accented avg | exact match (accented) |", "|" + "---|" * (len(groups) + 3)]
    for m in results:
        bg = by_group(m["short"])
        w = {g: _wer(bg[g]) for g in groups}
        avg = sum(w[g] for g in accented) / len(accented)
        acc_rows = [r for r in m["short"] if r["group"] in accented and r["ref"]]
        exact = sum(r["ref"] == r["hyp"] for r in acc_rows) / max(1, len(acc_rows))
        L.append(f"| {m['model']} | " + " | ".join(_pct(w[g]) for g in groups) + f" | {_pct(avg)} | {_pct(exact)} |")
    L.append("")

    # 3. Commands, without and with decoding-time boosting
    def cmd_stats(rows):
        pos = [r for r in rows if r["want"]]
        neg = [r for r in rows if not r["want"]]
        wake = [r for r in pos if r["say"].lower().startswith("yappy")]
        wake_acc = [r for r in wake if not r["accent"].startswith("native")]
        nat = [r for r in rows if r["accent"].startswith("native")]
        oth = [r for r in rows if not r["accent"].startswith("native")]
        f = lambda rs: _pct(sum(r["ok"] for r in rs) / max(1, len(rs)))
        false_trig = sum(bool(r["got"]) for r in neg) / max(1, len(neg))
        return [f(rows), f(nat), f(oth), f(wake), f(wake_acc), _pct(false_trig)]

    L += ["## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)", "",
          "| model | boost | all correct | native voices | accented voices | \"Yappy …\" commands | "
          "\"Yappy …\" (accented voices) | false triggers on plain text |",
          "|---|---|---|---|---|---|---|---|"]
    for m in results:
        for key, label in (("commands", "off"), ("commands_english", "English-only"),
                           ("commands_boost", "**English-only + phrases**")):
            if key in m and not (key == "commands_boost" and m.get("supports_boost") is False):
                L.append(f"| {m['model']} | {label} | " + " | ".join(cmd_stats(m[key])) + " |")
    L += ["", "English-only = decoding-time penalty (-8.0 per character) on non-ASCII output, so the multilingual "
          "model can't switch language. Phrases = decoding-time boosting of \"Yappy\" "
          f"(+{boosting.WAKE_WEIGHT:g}) and the command phrases (+{boosting.COMMAND_WEIGHT:g}). "
          "Both live in `yappy/boosting.py`."]
    custom = [m for m in results if m.get("decoding")]
    for m in custom:
        d = m["decoding"]
        L += ["", f"{m['model']} ships its own decoding profile (`decoding.json`): \"Yappy\" "
              f"+{d.get('wake_weight', boosting.WAKE_WEIGHT):g}, command phrases "
              f"+{d.get('command_weight', boosting.COMMAND_WEIGHT):g}. Its \"English-only\" row is the "
              "same model with no phrase boost at all."]
    no_boost = [m["model"] for m in results if m.get("supports_boost") is False]
    if no_boost:
        L += ["", f"No phrase boosting for {', '.join(no_boost)}: parakeet-mlx's beam decoder adds the boost to "
              "the whole vocabulary and floods the output with \"yappy\". Boosting ships on the CoreML runner, "
              "which only re-ranks the joint's top-64 tokens."]
    L.append("")

    # 3b. Does boosting hurt normal dictation?
    boosted = [m for m in results if "accented_boost" in m and m.get("supports_boost") is not False]
    if boosted:
        L += ["## 3b. Dictation WER with the shipping decoding (English-only + phrases) always on", "",
              "| model | accented avg (off) | accented avg (on) | short-clip avg (off) | short-clip avg (on) "
              "| phantom \"yappy\" in dictation (off → on) |",
              "|---|---|---|---|---|---|"]
        for m in boosted:
            def avg(rows):
                bg = by_group(rows)
                return sum(_wer(bg[g]) for g in accented) / len(accented)
            phantom = lambda rows: sum("yappy" in r["hyp"].split() for r in rows)
            off_n = phantom(m["accented"] + m["short"])
            on_n = phantom(m["accented_boost"] + m["short_boost"])
            n_clips = len(m["accented"]) + len(m["short"])
            L.append(f"| {m['model']} | {_pct(avg(m['accented']))} | {_pct(avg(m['accented_boost']))} | "
                     f"{_pct(avg(m['short']))} | {_pct(avg(m['short_boost']))} | {off_n} → {on_n} of {n_clips} clips |")
        L.append("")

    # 4. Latency and memory
    L += ["## 4. Latency (full-clip transcription, ms) and memory", "",
          "| model | " + " | ".join(f"{b} p50 / p99" for b in LATENCY_BINS)
          + " | **model memory (est.)** | process | Neural Engine wired | first call |",
          "|" + "---|" * (len(LATENCY_BINS) + 5)]
    for m in results:
        rows = m["accented"] + m["short"] + m["commands"]
        cells = []
        for lo, hi in LATENCY_BINS.values():
            ms = [r["ms"] for r in rows if lo <= r["sec"] <= hi]
            cells.append(f"{_p(ms, 50):.0f} / {_p(ms, 99):.0f} (n={len(ms)})" if ms else "n/a")
        mem = m.get("mem")
        if mem:
            ane = f"+{mem['wired_delta_mb']:.0f} MB" if mem["uses_ane"] else "n/a (in process)"
            mcells = f"**{mem['est_model_mb']:.0f} MB** | +{mem['model_process_mb']:.0f} MB | {ane}"
        else:
            mcells = f"n/a | RSS {m.get('peak_rss_mb', 0):.0f} MB | MLX {m.get('peak_mlx_mb', 0):.0f} MB"
        L.append(f"| {m['model']} | " + " | ".join(cells) + f" | {mcells} | {m['load_s']:.1f}s |")
    runtime = next((m["mem"]["runtime_mb"] for m in results if m.get("mem")), None)
    L += ["", "Latency: offline transcription of the whole clip after it ends; streaming would commit sooner. "
          "The CoreML runner decodes in Python, so a Swift decoder loop would be faster still.",
          "Model memory = physical footprint the model adds to the process (macOS's \"Memory\" column) "
          "+ for CoreML, the kernel-wired memory the Neural Engine takes when the model loads "
          "(not charged to the process; measured system-wide, so it carries a little noise)."
          + (f" Not included: the Python runtime itself ({runtime:.0f} MB, mostly torch pulled in "
             "by coremltools), which a Swift app does not carry." if runtime else ""), ""]

    md = "\n".join(L) + "\n"
    (run_dir / "report.md").write_text(md)
    return md


# ----------------------------------------------------------------------------
# Public benchmarks (--public)
# ----------------------------------------------------------------------------

PUBLIC_DIR = "public"  # per-model JSON lives in results/<run>/public/, apart from the bake-off's


def public_prepare(sets: list[str], limit: int | None) -> None:
    """Materialize every public set (subprocess: decoding and resampling stay out of the coordinator)."""
    from yappy.evalsets import commands_synth, public_benchmarks as PB

    for name in sets:
        PB.materialize(name, PB.ROOT, limit)
    commands_synth.load()


def bundle_mb(model) -> float | None:
    """On-disk size of the model's weights folder: a local export, or the Hugging Face cache snapshot."""
    from yappy import asr

    root = getattr(model, "root", None)
    if root is None and isinstance(model, asr.ParakeetCoreML):
        root = _hf_snapshot(asr.COREML_REPO)
    if root is None:
        repo = getattr(model, "repo", None)
        if repo:
            root = Path(repo) if Path(repo).exists() else _hf_snapshot(repo)
    return dir_mb(Path(root)) if root and Path(root).exists() else None


def _hf_snapshot(repo: str) -> Path | None:
    try:
        from huggingface_hub import snapshot_download

        return Path(snapshot_download(repo, local_files_only=True))
    except Exception:  # noqa: BLE001  (not cached: size unknown)
        return None


def dir_mb(root: Path) -> float:
    """Total size in MB, following symlinks (HF cache snapshots) and counting each file once."""
    seen, total = set(), 0
    for p in Path(root).rglob("*"):
        if p.is_file():
            real = p.resolve()
            if real not in seen:
                seen.add(real)
                total += real.stat().st_size
    return total / 1e6


def latency_table(rows: list[dict]) -> dict[str, dict]:
    """p50 / p99 transcription time (ms) per clip-length bucket (``LATENCY_BINS``)."""
    out = {}
    for name, (lo, hi) in LATENCY_BINS.items():
        ms = [r["ms"] for r in rows if lo <= r["sec"] <= hi]
        out[name] = {"p50": _p(ms, 50), "p99": _p(ms, 99), "n": len(ms)}
    return out


def command_summary(rows: list[dict]) -> dict:
    """Command Suite scores: everything, wake-word commands, trailing commands, false triggers on plain text."""
    pos = [r for r in rows if r["want"]]
    neg = [r for r in rows if not r["want"]]
    wake = [r for r in pos if r["say"].lower().startswith("yappy")]
    trailing = [r for r in pos if not r["say"].lower().startswith("yappy")]
    rate = lambda rs: sum(r["ok"] for r in rs) / len(rs) if rs else float("nan")
    return {"all": rate(rows), "wake": rate(wake), "trailing": rate(trailing),
            "false_triggers": sum(bool(r["got"]) for r in neg) / len(neg) if neg else float("nan"),
            "n": len(rows), "n_wake": len(wake), "n_trailing": len(trailing), "n_negative": len(neg)}


def public_worker(model_name: str, sets: list[str], limit: int | None, out: Path, boost_wer: bool) -> None:
    """One model, one process: every public set, the Command Suite, memory, size and latency."""
    from yappy.audio import load_file
    from yappy.boosting import APP_KEYTERMS
    from yappy.commands import route
    from yappy.evalsets import commands_synth, public_benchmarks as PB
    from yappy.memstat import peak_footprint_mb
    from yappy.normalize import normalize

    import coremltools  # noqa: F401  (same runtime baseline for every model, as in the bake-off)
    import mlx.core  # noqa: F401
    import parakeet_mlx  # noqa: F401

    cmds = commands_synth.load()
    model, load_s, mem, boost = _load_and_probe(model_name, cmds)
    shipping = (APP_KEYTERMS if boost else None, True)  # the app's decoding: English-only + phrases

    def run_set(rows, keyterms=None, english_only=False):
        res = []
        for i, r in enumerate(rows):
            audio = load_file(r["path"])
            t = time.perf_counter()
            tr = model.transcribe(audio, keyterms, english_only)
            ms = (time.perf_counter() - t) * 1000
            res.append({"id": r["id"], "group": r.get("group", ""), "speaker": r.get("speaker", ""),
                        "sec": len(audio) / 16000, "ms": ms, "ref": normalize(r["text"]), "hyp": normalize(tr.text)})
            if (i + 1) % 250 == 0:
                print(f"  {model_name}: {i + 1}/{len(rows)}", flush=True)
        return res

    result: dict = {"model": model_name, "load_s": load_s, "mem": mem, "bundle_mb": bundle_mb(model),
                    "supports_boost": boost, "decoding": getattr(model, "decoding", None) or {},
                    "limit": limit, "sets": {}, "sets_boost": {}}
    for name in sets:
        rows = PB.load(PB.manifest_path(name, PB.ROOT, limit))
        print(f"  {model_name}: {name} ({len(rows)} clips)", flush=True)
        result["sets"][name] = run_set(rows)
        if boost_wer and boost:
            result["sets_boost"][name] = run_set(rows, *shipping)

    cmd_rows = []
    for c in cmds:
        audio = load_file(c["path"])
        t = time.perf_counter()
        tr = model.transcribe(audio, *shipping)
        p = route(tr, audio)
        ms = (time.perf_counter() - t) * 1000
        got = [(a.kind.value, a.arg) for a in p.actions]
        cmd_rows.append({"accent": c["accent"], "say": c["say"], "want": c["actions"], "raw": tr.text,
                         "got": got, "ok": _actions_match(got, c["actions"]), "sec": len(audio) / 16000, "ms": ms})
    result["commands"] = cmd_rows
    result["peak_footprint_mb"] = peak_footprint_mb()
    out.write_text(json.dumps(result))
    print(f"  {model_name}: done", flush=True)


def _cell(x: float | None, fmt: str = "{:.1%}") -> str:
    return "n/a" if x is None or x != x else fmt.format(x)


def public_summary(result: dict) -> dict:
    """Leaderboard numbers for one model's public_worker output."""
    wer = {name: _wer(rows) for name, rows in result["sets"].items()}
    lat_rows = [r for rows in result["sets"].values() for r in rows] + result.get("commands", [])
    mem = result.get("mem") or {}
    return {"model": result["model"], "wer": wer,
            "wer_boost": {n: _wer(rows) for n, rows in result.get("sets_boost", {}).items()},
            "avg_wer": (sum(wer.values()) / len(wer)) if wer and all(w == w for w in wer.values()) else float("nan"),
            "commands": command_summary(result["commands"]) if result.get("commands") else None,
            "bundle_mb": result.get("bundle_mb"), "memory_mb": mem.get("est_model_mb"),
            "latency": latency_table(lat_rows), "load_s": result.get("load_s"),
            "clips": {n: len(rows) for n, rows in result["sets"].items()},
            "hours": {n: sum(r["sec"] for r in rows) / 3600 for n, rows in result["sets"].items()},
            "speakers": {n: len({r["speaker"] for r in rows}) for n, rows in result["sets"].items()}}


def render_public(summaries: list[dict], run_name: str) -> str:
    """The Markdown leaderboard (pure: takes public_summary() dicts)."""
    from yappy.evalsets.public_benchmarks import COMMANDS, SETS

    sets = [n for n in SETS if any(n in s["wer"] for s in summaries)]
    lat = list(LATENCY_BINS)
    head = (["model"] + [SETS[n].label for n in sets] + ["**avg WER**", "wake word", "trailing cmds",
                                                         "false triggers", "size", "memory"]
            + [f"{b} p50 / p99" for b in lat])
    L = [f"# Public benchmarks: {run_name}", "",
         "WER (lower is better) on public test sets, the Yappy Command Suite (higher is better, false "
         "triggers should be 0%), on-disk model size, model memory and transcription latency on this Mac.", "",
         "| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    for s in summaries:
        c = s["commands"] or {}
        cells = [s["model"]] + [_cell(s["wer"].get(n)) for n in sets] + [f"**{_cell(s['avg_wer'])}**"]
        cells += [_cell(c.get("wake")), _cell(c.get("trailing")), _cell(c.get("false_triggers")),
                  _cell(s["bundle_mb"], "{:.0f} MB"), _cell(s["memory_mb"], "{:.0f} MB")]
        cells += [f"{_cell(s['latency'][b]['p50'], '{:.0f}')} / {_cell(s['latency'][b]['p99'], '{:.0f}')} ms"
                  for b in lat]
        L.append("| " + " | ".join(cells) + " |")

    boosted = [s for s in summaries if s["wer_boost"]]
    if boosted:
        L += ["", "### With the app's decoding (English-only + phrase boost)", "",
              "| model | " + " | ".join(SETS[n].label for n in sets) + " |", "|" + "---|" * (len(sets) + 1)]
        for s in boosted:
            L.append(f"| {s['model']} | " + " | ".join(_cell(s["wer_boost"].get(n)) for n in sets) + " |")

    ref = summaries[0] if summaries else None
    L += ["", "### Test sets", "", "| set | source | licence | clips | hours | speakers |", "|---|---|---|---|---|---|"]
    for n in sets:
        L.append(f"| {SETS[n].label} | [{SETS[n].source}]({SETS[n].url}) | {SETS[n].license} | "
                 f"{ref['clips'].get(n, 0) if ref else 0} | {ref['hours'].get(n, 0.0) if ref else 0:.2f} | "
                 f"{ref['speakers'].get(n, 0) if ref else 0} |")
    c0 = (ref or {}).get("commands") or {}
    L.append(f"| {COMMANDS.label} | {COMMANDS.source} | {COMMANDS.license} | {c0.get('n', 0)} | - | - |")
    L += ["",
          "**Normalization.** References and hypotheses both go through Whisper's English text normalizer "
          "(case, punctuation, numbers, British/American spelling and fillers such as \"uh\" and \"mm-hmm\"), "
          "then jiwer WER over all clips of a set. Clips whose reference normalizes to nothing (AMI back-channels "
          "like \"Mm-hmm.\") are skipped. **avg WER** is the plain mean of the set columns.",
          "",
          "**Decoding.** WER columns use each model's default decoding. The Command Suite uses the app's "
          "decoding: English-only plus phrase boosting of \"Yappy\" and the command phrases, where the model "
          "supports it. Wake word = \"Yappy …\" commands parsed correctly; trailing cmds = commands said at "
          "the end of dictation (\"… press enter\"); false triggers = plain sentences with command-like words "
          "that ran an action.",
          "",
          "**Size, memory, latency.** Size = model files on disk. Memory = physical footprint the model adds "
          "to the process, plus the memory the Neural Engine wires for CoreML models. Latency = offline "
          "transcription of a whole clip after it ends, p50 / p99 per clip-length bucket "
          f"({', '.join(f'{b}: {lo:g}-{hi:g} s' for b, (lo, hi) in LATENCY_BINS.items())}), Python runner.",
          ""]
    if ref and ref.get("clips") and any(s.get("limit") for s in summaries):
        L.append("_Quick run: clips per set were capped (`--public-limit`); not comparable to full-set numbers._")
        L.append("")
    return "\n".join(L)


def _json_safe(x):
    """NaN (no clips in a bucket, set not run) as null, so the JSON stays standard."""
    if isinstance(x, float):
        return None if x != x else x
    if isinstance(x, dict):
        return {k: _json_safe(v) for k, v in x.items()}
    if isinstance(x, list | tuple):
        return [_json_safe(v) for v in x]
    return x


def public_report(run_dir: Path) -> str:
    results = [json.loads(p.read_text()) for p in sorted((run_dir / PUBLIC_DIR).glob("*.json"))]
    if not results:
        return "no public results"
    summaries = [public_summary(r) | {"limit": r.get("limit")} for r in results]
    md = render_public(summaries, run_dir.name)
    (run_dir / "public_report.md").write_text(md)
    (run_dir / "public_report.json").write_text(json.dumps(_json_safe(summaries), indent=1))
    return md


def run_public(a) -> None:
    from yappy.evalsets.public_benchmarks import SETS

    sets = a.public_sets or list(SETS)
    unknown = [n for n in sets if n not in SETS]
    if unknown:
        raise SystemExit(f"unknown --public-sets {unknown}; choose from {', '.join(SETS)}")
    limit = a.public_limit or None
    opts = ["--sets", *sets] + (["--limit", str(limit)] if limit else [])
    run_dir = RESULTS / (a.run or f"public_{datetime.now():%Y%m%d_%H%M}")
    (run_dir / PUBLIC_DIR).mkdir(parents=True, exist_ok=True)
    me = [sys.executable, "-m", "yappy.bench"]
    print("preparing public sets (subprocess)...", flush=True)
    subprocess.run([*me, "public-prepare", *opts], check=True)
    for name in a.models:
        out = run_dir / PUBLIC_DIR / f"{_safe(name)}.json"
        if out.exists():
            print(f"{name}: already done, skipping", flush=True)
            continue
        print(f"{name}: starting (subprocess)", flush=True)
        r = subprocess.run([*me, "public-worker", name, *opts, "--out", str(out),
                            *(["--boost-wer"] if a.boost_wer else [])])
        if r.returncode != 0:
            print(f"{name}: FAILED (exit {r.returncode}), continuing", flush=True)
    print(public_report(run_dir))


# ----------------------------------------------------------------------------
# CLI
# ----------------------------------------------------------------------------


def main() -> None:
    from yappy.asr import ROSTER

    ap = argparse.ArgumentParser(prog="yappy-bench")
    sub = ap.add_subparsers(dest="cmd")
    w = sub.add_parser("worker")
    w.add_argument("model")
    w.add_argument("--per-group", type=int, required=True)
    w.add_argument("--short-per-group", type=int, required=True)
    w.add_argument("--out", type=Path, required=True)
    w.add_argument("--boost-wer", action="store_true")
    pr = sub.add_parser("prepare")
    pr.add_argument("--per-group", type=int, required=True)
    pr.add_argument("--short-per-group", type=int, required=True)
    for sp in (w, pr):
        sp.add_argument("--eval-manifest", type=Path, nargs="*", default=[])
        sp.add_argument("--extra-per-group", type=int, default=150)
    rp = sub.add_parser("report")
    rp.add_argument("run_dir", type=Path)
    pp = sub.add_parser("public-prepare")
    pw = sub.add_parser("public-worker")
    pw.add_argument("model")
    pw.add_argument("--out", type=Path, required=True)
    pw.add_argument("--boost-wer", action="store_true")
    for sp in (pp, pw):
        sp.add_argument("--sets", nargs="+", required=True)
        sp.add_argument("--limit", type=int, default=0)
    prr = sub.add_parser("public-report")
    prr.add_argument("run_dir", type=Path)
    ap.add_argument("--models", nargs="+", default=ROSTER)
    ap.add_argument("--per-group", type=int, default=150)
    ap.add_argument("--short-per-group", type=int, default=60)
    ap.add_argument("--run", default="")
    ap.add_argument("--boost-wer", action="store_true",
                    help="also measure WER with the app keyterms boosted (checks boosting doesn't hurt dictation)")
    ap.add_argument("--eval-manifest", type=Path, nargs="*", default=[],
                    help="extra held-out sets (training-set eval_<group>.jsonl)")
    ap.add_argument("--extra-per-group", type=int, default=150)
    ap.add_argument("--public", action="store_true",
                    help="public benchmarks (EdAcc, LibriSpeech, AMI, FLEURS, Command Suite) -> public_report.md")
    ap.add_argument("--public-sets", nargs="+", default=None,
                    help="subset of: edacc librispeech_clean librispeech_other ami fleurs (default: all)")
    ap.add_argument("--public-limit", type=int, default=0,
                    help="cap clips per public set (deterministic, speaker-balanced; 0 = full sets)")
    a = ap.parse_args()

    if a.cmd == "worker":
        return worker(a.model, a.per_group, a.short_per_group, a.out, a.boost_wer, a.eval_manifest,
                      a.extra_per_group)
    if a.cmd == "prepare":
        return prepare(a.per_group, a.short_per_group, a.eval_manifest, a.extra_per_group)
    if a.cmd == "report":
        print(report(a.run_dir))
        return
    if a.cmd == "public-prepare":
        return public_prepare(a.sets, a.limit or None)
    if a.cmd == "public-worker":
        return public_worker(a.model, a.sets, a.limit or None, a.out, a.boost_wer)
    if a.cmd == "public-report":
        print(public_report(a.run_dir))
        return
    if a.public:
        return run_public(a)

    sizes = ["--per-group", str(a.per_group), "--short-per-group", str(a.short_per_group)]
    if a.eval_manifest:
        sizes += ["--extra-per-group", str(a.extra_per_group), "--eval-manifest", *map(str, a.eval_manifest)]
    run_dir = RESULTS / (a.run or f"bakeoff_{datetime.now():%Y%m%d_%H%M}")
    run_dir.mkdir(parents=True, exist_ok=True)
    me = [sys.executable, "-m", "yappy.bench"]
    print("preparing data (subprocess)...", flush=True)
    subprocess.run([*me, "prepare", *sizes], check=True)
    for name in a.models:
        out = run_dir / f"{_safe(name)}.json"
        if out.exists():
            print(f"{name}: already done, skipping", flush=True)
            continue
        print(f"{name}: starting (subprocess)", flush=True)
        r = subprocess.run([*me, "worker", name, *sizes, "--out", str(out), *(["--boost-wer"] if a.boost_wer else [])])
        if r.returncode != 0:
            print(f"{name}: FAILED (exit {r.returncode}), continuing", flush=True)
    print(report(run_dir))


if __name__ == "__main__":
    main()
