"""Build the seed eval set from the Swift fixtures and a few hand-written cases.

    uv run python -m yappy.intent.seed        # writes app/Tests/YappyTests/Fixtures/intent_eval.jsonl

Fixture cases are ``legacy``: the gold is what the rules do today. The hand-written cases are
``intended``: what should happen, including things the rules can't do yet (self-repair mid-sentence,
fixes that need the previous dictation).
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

from yappy.intent.schema import (
    Action,
    Edit,
    Example,
    Gold,
    bare,
    dump,
    is_punct,
    norm,
    validate,
)

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = ROOT / "app/Tests/YappyTests/Fixtures"
OUT = FIXTURES / "intent_eval.jsonl"
ASSISTANT = ("search", "ask", "rewrite")


# Spoken forms of symbols, as the rules know them today.
SYMBOLS = {
    "thumbs up emoji": "👍", "heart emoji": "❤️", "fire emoji": "🔥", "crying laughing emoji": "😂",
    "rocket emoji": "🚀", "dot dot dot": "…", "question mark": "?",
}


def _units(words: list[str], symbols: bool) -> list[tuple[int, int, int, str]]:
    """Words grouped into what gets typed: (start, core_end, end, display). ``words[start:core_end]``
    is a word typed as said, ``words[core_end:end]`` a spoken symbol. A punctuation symbol joins the
    word before it ("think dot dot dot" -> "think…")."""
    units: list[tuple[int, int, int, str]] = []
    i = 0
    while i < len(words):
        for phrase, sym in SYMBOLS.items() if symbols else ():
            n = len(phrase.split())
            if " ".join(norm(w) for w in words[i:i + n]) == phrase:
                last = words[i + n - 1]
                if is_punct(sym) and units and units[-1][1] == units[-1][2]:
                    s, c, _, d = units[-1]
                    units[-1] = (s, c, i + n, bare(d) + sym)
                else:
                    units.append((i, i, i + n, sym if is_punct(sym) else sym + last[len(bare(last)):]))
                i += n
                break
        else:
            units.append((i, i + 1, i + 1, words[i]))
            i += 1
    return units


def align(words: list[str], text: str, symbols: bool = False) -> list[Edit] | None:
    """Edits that turn ``words`` into ``text``, if ``text`` keeps a subsequence of them, trying
    spoken symbols only when the words alone don't fit ("what's a question mark" is just words).

    Aligned from the end, so a repeated word keeps its later copy: in "the blue, I mean the red",
    the first "the" goes with the words taken back.
    """
    units, target = _units(words, symbols), text.split()
    a = [norm(d) for *_, d in reversed(units)]
    b = [norm(t) for t in reversed(target)]
    lcs = [[0] * (len(b) + 1) for _ in range(len(a) + 1)]
    for i in range(len(a) - 1, -1, -1):
        for j in range(len(b) - 1, -1, -1):
            lcs[i][j] = lcs[i + 1][j + 1] + 1 if a[i] == b[j] else max(lcs[i + 1][j], lcs[i][j + 1])
    if lcs[0][0] != len(b):
        return None if symbols else align(words, text, symbols=True)
    match: dict[int, int] = {}  # unit index -> target index
    i = j = 0
    while i < len(a) and j < len(b):
        if a[i] == b[j]:
            match[len(a) - 1 - i] = len(b) - 1 - j
            i, j = i + 1, j + 1
        elif lcs[i + 1][j] >= lcs[i][j + 1]:
            i += 1
        else:
            j += 1
    edits: list[Edit] = []
    for k, (start, core, end, display) in enumerate(units):
        if k not in match:
            if edits and edits[-1].op == "delete" and edits[-1].span[1] == start:
                edits[-1].span = (edits[-1].span[0], end)
            else:
                edits.append(Edit("delete", (start, end)))
            continue
        t = target[match[k]]
        if core < end:  # a spoken symbol
            sym = next(v for p, v in SYMBOLS.items() if " ".join(norm(w) for w in words[core:end]) == p)
            edits.append(Edit("replace", (core, end), sym))
            if not is_punct(sym) and display[len(bare(display)):] != t[len(bare(t)):]:
                edits.append(Edit("punct", (end - 1, end), t[len(bare(t)):]))
        if core > start:  # a word typed as said
            w = words[start]
            if core == end and w[len(bare(w)):] != t[len(bare(t)):]:
                edits.append(Edit("punct", (start, start + 1), t[len(bare(t)):]))
            if bare(w)[:1] != bare(t)[:1]:
                edits.append(Edit("case", (start, start + 1), "upper" if t[:1].isupper() else "lower"))
    return edits


def span_of(words: list[str], arg: str) -> tuple[int, int] | None:
    want = [norm(w) for w in arg.split()]
    have = [norm(w) for w in words]
    for s in range(len(have) - len(want) + 1):
        if want and have[s:s + len(want)] == want:
            return (s, s + len(want))
    return None


def route_of(actions: list[dict]) -> str:
    kinds = [a["kind"] for a in actions]
    for k in ASSISTANT:
        if k in kinds:
            return k
    return "command" if kinds else "dictate"


def family_of(said: str, actions: list[dict]) -> str:
    if not actions:
        return "plain"
    if any(a["kind"] in ASSISTANT for a in actions):
        return "wake_word"
    return "trailing_command"


def from_fixture(i: int, source: str, said: str, pauses, app, text: str, actions: list[dict], why="",
                 bundle: str | None = None) -> Example | str:
    words = said.split()
    if pauses and len(pauses) != len(words):
        pauses = None  # the router ignores timings it can't line up
    edits = align(words, text)
    if edits is None:
        return f"{source} #{i}: {text!r} isn't a subsequence of {said!r}"
    acts = [Action(a["kind"], a.get("arg", ""), span_of(words, a.get("arg", ""))) for a in actions]
    return Example(
        id=f"{source.split(':')[1]}-{i:03d}", family=family_of(said, actions), source=source, words=words,
        app=app, bundle=bundle, pause_ms=[p * 1000 for p in pauses] if pauses else None, expect="legacy", why=why,
        gold=Gold(route=route_of(actions), text=text, edits=edits, actions=acts),
    )


def fixtures() -> tuple[list[Example], list[str]]:
    out = []
    for i, c in enumerate(json.loads((FIXTURES / "intent.json").read_text())):
        out.append(from_fixture(i, "fixture:intent", c["said"], c["pauses"], c["app"], c["text"], c["actions"],
                                c["why"], c["bundle"]))
    for i, c in enumerate(json.loads((FIXTURES / "router.json").read_text())):
        out.append(from_fixture(i, "fixture:router", c["text"], c["pauses"], None, c["expect"]["text"], c["expect"]["actions"]))
    return [e for e in out if isinstance(e, Example)], [e for e in out if isinstance(e, str)]


# --- intended behaviour --------------------------------------------------------

MEETING = "Let's meet on Tuesday at noon."
CHAIRS = "We need three chairs for the demo."
NOTES = "Send the notes to Maria."

# (said, previous, old, new): a change to the previous dictation.
FIXES = [
    ("change laptop to charger", "Bring the laptop to the meeting.", "laptop", "charger"),
    ("Replace Maria with Mariam.", NOTES, "Maria", "Mariam"),
    ("Sorry, Mariam not Maria.", NOTES, "Maria", "Mariam"),
    ("Thursday, not Tuesday.", MEETING, "Tuesday", "Thursday"),
    ("Make it four instead of three.", CHAIRS, "three", "four"),
    ("Actually, make that Thursday.", MEETING, "Tuesday", "Thursday"),
    ("Make it four.", CHAIRS, "three", "four"),
    ("Actually it's room C.", "The review is in room B.", "B", "C"),
]
REWRITES = ["Make it shorter.", "Make that a bit more formal.", "Make it sound friendlier."]
# New text that only sounds like a correction.
NOT_FIXES = [
    "Actually, I can't make it this week.", "Sorry for the delay on this one.",
    "No blockers so far, everything looks good.", "Actually, let's just do it over email.",
    "I do not agree with this at all, to be honest.", "See you tomorrow.", "Sorry, I'm late.", "No problem.",
    "Make it happen by Friday, please, if you can.", "Actually I can come.", "Actually, we should wait.", "Make it so.",
]
# (said, typed): the speaker fixes themselves mid-sentence, or hesitates.
REPAIRS = [
    ("Let's meet Tuesday oh not Tuesday Thursday.", "Let's meet Thursday."),
    ("Book a table for three, no, four people.", "Book a table for four people."),
    ("Send it to Maria, sorry, Mariam.", "Send it to Mariam."),
    ("We need the blue, I mean the red folder.", "We need the red folder."),
    ("Um, let's start at noon.", "Let's start at noon."),
    ("I mean it, this is the best plan.", "I mean it, this is the best plan."),
    ("No, I don't think so.", "No, I don't think so."),
    # After a full stop, "I mean" opens a new sentence (seen in real dictation: the rules ate "reality. I mean").
    ("Let's make it a reality. I mean dude, you have a free hand.", "Let's make it a reality. I mean dude, you have a free hand."),
    ("The interface needs to improve. I mean the app interface needs to improve.",
     "The interface needs to improve. I mean the app interface needs to improve."),
]


def intended() -> list[Example]:
    out = []
    for i, (said, prev, old, new) in enumerate(FIXES):
        words = said.split()
        out.append(Example(id=f"fix-{i:03d}", family="follow_up", source="handwritten", words=words, previous=prev,
                           gold=Gold("correct", "", [Edit("delete", (0, len(words)))], [Action("fix", said, old=old, new=new)])))
    for i, said in enumerate(REWRITES):
        words = said.split()
        out.append(Example(id=f"rewrite-{i:03d}", family="follow_up", source="handwritten", words=words, previous=MEETING,
                           gold=Gold("rewrite", "", [Edit("delete", (0, len(words)))],
                                     [Action("rewrite", bare(said), (0, len(words)))])))
    for i, said in enumerate(NOT_FIXES):
        out.append(Example(id=f"notfix-{i:03d}", family="follow_up", source="handwritten", words=said.split(),
                           previous=MEETING, gold=Gold("dictate", said)))
    for i, (said, typed) in enumerate(REPAIRS):
        words = said.split()
        out.append(Example(id=f"repair-{i:03d}", family="self_repair", source="handwritten", words=words,
                           gold=Gold("dictate", typed, align(words, typed) or [])))
    return out


def main() -> int:
    examples, skipped = fixtures()
    examples += intended()
    bad = [(ex.id, p) for ex in examples for p in validate(ex)]
    for line in skipped + [f"{i}: {p}" for i, p in bad]:
        print("skip", line, file=sys.stderr)
    if bad:
        return 1
    dump(examples, OUT)
    print(f"{len(examples)} examples -> {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
