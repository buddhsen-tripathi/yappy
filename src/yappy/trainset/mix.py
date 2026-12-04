"""Build the training mix and the held-out sets from whatever per-source manifests exist.

Inputs (in ``<root>``): ``<source>_{train,dev,eval}.jsonl`` from ``sources`` and the command
clips from ``commands`` (``commands_kokoro[_splice].jsonl``, and in the lab
``commands_train.jsonl`` / ``commands_splice.jsonl`` from macOS voices). Any source may be missing (e.g. L2-ARCTIC
still awaiting approval): the mix is built from what is there, and the report says
which groups are thin or empty. ``strict=True`` turns an empty accent group into an error.

Outputs (in ``<root>``):
  train.jsonl          accented groups at target hours + commands + clean replay
  dev.jsonl            all dev groups together: ``val_wer`` (best-checkpoint selection)
  dev_<group>.jsonl    per-group dev (nigerian, spanish, arabic, eastern_european, native,
                       conversational, commands): logged as ``dev_<group>_val_wer`` at every validation
  eval_<group>.jsonl   held-out speakers per accent group, for ``yappy-bench --eval-manifest``
  eval_ami.jsonl       AMI's held-out test meetings (conversational native and L2 English)
  mix_report.json      hours / clips / speakers per group, broken down by source and by accent
                       label (e.g. Common Voice's West African labels), sources found and their
                       licences, warnings, leak checks

``commercial_only=True`` keeps only CC0 1.0 / CC BY 4.0 speech and Apache-2.0 synthetic speech
(``sources.LICENSES``): AfriSpeech-200, L2-ARCTIC, the Speech Accent Archive and the macOS-TTS
command clips are refused, in train, dev and eval alike, and the report says so per source. The
Kokoro command clips (and Kokoro splices of CC0 / CC BY speech) are kept.

Command dev = TTS voices AND long phrasings held out of training (by hash): new voices, new wording.
Voices are held out per engine and accent, so dev hears unseen voices of the larger accent families.

Checks (the build fails if any is violated):
  * no EdAcc anywhere
  * train, dev and eval are speaker-disjoint
  * no training sentence (4+ words) also appears in dev or eval
"""

from __future__ import annotations

import json
import random
from pathlib import Path

from yappy.trainset import manifest as M
from yappy.trainset.sources import (COMMAND_TTS_SOURCES, COMMERCIAL_OK, LICENSES, commercial_ok, row_licenses,
                                 weights_licence)

ACCENT_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "other_l2")
TARGET_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european")  # what Yappy is for
# Sampled to target hours like the accent groups, but not an accent: AMI meetings (natural, unscripted
# speech, native and L2 speakers), so dictation of everyday talk doesn't regress.
MIX_GROUPS = (*ACCENT_GROUPS, "conversational")
DEV_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "native", "conversational", "commands")
KNOWN_SOURCES = ("afrispeech", "commonvoice", "l2arctic", "voxpopuli", "voxpopuli_en", "librispeech_pc", "saa", "ami")
# Hours per group. Arabic is the thinnest source; it gets upsampled to at most MAX_REPEAT x.
DEFAULT_HOURS = {"nigerian": 120.0, "spanish": 60.0, "arabic": 40.0, "eastern_european": 60.0, "other_l2": 15.0,
                 "conversational": 40.0}
MAX_REPEAT = 3.0
ALL = -1.0  # a group's target hours: use its whole pool exactly once (no subsampling, no repeats)
BALANCED_MAX_REPEAT = 2.0  # --balanced: a thin group may be heard at most twice per epoch
REPLAY_FRAC = 0.18  # clean native English, as a share of the final mix (spec: 15-20%)
COMMANDS_REPEAT = 2
COMMANDS_FRAC = 0.06  # commands as a share of the final mix (spec: 5-7%)
COMMANDS_MAX_REPEAT = 12.0  # SpecAugment + speed/level variety keep repeats from being memorised
COMMANDS_DEV_FRAC = 0.15  # share of TTS voices held out of training for dev_commands (per accent family)
COMMANDS_DEV_MIN_VOICES = 3  # smaller accent families keep every voice in training
COMMAND_MANIFESTS = ("commands_train", "commands_splice",  # macOS voices (Mac) + splices (GPU box)
                     "commands_kokoro", "commands_kokoro_splice")  # Kokoro-82M + splices (anywhere)
COMMANDS_DEV_TEXT_FRAC = 0.2  # share of long (4+ word) command phrasings held out with them
DEV_PER_GROUP = 300
THIN_HOURS = 5.0


def _load(root: Path) -> tuple[dict[str, list[dict]], dict[str, list[str]]]:
    out: dict[str, list[dict]] = {s: [] for s in M.SPLITS}
    found: dict[str, list[str]] = {}
    for p in sorted(root.glob("*_*.jsonl")):
        stem = p.stem
        if stem.startswith(("eval_", "dev_")) or stem.startswith("commands_"):
            continue
        source, split = stem.rsplit("_", 1)
        if split in out:
            rows = M.read_jsonl(p)
            out[split] += rows  # paths are relative to root, like the outputs: no rebase needed
            found.setdefault(source, []).append(split)
            print(f"  loaded {p.name}: {len(rows)} rows", flush=True)
    splices = [p.stem for p in sorted(root.glob("commands_splice_*.jsonl")) + sorted(root.glob("commands_kokoro_splice_*.jsonl"))]
    for name in (*COMMAND_MANIFESTS, *splices):  # per-source splice manifests: commands_kokoro_splice_<tag>
        cmd = root / f"{name}.jsonl"
        if cmd.exists():
            rows = M.read_jsonl(cmd)
            out["train"] += rows
            found.setdefault("commands", []).append(name)
            print(f"  loaded {cmd.name}: {len(rows)} rows", flush=True)
    return out, found


def split_commands(rows: list[dict], dev_frac: float = COMMANDS_DEV_FRAC,
                   text_frac: float = COMMANDS_DEV_TEXT_FRAC) -> tuple[list[dict], list[dict]]:
    """Command dev = held-out TTS voices saying held-out phrasings (or short core commands).

    Every voice reads the same templates, so holding out voices alone would leave dev sentences in
    train (and the 4+ word leak check would then drop most of train). A share of the long
    phrasings is held out too: dev measures new voices AND new wording. Short commands ("Press
    enter.") stay in both: they are the core vocabulary and below the leak check's 4-word floor.
    Spliced clips (real train speakers) stay in train unless their command audio is a held voice.
    """
    families: dict[tuple, set[str]] = {}
    for r in rows:
        if r["source"] in COMMAND_TTS_SOURCES:
            families.setdefault((r["source"], r.get("accent")), set()).add(r["speaker"])
    held: set[str] = set()
    for voices in families.values():
        if len(voices) >= COMMANDS_DEV_MIN_VOICES:
            order = sorted(voices, key=lambda v: M.bucket(v, "commands-dev"))
            held |= set(order[:max(1, round(len(order) * dev_frac))])

    def long(r):
        return len(M.norm_key(r["text"]).split()) >= 4

    held_text = {k for r in rows if long(r) and M.bucket(k := M.norm_key(r["text"]), "commands-dev-text") < text_frac}
    train = [r for r in rows if r["speaker"] not in held and r.get("cmd_voice") not in held
             and M.norm_key(r["text"]) not in held_text]
    dev = [r for r in rows if r["speaker"] in held and (not long(r) or M.norm_key(r["text"]) in held_text)]
    return train, dev


def _take_hours(rows: list[dict], hours: float, seed: int, max_repeat: float) -> tuple[list[dict], float]:
    """Deterministically subsample (or repeat, up to max_repeat x) rows to about ``hours``."""
    have = M.hours(rows)
    if not rows or hours <= 0:
        return [], 0.0
    rng = random.Random(seed)
    order = sorted(rows, key=lambda r: M.bucket(r["audio_filepath"]))
    if have >= hours:
        out, h = [], 0.0
        for r in order:
            if h >= hours:
                break
            out.append(r)
            h += r["duration"] / 3600
        return out, 1.0
    factor = min(max_repeat, hours / have)
    whole = int(factor)
    out = order * whole
    extra = factor - whole
    out += [r for r in order if rng.random() < extra]
    return out, round(factor, 2)


def build(root: Path, hours: dict[str, float] | None = None, replay_frac: float = REPLAY_FRAC,
          commands_repeat: int = COMMANDS_REPEAT, max_repeat: float = MAX_REPEAT, seed: int = 0,
          strict: bool = False, min_replay_hours: float = 0.0, commands_frac: float | None = None,
          commands_max_repeat: float = COMMANDS_MAX_REPEAT, commercial_only: bool = False,
          balanced: float | None = None, source_hours: dict[str, float] | None = None) -> dict:
    """``commands_frac`` (e.g. 0.06) sizes command clips as that share of the final mix (upsampled up
    to ``commands_max_repeat`` x); otherwise every command clip is repeated ``commands_repeat`` times.
    ``commercial_only`` drops every row not licensed CC0 1.0 / CC BY 4.0 / Apache-2.0 (synthetic speech)
    before anything else. ``balanced`` (hours) gives every target accent group the same hours and caps
    repeats at ``BALANCED_MAX_REPEAT``, so a thin group is reported as thin instead of memorised.
    ``source_hours`` caps a source's training rows (e.g. data the base model has already seen) before
    the groups are sampled; held-out rows are never capped."""
    root = Path(root)
    hours = {**DEFAULT_HOURS, **(hours or {})}
    if balanced:
        hours |= {g: float(balanced) for g in TARGET_GROUPS}
        max_repeat = min(max_repeat, BALANCED_MAX_REPEAT)
    data, found = _load(root)
    for rows in data.values():
        M.assert_no_edacc(rows)
    warnings: list[str] = []
    licenses = license_report(data, commercial_only)
    if commercial_only:
        data = {split: [r for r in rows if commercial_ok(r)] for split, rows in data.items()}
        refused = sorted(s for s, v in licenses.items() if v["refused_rows"])
        if refused:
            warnings.append(f"--commercial-only refused (not CC0 / CC BY 4.0 / Apache-2.0): {', '.join(refused)}")
    missing = [s for s in KNOWN_SOURCES if s not in found
               and not (commercial_only and LICENSES[s] not in COMMERCIAL_OK)]
    if missing:
        warnings.append(f"sources not built (skipped): {', '.join(missing)}")
    if not any(r["group"] == "commands" for r in data["train"]):
        warnings.append("no usable command clips: the mix has no command training data"
                        + (" (macOS-TTS clips are not commercial-clean: build Kokoro clips with "
                           "`python -m yappy.trainset commands --engine kokoro`)" if commercial_only else ""))

    cmd_rows = [r for r in data["train"] if r["group"] == "commands"]
    cmd_train, cmd_dev = split_commands(cmd_rows)
    data["train"] = [r for r in data["train"] if r["group"] != "commands"] + cmd_train
    data["dev"] += cmd_dev

    capped = {}
    for src, h in (source_hours or {}).items():
        mine = sorted((r for r in data["train"] if r["source"] == src), key=lambda r: M.bucket(r["audio_filepath"], "cap"))
        keep, acc = set(), 0.0
        for r in mine:
            if acc >= h:
                break
            keep.add(id(r))
            acc += r["duration"] / 3600
        capped[src] = {"available_h": round(M.hours(mine), 1), "kept_h": round(acc, 1)}
        data["train"] = [r for r in data["train"] if r["source"] != src or id(r) in keep]

    held = data["dev"] + data["eval"]
    train, dropped = M.decontaminate(data["train"], held)
    # dev and eval are disjoint too (eval wins).
    eval_spk = {r["speaker"] for r in data["eval"]}
    dev = [r for r in data["dev"] if r["speaker"] not in eval_spk]
    M.assert_speaker_disjoint({"train": train, "dev": dev, "eval": data["eval"]})

    report: dict = {"commercial_only": commercial_only, "sources": found, "licenses": licenses,
                    "source_caps": capped,
                    "dropped_from_train": dict(dropped), "groups": {}}
    mix: list[dict] = []
    for i, g in enumerate(MIX_GROUPS):
        pool = [r for r in train if r["group"] == g]
        if hours.get(g, 0.0) == ALL:  # the whole pool, once
            rows, factor = list(pool), 1.0
        else:
            rows, factor = _take_hours(pool, hours.get(g, 0.0), seed + i, max_repeat)
        mix += rows
        avail = M.hours(pool)
        report["groups"][g] = {"available_h": round(avail, 1),
                               "target_h": "all" if hours.get(g, 0.0) == ALL else hours.get(g, 0.0),
                               "used_h": round(M.hours(rows), 1), "repeat": factor,
                               "speakers": len({r["speaker"] for r in pool}),
                               "sources": sorted({r["source"] for r in pool}),
                               "by_source": breakdown(pool, rows, "source")}
        if any("accent" in r for r in pool):
            report["groups"][g]["by_accent"] = breakdown(pool, rows, "accent")
        if g in TARGET_GROUPS:
            if not pool:
                warnings.append(f"{g}: NO training data")
            elif hours.get(g, 0.0) != ALL and (avail * max_repeat < hours.get(g, 0.0) * 0.5 or avail < THIN_HOURS):
                warnings.append(f"{g}: thin ({avail:.1f} h available, {M.hours(rows):.1f} h used of "
                                f"{hours.get(g, 0.0):g} h target)")
            elif avail < THIN_HOURS:
                warnings.append(f"{g}: thin ({avail:.1f} h available)")
    empty = [g for g in TARGET_GROUPS if not report["groups"][g]["available_h"]]
    if strict and empty:
        raise ValueError(f"--strict: no training data for {', '.join(empty)} (warnings: {warnings})")
    cmd_pool = [r for r in train if r["group"] == "commands"]
    if commands_frac:
        # Final total T = (accented + commands) / (1 - replay_frac); commands = commands_frac * T.
        cmd_target = commands_frac * M.hours(mix) / max(1e-6, 1 - replay_frac - commands_frac)
        cmds, cmd_factor = _take_hours(cmd_pool, cmd_target, seed + 50, commands_max_repeat)
    else:
        cmds, cmd_factor = cmd_pool * commands_repeat, commands_repeat
    mix += cmds
    report["groups"]["commands"] = {"used_h": round(M.hours(cmds), 1), "repeat": cmd_factor,
                                    "unique_h": round(M.hours(cmd_pool), 2),
                                    "sources": {s: sum(r["source"] == s for r in cmd_pool)
                                                for s in sorted({r["source"] for r in cmd_pool})},
                                    "clips": len(cmd_pool),
                                    "by_source": breakdown(cmd_pool, cmds, "source"),
                                    "voices": len({r["speaker"] for r in cmds}),
                                    "dev_voices": sorted({r["speaker"] for r in cmd_dev})}

    # Replay: clean native English, sized so it is replay_frac of the final mix.
    non_replay_h = M.hours(mix)
    replay_h = max(non_replay_h * replay_frac / (1 - replay_frac), min_replay_hours)
    native = [r for r in train if r["group"] == "native"]
    lspc = [r for r in native if r["source"] == "librispeech_pc"]
    cvn = [r for r in native if r["source"] != "librispeech_pc"]
    # Prefer a blend: up to a third from Common Voice native (short, dictation-like sentences).
    cv_rows, _ = _take_hours(cvn, replay_h / 3, seed + 100, 1.0)
    ls_rows, _ = _take_hours(lspc, replay_h - M.hours(cv_rows), seed + 101, 1.0)
    if M.hours(cv_rows) + M.hours(ls_rows) < replay_h * 0.95:  # one side short: top up from the other
        cv_rows, _ = _take_hours(cvn, replay_h - M.hours(ls_rows), seed + 100, 1.0)
    replay = cv_rows + ls_rows
    mix += replay
    total_h = M.hours(mix)
    share = M.hours(replay) / total_h if total_h else 0.0
    report["groups"]["native_replay"] = {"available_h": round(M.hours(native), 1), "used_h": round(M.hours(replay), 1),
                                         "share": round(share, 3)}
    report["groups"]["commands"]["share"] = round(M.hours(cmds) / total_h, 3) if total_h else 0.0
    if total_h and not 0.15 <= share <= 0.20 and not min_replay_hours:
        warnings.append(f"replay is {share:.1%} of the mix (target 15-20%): not enough native data built?")
    if not mix:
        raise ValueError(f"nothing to train on in {root}: build at least one source first")

    random.Random(seed).shuffle(mix)
    M.write_jsonl(root / "train.jsonl", mix)

    dev_rows: list[dict] = []
    for g in (*ACCENT_GROUPS, "native", "conversational", "commands"):
        rs = sorted((r for r in dev if r["group"] == g), key=lambda r: M.bucket(r["audio_filepath"]))
        rs = M.cap_per_speaker(rs, 20 if g != "commands" else 60)[:DEV_PER_GROUP]
        dev_rows += rs
        path = root / f"dev_{g}.jsonl"
        if g in DEV_GROUPS and rs:
            M.write_jsonl(path, rs)
        else:
            path.unlink(missing_ok=True)  # never leave a stale per-group file from an earlier build
            if g in DEV_GROUPS:
                warnings.append(f"no dev data for {g}: dev_{g}.jsonl not written")
    M.write_jsonl(root / "dev.jsonl", dev_rows)

    evals = {}
    for g in TARGET_GROUPS:
        rs = [r for r in data["eval"] if r["group"] == g]
        path = root / f"eval_{g}.jsonl"
        if rs:
            M.write_jsonl(path, rs)
            evals[g] = M.summary(rs)[g] | {"sources": sorted({r["source"] for r in rs})}
        else:
            path.unlink(missing_ok=True)
            warnings.append(f"no held-out eval for {g}")
    ami = [r for r in data["eval"] if r["source"] == "ami"]
    if ami:
        M.write_jsonl(root / "eval_ami.jsonl", ami)
        evals["ami"] = {"clips": len(ami), "hours": round(M.hours(ami), 2), "speakers": len({r["speaker"] for r in ami})}
    else:
        (root / "eval_ami.jsonl").unlink(missing_ok=True)

    # Final leak check on what was actually written: counted, reported, and required to be zero.
    held_out = dev_rows + data["eval"]
    held_spk = {r["speaker"] for r in held_out}
    held_txt = {M.norm_key(r["text"]) for r in held_out if len(r["text"].split()) >= 4}
    held_prompts = {(r["source"], r["prompt"]) for r in held_out if "prompt" in r}
    leaks = {
        "edacc_rows": sum("edacc" in (r["source"] + r["speaker"]).lower() for r in mix + held_out),
        "train_speakers_in_dev_or_eval": len({r["speaker"] for r in mix} & held_spk),
        "dev_speakers_in_eval": len({r["speaker"] for r in dev_rows} & {r["speaker"] for r in data["eval"]}),
        "train_sentences_in_dev_or_eval": sum(M.norm_key(r["text"]) in held_txt for r in mix),
        "train_prompts_in_dev_or_eval": sum((r["source"], r.get("prompt")) in held_prompts for r in mix),
        "command_dev_voices_in_train": len({r["speaker"] for r in cmd_dev}
                                           & {v for r in mix for v in (r["speaker"], r.get("cmd_voice"))}),
    }
    assert not any(leaks.values()), f"held-out leak: {leaks}"
    M.assert_speaker_disjoint({"train": mix, "dev": dev_rows, "eval": data["eval"]})

    used = {g: report["groups"][g]["used_h"] for g in TARGET_GROUPS}
    report["balance"] = {"target_h_per_accent": balanced, "max_repeat": max_repeat, "used_h": used,
                         "min_over_max": round(min(used.values()) / max(used.values()), 2) if max(used.values()) else 0.0}
    report |= {"train": {"clips": len(mix), "hours": round(total_h, 1), "speakers": len({r["speaker"] for r in mix})},
               "dev": M.summary(dev_rows), "eval": evals, "warnings": warnings,
               "leaks": leaks,
               "checks": ["no EdAcc", "speaker-disjoint train/dev/eval", "no shared 4+ word sentences",
                          "no shared L2-ARCTIC prompts", "command dev voices never in train"]}
    if commercial_only:  # belt and braces: nothing written may carry another licence
        bad = [r["audio_filepath"] for r in mix + dev_rows + data["eval"] if not commercial_ok(r)]
        assert not bad, f"--commercial-only leak: {bad[:5]}"
        report["checks"].append("release licences only: CC0 / CC BY / CC BY-SA / Apache-2.0 (--commercial-only)")
    kept = {l for v in licenses.values() for l in v.get("kept_licenses", [])}
    report["weights_licence"] = weights_licence(kept)
    (root / "mix_report.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))
    for w in warnings:
        print(f"  WARNING: {w}", flush=True)
    return report


def breakdown(pool: list[dict], used: list[dict], key: str) -> dict[str, dict]:
    """Speakers and hours per value of ``key`` (source, accent label): available in the pool, and
    used in the mix (repeats included). Command TTS clips count each voice as a speaker."""
    out: dict[str, dict] = {}
    for rows, field in ((pool, "available_h"), (used, "used_h")):
        for r in rows:
            if r.get(key) is None:
                continue
            s = out.setdefault(str(r[key]), {"speakers": set(), "clips": 0, "available_h": 0.0, "used_h": 0.0})
            s[field] += r["duration"] / 3600
            if field == "available_h":
                s["speakers"].add(r["speaker"])
                s["clips"] += 1
    return {k: {"speakers": len(v["speakers"]), "clips": v["clips"], "available_h": round(v["available_h"], 2),
                "used_h": round(v["used_h"], 2)} for k, v in sorted(out.items())}


def license_report(data: dict[str, list[dict]], commercial_only: bool) -> dict[str, dict]:
    """Per source: its licence(s), whether ``--commercial-only`` allows it, and rows kept / refused."""
    out: dict[str, dict] = {}
    for rows in data.values():
        for r in rows:
            s = out.setdefault(r["source"], {"licenses": set(), "kept_licenses": set(), "commercial_ok": True,
                                             "rows": 0, "refused_rows": 0})
            lic = row_licenses(r)
            s["licenses"].update(lic)
            ok = commercial_ok(r)
            s["commercial_ok"] &= ok
            s["rows"] += 1
            s["refused_rows"] += commercial_only and not ok
            if ok or not commercial_only:
                s["kept_licenses"].update(lic)
    return {k: v | {"licenses": sorted(v["licenses"]), "kept_licenses": sorted(v["kept_licenses"])}
            for k, v in sorted(out.items())}


REPORT_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "other_l2", "conversational")
WATCHED_DEV = ("conversational", "native", "commands")  # the curves that must exist to judge a run


def check_report(report: dict, commands_share=(0.04, 0.08), replay_share=(0.15, 0.20),
                 min_balance: float = 0.5) -> tuple[list[str], list[str], str]:
    """Read a ``mix_report.json`` before spending GPU hours on it: (errors, warnings, Markdown summary).

    Errors (the run must not train on this): not built with ``--commercial-only``, a kept row under
    a licence other than CC0 / CC BY 4.0 / Apache-2.0, any non-zero leak count, or a missing dev set
    for the curves that decide the run (conversational, native, commands). Thin groups and shares
    off target are warnings: the numbers are in the summary.
    """
    errors: list[str] = []
    warnings = list(report.get("warnings", []))
    if not report.get("commercial_only"):
        errors.append("not built with --commercial-only")
    kept = sorted({l for v in report.get("licenses", {}).values()
                   for l in v.get("kept_licenses", v["licenses"] if v.get("commercial_ok") else [])})
    bad = [l for l in kept if l not in COMMERCIAL_OK]
    if bad:
        errors.append(f"kept rows under non-commercial licences: {bad}")
    leaks = {k: v for k, v in report.get("leaks", {}).items() if v}
    if leaks or not report.get("leaks"):
        errors.append(f"leaks: {leaks or 'no leak report'}")
    missing = [g for g in WATCHED_DEV if g not in report.get("dev", {})]
    if missing:
        errors.append(f"no dev set for {', '.join(missing)}: their val WER can't be watched")
    groups = report.get("groups", {})
    cmd, replay = groups.get("commands", {}), groups.get("native_replay", {})
    if not commands_share[0] <= cmd.get("share", 0.0) <= commands_share[1]:
        warnings.append(f"commands are {cmd.get('share', 0.0):.1%} of the mix (target ~6%)")
    if not replay_share[0] <= replay.get("share", 0.0) <= replay_share[1]:
        warnings.append(f"native replay is {replay.get('share', 0.0):.1%} of the mix (target 15-20%)")
    bal = report.get("balance", {})
    if bal.get("used_h") and bal.get("min_over_max", 1.0) < min_balance:
        thin = [g for g, h in bal["used_h"].items() if h < max(bal["used_h"].values()) * min_balance]
        warnings.append(f"unbalanced accents: {', '.join(thin)} get under {min_balance:.0%} of the largest group's "
                        f"hours ({bal['used_h']})")

    lines = [f"train: {report.get('train', {}).get('hours', 0)} h, {report.get('train', {}).get('clips', 0)} clips, "
             f"{report.get('train', {}).get('speakers', 0)} speakers", "",
             "| group | speakers | available h | used h | target h | repeat | sources |", "|---|---|---|---|---|---|---|"]
    for g in REPORT_GROUPS:
        r = groups.get(g, {})
        lines.append(f"| {g} | {r.get('speakers', 0)} | {r.get('available_h', 0)} | {r.get('used_h', 0)} | "
                     f"{r.get('target_h', 0)} | {r.get('repeat', '-')} | {', '.join(r.get('sources', [])) or '-'} |")
    lines.append(f"| native replay | - | {replay.get('available_h', 0)} | {replay.get('used_h', 0)} | "
                 f"{replay.get('share', 0):.1%} of mix | - | - |")
    lines.append(f"| commands | {cmd.get('voices', 0)} voices | {cmd.get('unique_h', 0)} | {cmd.get('used_h', 0)} | "
                 f"{cmd.get('share', 0):.1%} of mix | {cmd.get('repeat', '-')} | "
                 f"{', '.join(f'{k} {v}' for k, v in cmd.get('sources', {}).items()) or '-'} |")
    by_accent = groups.get("nigerian", {}).get("by_accent")
    if by_accent:
        lines += ["", "Nigerian / West African by label: " + ", ".join(
            f"{k} {v['speakers']} spk / {v['available_h']} h" for k, v in by_accent.items())]
    if bal.get("used_h"):
        lines += ["", f"accent balance (used h, min/max {bal['min_over_max']}): "
                  + ", ".join(f"{g} {h}" for g, h in bal["used_h"].items())]
    lines += ["", "dev: " + ", ".join(f"{g} {v['clips']}" for g, v in report.get("dev", {}).items()),
              "eval: " + ", ".join(f"{g} {v.get('clips', 0)}" for g, v in report.get("eval", {}).items()),
              "kept licences: " + ", ".join(kept),
              f"weights must be released under: {report.get('weights_licence', '?')}"]
    return errors, warnings, "\n".join(lines)

