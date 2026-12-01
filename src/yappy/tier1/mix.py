"""Build the Tier-1 training mix and the held-out sets from whatever per-source manifests exist.

Inputs (in ``<root>``): ``<source>_{train,dev,eval}.jsonl`` from ``sources`` and
``commands_train.jsonl`` from ``commands``. Any source may be missing (e.g. L2-ARCTIC
still awaiting approval): the mix is built from what is there, and the report says
which groups are thin or empty. ``strict=True`` turns an empty accent group into an error.

Outputs (in ``<root>``):
  train.jsonl          accented groups at target hours + commands + clean replay
  dev.jsonl            all dev groups together: ``val_wer`` (best-checkpoint selection)
  dev_<group>.jsonl    per-group dev (nigerian, spanish, arabic, eastern_european, native,
                       commands): logged as ``dev_<group>_val_wer`` at every validation
  eval_<group>.jsonl   held-out speakers per accent group, for ``yappy-bench --eval-manifest``
  mix_report.json      hours / clips / speakers per group, sources found, warnings, leak checks

Command dev = TTS voices AND long phrasings held out of training (by hash): new voices, new wording.

Checks (the build fails if any is violated):
  * no EdAcc anywhere
  * train, dev and eval are speaker-disjoint
  * no training sentence (4+ words) also appears in dev or eval
"""

from __future__ import annotations

import json
import random
from pathlib import Path

from yappy.tier1 import manifest as M

ACCENT_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "other_l2")
TARGET_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european")  # what Yappy is for
DEV_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "native", "commands")
KNOWN_SOURCES = ("afrispeech", "commonvoice", "l2arctic", "voxpopuli", "librispeech_pc", "saa")
# Hours per accent group. Arabic is the thinnest source; it gets upsampled to at most MAX_REPEAT x.
DEFAULT_HOURS = {"nigerian": 120.0, "spanish": 60.0, "arabic": 40.0, "eastern_european": 60.0, "other_l2": 15.0}
MAX_REPEAT = 3.0
REPLAY_FRAC = 0.18  # clean native English, as a share of the final mix (spec: 15-20%)
COMMANDS_REPEAT = 2
COMMANDS_DEV_FRAC = 0.15  # share of TTS voices held out of training for dev_commands
COMMANDS_DEV_TEXT_FRAC = 0.2  # share of long (4+ word) command phrasings held out with them
DEV_PER_GROUP = 300
THIN_HOURS = 5.0


def _load(root: Path) -> tuple[dict[str, list[dict]], dict[str, list[str]]]:
    out: dict[str, list[dict]] = {s: [] for s in M.SPLITS}
    found: dict[str, list[str]] = {}
    for p in sorted(root.glob("*_*.jsonl")):
        stem = p.stem
        if stem.startswith(("eval_", "dev_")) or stem == "commands_train":
            continue
        source, split = stem.rsplit("_", 1)
        if split in out:
            rows = M.read_jsonl(p)
            out[split] += rows  # paths are relative to root, like the outputs: no rebase needed
            found.setdefault(source, []).append(split)
            print(f"  loaded {p.name}: {len(rows)} rows", flush=True)
    cmd = root / "commands_train.jsonl"
    if cmd.exists():
        out["train"] += M.read_jsonl(cmd)
        found["commands"] = ["train"]
    return out, found


def split_commands(rows: list[dict], dev_frac: float = COMMANDS_DEV_FRAC,
                   text_frac: float = COMMANDS_DEV_TEXT_FRAC) -> tuple[list[dict], list[dict]]:
    """Command dev = held-out TTS voices saying held-out phrasings (or short core commands).

    Every voice reads the same templates, so holding out voices alone would leave dev sentences in
    train (and the 4+ word leak check would then drop most of train). A share of the long
    phrasings is held out too: dev measures new voices AND new wording. Short commands ("Press
    enter.") stay in both: they are the core vocabulary and below the leak check's 4-word floor.
    Spliced clips (real train speakers) always stay in train.
    """
    voices = sorted({r["speaker"] for r in rows if r["source"] == "commands_tts"},
                    key=lambda v: M.bucket(v, "commands-dev"))
    held = set(voices[:max(1, round(len(voices) * dev_frac))]) if len(voices) > 1 else set()

    def long(r):
        return len(M.norm_key(r["text"]).split()) >= 4

    held_text = {k for r in rows if long(r) and M.bucket(k := M.norm_key(r["text"]), "commands-dev-text") < text_frac}
    train = [r for r in rows if r["speaker"] not in held and M.norm_key(r["text"]) not in held_text]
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
          strict: bool = False, min_replay_hours: float = 0.0) -> dict:
    root = Path(root)
    hours = {**DEFAULT_HOURS, **(hours or {})}
    data, found = _load(root)
    for rows in data.values():
        M.assert_no_edacc(rows)
    warnings: list[str] = []
    missing = [s for s in KNOWN_SOURCES if s not in found]
    if missing:
        warnings.append(f"sources not built (skipped): {', '.join(missing)}")
    if "commands" not in found:
        warnings.append("no commands_train.jsonl: the mix has no command clips")

    cmd_rows = [r for r in data["train"] if r["group"] == "commands"]
    cmd_train, cmd_dev = split_commands(cmd_rows)
    data["train"] = [r for r in data["train"] if r["group"] != "commands"] + cmd_train
    data["dev"] += cmd_dev

    held = data["dev"] + data["eval"]
    train, dropped = M.decontaminate(data["train"], held)
    # dev and eval are disjoint too (eval wins).
    eval_spk = {r["speaker"] for r in data["eval"]}
    dev = [r for r in data["dev"] if r["speaker"] not in eval_spk]
    M.assert_speaker_disjoint({"train": train, "dev": dev, "eval": data["eval"]})

    report: dict = {"sources": found, "dropped_from_train": dict(dropped), "groups": {}}
    mix: list[dict] = []
    for i, g in enumerate(ACCENT_GROUPS):
        pool = [r for r in train if r["group"] == g]
        rows, factor = _take_hours(pool, hours.get(g, 0.0), seed + i, max_repeat)
        mix += rows
        avail = M.hours(pool)
        report["groups"][g] = {"available_h": round(avail, 1), "target_h": hours.get(g, 0.0),
                               "used_h": round(M.hours(rows), 1), "repeat": factor,
                               "speakers": len({r["speaker"] for r in pool}),
                               "sources": sorted({r["source"] for r in pool})}
        if g in TARGET_GROUPS:
            if not pool:
                warnings.append(f"{g}: NO training data")
            elif avail * max_repeat < hours.get(g, 0.0) * 0.5 or avail < THIN_HOURS:
                warnings.append(f"{g}: thin ({avail:.1f} h available, {M.hours(rows):.1f} h used of "
                                f"{hours.get(g, 0.0):g} h target)")
    empty = [g for g in TARGET_GROUPS if not report["groups"][g]["available_h"]]
    if strict and empty:
        raise ValueError(f"--strict: no training data for {', '.join(empty)} (warnings: {warnings})")
    cmds = [r for r in train if r["group"] == "commands"] * commands_repeat
    mix += cmds
    report["groups"]["commands"] = {"used_h": round(M.hours(cmds), 1), "repeat": commands_repeat,
                                    "clips": len(cmds) // max(1, commands_repeat),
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
    if total_h and not 0.15 <= share <= 0.20 and not min_replay_hours:
        warnings.append(f"replay is {share:.1%} of the mix (target 15-20%): not enough native data built?")
    if not mix:
        raise ValueError(f"nothing to train on in {root}: build at least one source first")

    random.Random(seed).shuffle(mix)
    M.write_jsonl(root / "train.jsonl", mix)

    dev_rows: list[dict] = []
    for g in (*ACCENT_GROUPS, "native", "commands"):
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

    # Final leak check on what was actually written.
    M.assert_speaker_disjoint({"train": mix, "dev": dev_rows, "eval": data["eval"]})
    held_txt = {M.norm_key(r["text"]) for r in dev_rows + data["eval"] if len(r["text"].split()) >= 4}
    assert not any(M.norm_key(r["text"]) in held_txt for r in mix), "sentence leak between train and held-out"

    report |= {"train": {"clips": len(mix), "hours": round(total_h, 1), "speakers": len({r["speaker"] for r in mix})},
               "dev": M.summary(dev_rows), "eval": evals, "warnings": warnings,
               "checks": ["no EdAcc", "speaker-disjoint train/dev/eval", "no shared 4+ word sentences"]}
    (root / "mix_report.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))
    for w in warnings:
        print(f"  WARNING: {w}", flush=True)
    return report
