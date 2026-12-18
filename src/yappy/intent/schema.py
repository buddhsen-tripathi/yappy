"""One example of what was said and what should happen, shared by the Swift rules, the eval and training.

An example is a transcript split on whitespace (``words``, punctuation attached, as the speech model
writes it) plus the gold outcome. The gold outcome is stated twice, and the two must agree:

* ``edits``: per-word labels a token-classification model can learn. ``delete`` drops words,
  ``punct`` sets a word's trailing punctuation, ``case`` sets its first letter, ``replace`` writes
  a spoken symbol ("thumbs up emoji" -> 👍, "question mark" -> ?). Spans are zero-based and
  half-open, ``[start, end)``.
* ``text``: what ends up typed. ``render(words, edits)`` must reproduce it exactly.

``actions`` are what runs after the text is typed. An action may point at the words its argument came
from (``span``); a fix to the previous dictation carries ``old`` and ``new``.

Routes: what the utterance is, as a whole.
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterable
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Literal

ROUTES = ("dictate", "command", "ask", "search", "rewrite", "correct")
APPS = ("chat", "mail", "terminal", "other")
OPS = ("delete", "punct", "case", "replace")
KINDS = ("press_key", "send", "new_line", "new_paragraph", "delete_last", "undo",
         "search", "ask", "rewrite", "fix")
PUNCT = ("", ".", ",", "?", "!", ":", ";", "…")

Route = Literal["dictate", "command", "ask", "search", "rewrite", "correct"]
_TRAILING = re.compile(r"[.,!?;:…]+$")


@dataclass
class Edit:
    op: str
    span: tuple[int, int]
    value: str | None = None  # punct: the punctuation; case: "upper" or "lower"; replace: the symbol


@dataclass
class Action:
    kind: str
    arg: str = ""
    span: tuple[int, int] | None = None  # the words the argument came from
    old: str | None = None  # fix: the words to change in the previous dictation
    new: str | None = None


@dataclass
class Gold:
    route: str
    text: str
    edits: list[Edit] = field(default_factory=list)
    actions: list[Action] = field(default_factory=list)


@dataclass
class Example:
    id: str
    family: str  # e.g. trailing_command, wake_word, follow_up, plain
    source: str  # where it came from: fixture:intent, generated:qwen3, recorded:owner, ...
    words: list[str]
    gold: Gold
    app: str | None = "other"  # None: the router alone, without app context
    bundle: str | None = None  # the app's bundle id, when its behaviour depends on it (Mail's send key)
    previous: str | None = None  # the dictation just before, for follow-ups
    pause_ms: list[float] | None = None  # silence before each word
    duration_ms: list[float] | None = None  # how long each word took
    expect: str = "intended"  # "legacy": what the rules do today; "intended": what should happen
    why: str = ""

    @property
    def said(self) -> str:
        return " ".join(self.words)


def bare(word: str) -> str:
    """A word without trailing punctuation."""
    return _TRAILING.sub("", word)


def norm(word: str) -> str:
    return bare(word).lower()


def is_punct(s: str) -> bool:
    return bool(s) and not _TRAILING.sub("", s)


def render(words: list[str], edits: Iterable[Edit]) -> str:
    """The reference renderer: what gets typed after applying ``edits`` to ``words``.

    A replaced span becomes its symbol. A punctuation symbol joins the word before it; any other
    keeps the trailing punctuation of the span's last word, unless a ``punct`` edit there says otherwise.
    """
    keep = [True] * len(words)
    punct: dict[int, str] = {}
    case: dict[int, str] = {}
    symbol: dict[int, tuple[int, str]] = {}
    for e in edits:
        if e.op == "replace":
            symbol[e.span[0]] = (e.span[1], e.value or "")
        for i in range(*e.span):
            if e.op == "delete":
                keep[i] = False
            elif e.op == "punct":
                punct[i] = e.value or ""
            elif e.op == "case":
                case[i] = e.value or ""
    out: list[str] = []
    i = 0
    while i < len(words):
        if i in symbol:
            end, value = symbol[i]
            if is_punct(value):
                if out:
                    out[-1] += value
                else:
                    out.append(value)
            else:
                last = words[end - 1]
                out.append(value + punct.get(end - 1, last[len(bare(last)):]))
            i = end
            continue
        w = words[i]
        if keep[i]:
            core = bare(w)
            if case.get(i) == "upper":
                core = core[:1].upper() + core[1:]
            elif case.get(i) == "lower":
                core = core[:1].lower() + core[1:]
            out.append(core + punct.get(i, w[len(bare(w)):]))
        i += 1
    return " ".join(out)


def validate(ex: Example) -> list[str]:
    """Problems with an example; empty if it is sound."""
    problems = []
    n = len(ex.words)
    g = ex.gold
    if g.route not in ROUTES:
        problems.append(f"route {g.route!r}")
    if ex.app is not None and ex.app not in APPS:
        problems.append(f"app {ex.app!r}")
    if ex.expect not in ("legacy", "intended"):
        problems.append(f"expect {ex.expect!r}")
    for name in ("pause_ms", "duration_ms"):
        v = getattr(ex, name)
        if v is not None and len(v) != n:
            problems.append(f"{name} has {len(v)} values for {n} words")
    for e in g.edits:
        if e.op not in OPS:
            problems.append(f"edit op {e.op!r}")
        if not 0 <= e.span[0] < e.span[1] <= n:
            problems.append(f"edit span {e.span} outside {n} words")
        if e.op == "punct" and e.value not in PUNCT:
            problems.append(f"punct {e.value!r}")
        if e.op == "replace" and not e.value:
            problems.append("replace needs a symbol")
        if e.op == "case" and e.value not in ("upper", "lower"):
            problems.append(f"case {e.value!r}")
    for a in g.actions:
        if a.kind not in KINDS:
            problems.append(f"action kind {a.kind!r}")
        if a.span is not None and not 0 <= a.span[0] < a.span[1] <= n:
            problems.append(f"action span {a.span} outside {n} words")
        if a.kind == "fix" and ex.previous is None:
            problems.append("a fix needs the previous dictation")
    if not problems and (got := render(ex.words, g.edits)) != g.text:
        problems.append(f"edits render {got!r}, gold text is {g.text!r}")
    return problems


# --- JSONL -------------------------------------------------------------------

def _drop_none(d):
    if isinstance(d, dict):
        return {k: _drop_none(v) for k, v in d.items() if v is not None}
    if isinstance(d, list):
        return [_drop_none(v) for v in d]
    return d


def to_json(ex: Example) -> dict:
    d = _drop_none(asdict(ex))
    d["app"] = ex.app  # null is meaningful: router only
    return d


def from_json(d: dict) -> Example:
    g = d["gold"]
    gold = Gold(
        route=g["route"], text=g["text"],
        edits=[Edit(e["op"], tuple(e["span"]), e.get("value")) for e in g.get("edits", [])],
        actions=[Action(a["kind"], a.get("arg", ""), tuple(a["span"]) if "span" in a else None,
                        a.get("old"), a.get("new")) for a in g.get("actions", [])],
    )
    known = {"id", "family", "source", "words", "app", "bundle", "previous", "pause_ms", "duration_ms", "expect", "why"}
    return Example(gold=gold, **{k: v for k, v in d.items() if k in known})


def load(path: str | Path) -> list[Example]:
    return [from_json(json.loads(line)) for line in Path(path).read_text().splitlines() if line.strip()]


def dump(examples: Iterable[Example], path: str | Path) -> None:
    lines = [json.dumps(to_json(ex), ensure_ascii=False) for ex in examples]
    Path(path).write_text("\n".join(lines) + "\n")
