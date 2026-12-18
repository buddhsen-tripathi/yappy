"""Score predictions against the shared examples, the same way for the rules and for a model.

    uv run python -m yappy.intent.eval predictions.jsonl [--gold intent_eval.jsonl]

A prediction is one JSON line: ``{"id", "text", "actions": [{"kind", "arg", "old"?, "new"?}], "latency_ms"?}``.
The Swift pipeline writes them with ``YAPPY_REPLAY_OUT=<path> swift test --filter IntentReplay``.

What is counted, per group (legacy / intended) and per family:

* exact: the typed text and the actions both right.
* unintended: an action ran that shouldn't have. The number that matters most; the ship gate is 0.
  A fix the rules hand to the on-device model, with no words to change, counts as missed instead.
* missed: an action that should have run and didn't.
* lost words: words the speaker meant to keep are missing from the text.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path

from yappy.intent.schema import Action, Example, load, norm
from yappy.intent.seed import OUT as SEED


def apply_fix(previous: str, old: str, new: str) -> str | None:
    """The previous dictation with ``old`` changed to ``new``, matching whole words."""
    out, n = re.subn(rf"(?<!\w){re.escape(old)}(?!\w)", new, previous, count=1, flags=re.IGNORECASE)
    return out if n else None


def action_keys(actions: list[Action] | list[dict], previous: str | None = None) -> Counter:
    """Actions in a form that compares what they do: a fix by the text it leaves, so
    "three chairs -> four chairs" and "three -> four" are the same fix."""
    keys = Counter()
    for a in actions:
        a = a if isinstance(a, dict) else a.__dict__
        if a["kind"] == "fix":
            old, new = a.get("old") or "", a.get("new") or ""
            fixed = apply_fix(previous or "", old, new) if old else None
            keys[("fix", fixed or "", "" if fixed else old)] += 1
        else:
            keys[(a["kind"], " ".join(norm(w) for w in a.get("arg", "").split()))] += 1
    return keys


def lost_words(gold: str, pred: str) -> int:
    return sum((Counter(norm(w) for w in gold.split()) - Counter(norm(w) for w in pred.split())).values())


@dataclass
class Tally:
    n: int = 0
    exact: int = 0
    text: int = 0
    actions: int = 0
    unintended: int = 0
    missed: int = 0
    lost: int = 0
    latency: list[float] = field(default_factory=list)
    failures: list[str] = field(default_factory=list)

    def add(self, ex: Example, pred: dict) -> None:
        g = ex.gold
        want, got = action_keys(g.actions, ex.previous), action_keys(pred.get("actions", []), ex.previous)
        text_ok = pred.get("text", "") == g.text
        acts_ok = want == got
        self.n += 1
        self.text += text_ok
        self.actions += acts_ok
        self.exact += text_ok and acts_ok
        # A fix with no words to change is left to the on-device model: missed, but nothing ran.
        self.unintended += bool(Counter({k: n for k, n in (got - want).items() if k[:2] != ("fix", "")}))
        self.missed += bool(want - got)
        self.lost += lost_words(g.text, pred.get("text", "")) > 0
        if "latency_ms" in pred:
            self.latency.append(pred["latency_ms"])
        if not (text_ok and acts_ok):
            self.failures.append(f"{ex.id} [{ex.app}] {ex.said!r}\n"
                                 f"    want {g.text!r} {sorted(want)}\n    got  {pred.get('text', '')!r} {sorted(got)}")

    def row(self, name: str) -> str:
        pct = lambda k: f"{100 * k / self.n:5.1f}%" if self.n else "    -"
        lat = sorted(self.latency)
        p95 = f"{lat[min(len(lat) - 1, int(0.95 * len(lat)))]:6.1f}" if lat else "     -"
        return (f"{name:<22}{self.n:>5}  {pct(self.exact)}  {pct(self.text)}  {pct(self.actions)}"
                f"  {self.unintended:>10}  {self.missed:>6}  {self.lost:>10}  {p95}")


HEADER = f"{'':<22}{'n':>5}  {'exact':>6}  {'text':>6}  {'action':>6}  {'unintended':>10}  {'missed':>6}  {'lost words':>10}  {'p95 ms':>6}"


def score(examples: list[Example], predictions: dict[str, dict]) -> dict[str, Tally]:
    tallies: dict[str, Tally] = defaultdict(Tally)
    for ex in examples:
        pred = predictions.get(ex.id)
        if pred is None:
            continue
        for group in ("all", ex.expect, f"{ex.expect}/{ex.family}"):
            tallies[group].add(ex, pred)
    return tallies


def report(tallies: dict[str, Tally], failures: bool = True) -> str:
    lines = [HEADER]
    for name in sorted(tallies, key=lambda k: (k != "all", k.split("/")[0], "/" in k, k)):
        lines.append(tallies[name].row(name if "/" not in name else "  " + name.split("/")[1]))
    if failures:
        for group in ("legacy", "intended"):
            if group in tallies and tallies[group].failures:
                lines += ["", f"{group} misses:"] + tallies[group].failures
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("predictions", type=Path)
    ap.add_argument("--gold", type=Path, default=SEED)
    ap.add_argument("--quiet", action="store_true", help="the table only")
    args = ap.parse_args(argv)
    examples = load(args.gold)
    preds = {p["id"]: p for p in map(json.loads, args.predictions.read_text().splitlines()) if p}
    missing = [ex.id for ex in examples if ex.id not in preds]
    if missing:
        print(f"{len(missing)} examples have no prediction, e.g. {missing[:3]}", file=sys.stderr)
    print(report(score(examples, preds), failures=not args.quiet))
    return 0


if __name__ == "__main__":
    sys.exit(main())
