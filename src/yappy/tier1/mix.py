"""Build the Tier-1 training mix and the held-out eval sets from the per-source manifests.

Inputs (in ``<root>``): ``<source>_{train,dev,eval}.jsonl`` from ``sources``
and ``commands_train.jsonl`` from ``commands``.

Outputs (in ``<root>``):
  train.jsonl          accented groups at target hours + commands + clean replay
  dev.jsonl            speaker-disjoint dev, capped per group (val_wer during training)
  eval_<group>.jsonl   held-out speakers per accent group, for ``yappy-bench --eval-manifest``
  mix_report.json      hours / clips / speakers per group, repeat factors, leak checks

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
# Hours per accent group. Arabic is the thinnest source; it gets upsampled to at most MAX_REPEAT x.
DEFAULT_HOURS = {"nigerian": 120.0, "spanish": 60.0, "arabic": 40.0, "eastern_european": 60.0, "other_l2": 15.0}
MAX_REPEAT = 3.0
REPLAY_FRAC = 0.18  # clean native English, as a share of the final mix (spec: 15-20%)
COMMANDS_REPEAT = 2
DEV_PER_GROUP = 300
OUTPUTS = {"train", "dev", "mix_report"}


def _load(root: Path) -> dict[str, list[dict]]:
    out: dict[str, list[dict]] = {s: [] for s in M.SPLITS}
    for p in sorted(root.glob("*_*.jsonl")):
        stem = p.stem
        if stem.startswith("eval_") or stem == "commands_train":
            continue
        split = stem.rsplit("_", 1)[1]
        if split in out:
            rows = M.read_jsonl(p)
            # Paths in source manifests are relative to root, as are the outputs: no rebase needed.
            out[split] += rows
            print(f"  loaded {p.name}: {len(rows)} rows", flush=True)
    cmd = root / "commands_train.jsonl"
    if cmd.exists():
        out["train"] += M.read_jsonl(cmd)
    return out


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
          commands_repeat: int = COMMANDS_REPEAT, max_repeat: float = MAX_REPEAT, seed: int = 0) -> dict:
    root = Path(root)
    hours = {**DEFAULT_HOURS, **(hours or {})}
    data = _load(root)
    for rows in data.values():
        M.assert_no_edacc(rows)

    held = data["dev"] + data["eval"]
    train, dropped = M.decontaminate(data["train"], held)
    # dev and eval are disjoint too (eval wins).
    eval_spk = {r["speaker"] for r in data["eval"]}
    dev = [r for r in data["dev"] if r["speaker"] not in eval_spk]
    M.assert_speaker_disjoint({"train": train, "dev": dev, "eval": data["eval"]})

    report: dict = {"dropped_from_train": dict(dropped), "groups": {}}
    mix: list[dict] = []
    for i, g in enumerate(ACCENT_GROUPS):
        pool = [r for r in train if r["group"] == g]
        rows, factor = _take_hours(pool, hours.get(g, 0.0), seed + i, max_repeat)
        mix += rows
        report["groups"][g] = {"available_h": round(M.hours(pool), 1), "target_h": hours.get(g, 0.0),
                               "used_h": round(M.hours(rows), 1), "repeat": factor,
                               "speakers": len({r["speaker"] for r in pool})}
    cmds = [r for r in train if r["group"] == "commands"] * commands_repeat
    mix += cmds
    report["groups"]["commands"] = {"used_h": round(M.hours(cmds), 1), "repeat": commands_repeat,
                                    "clips": len(cmds) // max(1, commands_repeat)}

    # Replay: clean native English, sized so it is replay_frac of the final mix.
    non_replay_h = M.hours(mix)
    replay_h = non_replay_h * replay_frac / (1 - replay_frac)
    native = [r for r in train if r["group"] == "native"]
    lspc = [r for r in native if r["source"] == "librispeech_pc"]
    cvn = [r for r in native if r["source"] != "librispeech_pc"]
    # Prefer a blend: up to a third from Common Voice native (short, dictation-like sentences).
    cv_rows, _ = _take_hours(cvn, replay_h / 3, seed + 100, 1.0)
    ls_rows, _ = _take_hours(lspc, replay_h - M.hours(cv_rows), seed + 101, 1.0)
    replay = cv_rows + ls_rows
    mix += replay
    total_h = M.hours(mix)
    report["groups"]["native_replay"] = {"available_h": round(M.hours(native), 1), "used_h": round(M.hours(replay), 1),
                                         "share": round(M.hours(replay) / total_h, 3) if total_h else 0}
    if total_h and not 0.15 <= M.hours(replay) / total_h <= 0.20:
        print(f"  WARNING: replay is {M.hours(replay) / total_h:.1%} of the mix (target 15-20%): "
              "not enough native data built?", flush=True)

    random.Random(seed).shuffle(mix)
    M.write_jsonl(root / "train.jsonl", mix)

    dev_rows = []
    for g in (*ACCENT_GROUPS, "native"):
        rs = sorted((r for r in dev if r["group"] == g), key=lambda r: M.bucket(r["audio_filepath"]))
        dev_rows += M.cap_per_speaker(rs, 20)[:DEV_PER_GROUP]
    M.write_jsonl(root / "dev.jsonl", dev_rows)

    evals = {}
    for g in ("nigerian", "spanish", "arabic", "eastern_european"):
        rs = [r for r in data["eval"] if r["group"] == g]
        if rs:
            M.write_jsonl(root / f"eval_{g}.jsonl", rs)
            evals[g] = M.summary(rs)[g] | {"sources": sorted({r["source"] for r in rs})}

    # Final leak check on what was actually written.
    M.assert_speaker_disjoint({"train": mix, "dev": dev_rows, "eval": data["eval"]})
    held_txt = {M.norm_key(r["text"]) for r in dev_rows + data["eval"] if len(r["text"].split()) >= 4}
    assert not any(M.norm_key(r["text"]) in held_txt for r in mix), "sentence leak between train and held-out"

    report |= {"train": {"clips": len(mix), "hours": round(total_h, 1), "speakers": len({r["speaker"] for r in mix})},
               "dev": M.summary(dev_rows), "eval": evals,
               "checks": ["no EdAcc", "speaker-disjoint train/dev/eval", "no shared 4+ word sentences"]}
    (root / "mix_report.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))
    return report
