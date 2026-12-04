#!/usr/bin/env python3
"""Read a fine-tune's per-group dev WER curves, during the run or after it.

    python train/curves.py runs/yappy-0.1-beta            # newest val_history.json under it
    watch -n 120 python train/curves.py runs/yappy-0.1-beta

``finetune_parakeet.py`` rewrites ``val_history.json`` after every validation; its first row is the
baseline (the base model, before any update). For each validation the table shows the WER per dev
group and the change from baseline in points. The verdict compares the best checkpoint so far
(lowest ``val_wer``) with the baseline:

  * guarded (must stay flat or improve): conversational (AMI), native
  * targets (should drop): nigerian, spanish, arabic, eastern_european, commands

Exits 1 if a guarded group got worse by more than ``--tolerance`` points.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

GUARDED = ("conversational", "native")
TARGETS = ("nigerian", "spanish", "arabic", "eastern_european", "commands")
COLUMNS = ("val_wer", *TARGETS, *GUARDED, "accented_macro")


def find_history(path: Path) -> Path:
    if path.is_file():
        return path
    found = sorted(path.rglob("val_history.json"), key=lambda p: p.stat().st_mtime)
    if not found:
        raise SystemExit(f"no val_history.json under {path}")
    return found[-1]


def verdict(history: list[dict], tolerance: float = 0.3) -> tuple[list[str], bool]:
    """Lines describing best-so-far vs baseline, and whether the guarded groups held."""
    if len(history) < 2:
        return ["only the baseline so far"], True
    base = history[0]
    best = min(history[1:], key=lambda r: r.get("val_wer", float("inf")))
    lines, ok = [f"best so far: step {best['step']} (val_wer {best['val_wer']:.2%}, "
                 f"baseline {base['val_wer']:.2%})"], True
    for g in GUARDED + TARGETS:
        if g not in base or g not in best:
            continue
        d = (best[g] - base[g]) * 100
        if g in GUARDED:
            held = d <= tolerance
            ok &= held
            mark = "ok, flat or better" if held else f"REGRESSED (more than +{tolerance} pt)"
        else:
            mark = "dropping" if d < 0 else "not dropping yet"
        lines.append(f"  {g:17s} {base[g]:7.2%} -> {best[g]:7.2%}  ({d:+.2f} pt)  {mark}")
    return lines, ok


def table(history: list[dict]) -> str:
    cols = [c for c in COLUMNS if any(c in r for r in history)]
    base = history[0]
    out = ["| step | " + " | ".join(cols) + " |", "|---" * (len(cols) + 1) + "|"]
    for i, r in enumerate(history):
        cells = []
        for c in cols:
            if c not in r:
                cells.append("-")
            elif i == 0 or c not in base:
                cells.append(f"{r[c]:.2%}")
            else:
                cells.append(f"{r[c]:.2%} ({(r[c] - base[c]) * 100:+.1f})")
        out.append(f"| {'baseline' if i == 0 else r['step']} | " + " | ".join(cells) + " |")
    return "\n".join(out)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("path", type=Path, help="a run directory or a val_history.json")
    ap.add_argument("--tolerance", type=float, default=0.3, help="points a guarded group may rise")
    a = ap.parse_args()
    path = find_history(a.path)
    history = json.loads(path.read_text())
    print(f"{path} ({len(history) - 1} validations after the baseline)\n")
    print(table(history), "\n")
    lines, ok = verdict(history, a.tolerance)
    print("\n".join(lines))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
