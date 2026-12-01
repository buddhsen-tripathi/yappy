"""Turn a raw transcript into text to type plus actions to run.

There are two kinds of commands.

* Trailing commands need no trigger word, as in Wispr Flow. They count only at
  the very end of what was said, or as the whole thing, so "the new line of
  products" stays plain text. Examples: "send it to Sam, press enter",
  "new paragraph", "scratch that".

* Trigger commands start with the wake word "Yappy": "Yappy search this",
  "Yappy, what did Maria say about the deadline?", "Yappy make it formal".

Non-native speakers rarely get the wake word transcribed exactly, so it is
matched at two levels:

* A strong match (yappy / yappi / yapi / yeppy ...) sends whatever follows to
  Yappy. If no known command word follows, it becomes an ``ask``.
* A weak match (happy / jappy / yabby ...) counts only when a known command
  word follows, so "happy birthday Sam" is still typed as text.

Command words are matched loosely too ("serch" -> search, "ansver" -> answer).

Pauses: when word timings and audio are available (``route``), a trailing
command only counts if the speaker paused before it (>= PAUSE_S), or if it is
the whole utterance. "Can you press enter for me" said in one breath stays
text. Without timings, ``parse`` falls back to text-only rules.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from enum import Enum
from typing import TYPE_CHECKING

import jellyfish
from rapidfuzz.distance import JaroWinkler

if TYPE_CHECKING:
    import numpy as np

    from yappy.asr import Transcript

# Minimum silence before a trailing command, when timings are known. If the ASR
# model put punctuation there (its own sign of a phrase break), a shorter pause is enough.
PAUSE_S = 0.25
PAUSE_AFTER_PUNCT_S = 0.12


class Kind(str, Enum):
    PRESS_KEY = "press_key"  # arg: key name (enter, tab, escape, ...)
    NEW_LINE = "new_line"
    NEW_PARAGRAPH = "new_paragraph"
    DELETE_LAST = "delete_last"  # remove the previous dictation
    UNDO = "undo"
    SEARCH = "search"  # arg: query ("" / "this" -> use selection / context)
    ASK = "ask"  # arg: question, answered by the local model using local context
    REWRITE = "rewrite"  # arg: instruction ("make it formal", "fix grammar", ...)


@dataclass(frozen=True)
class Action:
    kind: Kind
    arg: str = ""


@dataclass
class Parsed:
    text: str  # text to type (may be empty)
    actions: list[Action] = field(default_factory=list)

    @property
    def is_command(self) -> bool:
        return bool(self.actions)


# ----------------------------------------------------------------------------
# Wake word
# ----------------------------------------------------------------------------

WAKE = "yappy"
STRONG_ALIASES = {
    "yappy", "yappi", "yapi", "yappie", "yappee", "yapee", "yapy", "yeppy",
    "yeppi", "yepi", "yuppy", "yupi", "yaapi", "yaappy",
    # split-and-joined forms: "yap he", "yap pee"
    "yaphe", "yaphee", "yaphy", "yappee", "yappe",
}
# Sound-alikes accented speech often produces. They only count when a known
# command word follows.
WEAK_ALIASES = {
    "happy", "jappy", "jappi", "japi", "yabby", "yabi", "yuppie", "chappy",
    "yummy", "yap", "yup", "yati", "yeti", "yatti", "yipe",
    # two-word forms, checked as "w1 w2"
    "yeah pi", "you happy", "ya pi", "yeah happy",
}

# Second halves of a wake word the ASR split in two ("yap he", "ya pi", "you happy").
JOIN_TAILS = {"he", "hee", "pi", "pee", "py", "pie", "be", "bee", "bi", "happy", "ppy", "e"}

# Fillers a speaker may say before the wake word ("uh, okay Yappy, search ...").
LEADING_FILLERS = {"uh", "um", "er", "ah", "okay", "ok", "hey", "so", "and", "oh"}


def _clean(word: str) -> str:
    return re.sub(r"[^a-z']", "", word.lower())


# The shape of "yappy" in any spelling: y/j, a vowel, p/b, an ending vowel.
# Covers what accented speech turns into: japy, jabi, yaby, yepy, yeppi ...
# ("yep" and "yap" have no ending vowel, so they don't match.)
WAKE_SHAPE = re.compile(r"^[yj][aeiou]{1,2}h?(?:pp?|bb?)(?:y|i|ie|ee|ey|e)$")


def wake_strength(word: str) -> int:
    """2 = strong wake-word match, 1 = weak (needs a verb), 0 = not the wake word."""
    w = _clean(word)
    if not w:
        return 0
    if w in STRONG_ALIASES or WAKE_SHAPE.match(w):
        return 2
    if w in WEAK_ALIASES:
        return 1
    # Unlisted spellings: same consonant skeleton as "yappy" and close in spelling.
    if jellyfish.metaphone(w) == jellyfish.metaphone(WAKE) and JaroWinkler.similarity(w, WAKE) >= 0.84:
        return 2
    return 0


# ----------------------------------------------------------------------------
# Trigger verbs ("Yappy <verb> ...")
# ----------------------------------------------------------------------------

# Multi-word phrases are checked before single words.
VERB_PHRASES: list[tuple[tuple[str, ...], Kind]] = [
    (("look", "up"), Kind.SEARCH),
    (("look", "for"), Kind.SEARCH),
    (("find", "me"), Kind.SEARCH),
    (("tell", "me"), Kind.ASK),
    (("scratch", "that"), Kind.DELETE_LAST),
    (("delete", "that"), Kind.DELETE_LAST),
    (("make", "it"), Kind.REWRITE),
    (("make", "this"), Kind.REWRITE),
    (("fix", "this"), Kind.REWRITE),
    (("fix", "it"), Kind.REWRITE),
    (("fix", "the"), Kind.REWRITE),
    (("fix", "my"), Kind.REWRITE),
    (("translate",), Kind.REWRITE),
    (("rewrite",), Kind.REWRITE),
    (("summarize",), Kind.REWRITE),
    (("summarise",), Kind.REWRITE),
    (("search",), Kind.SEARCH),
    (("find",), Kind.SEARCH),
    (("answer",), Kind.ASK),
    (("ask",), Kind.ASK),
    (("explain",), Kind.ASK),
    (("undo",), Kind.UNDO),
    (("press",), Kind.PRESS_KEY),
]
# For REWRITE the verb words are part of the instruction ("make it formal").
KEEP_VERB_IN_ARG = {Kind.REWRITE}
# Single verbs worth fuzzy-matching ("serch", "ansver").
FUZZY_VERBS = {"search": Kind.SEARCH, "answer": Kind.ASK, "explain": Kind.ASK, "undo": Kind.UNDO,
               "translate": Kind.REWRITE, "rewrite": Kind.REWRITE, "summarize": Kind.REWRITE}
# Question words: "Yappy, what is ..." asks a question (strong wake word only).
QUESTION_WORDS = {"what", "whats", "what's", "who", "when", "where", "why", "how", "which",
                  "is", "are", "can", "could", "do", "does", "did", "should", "would", "will"}


def _match_verb(words: list[str]) -> tuple[Kind, int] | None:
    """Match a verb at the start of ``words`` (already cleaned). Returns (kind, n_words)."""
    for phrase, kind in VERB_PHRASES:
        n = len(phrase)
        if tuple(words[:n]) == phrase:
            return kind, n
    # Sound-alikes: one word ("sorch", "ancer") or two run together ("on do" -> undo).
    for n in (1, 2):
        if len(words) < n:
            break
        w = "".join(words[:n])
        if len(w) < 4:
            continue
        for verb, kind in FUZZY_VERBS.items():
            if _sounds_like(w, verb):
                return kind, n
    return None


def _phon_key(w: str) -> str:
    """Metaphone without W, leading vowels collapsed: answer/ancer/unsware -> ANSR."""
    k = jellyfish.metaphone(w).replace("W", "")
    return ("A" + k[1:]) if k[:1] in {"A", "E", "I", "O", "U"} else k


def _sounds_like(w: str, verb: str) -> bool:
    return (JaroWinkler.similarity(w, verb) >= 0.9
            or _phon_key(w) == _phon_key(verb)
            or (len(w) >= 4 and jellyfish.levenshtein_distance(w, verb) <= 1))


def _split_glued_wake(tok: "_Tok") -> list["_Tok"] | None:
    """'japymake' -> ['japy', 'make'], when the ASR runs the wake word into the verb."""
    w = tok.w
    for k in range(3, len(w) - 2):
        head, tail = w[:k], w[k:]
        if wake_strength(head) == 2 and (_match_verb([tail]) or tail in {"make", "fix", "tell", "look"}):
            return [_Tok(head, head, tok.pause), _Tok(tail, tail, None)]
    return None


# ----------------------------------------------------------------------------
# Keys and trailing commands
# ----------------------------------------------------------------------------

KEYS = {
    "enter": "enter", "return": "enter", "inter": "enter", "enta": "enter", "entre": "enter",
    "tab": "tab", "escape": "escape", "esc": "escape", "space": "space",
    "backspace": "backspace", "delete": "backspace", "up": "up", "down": "down",
}

# What ASR often makes of "press enter" said quickly. Only trusted after a clear
# pause, since "present" is a normal word.
ENTER_SOUNDALIKES = {"presenter", "present", "prisenter", "presenta", "presentar", "prisent", "presente"}

# Phrases that count only at the end of an utterance (or as the whole utterance).
TRAILING: list[tuple[tuple[str, ...], Action]] = [
    (("new", "paragraph"), Action(Kind.NEW_PARAGRAPH)),
    (("next", "paragraph"), Action(Kind.NEW_PARAGRAPH)),
    (("new", "line"), Action(Kind.NEW_LINE)),
    (("next", "line"), Action(Kind.NEW_LINE)),
    (("scratch", "that"), Action(Kind.DELETE_LAST)),
    (("delete", "that"), Action(Kind.DELETE_LAST)),
]


@dataclass
class _Tok:
    raw: str  # original token, punctuation included
    w: str  # cleaned, lowercased
    pause: float | None = None  # silence before this word, if known


def _tokens(text: str, pauses: list[float] | None = None) -> list[_Tok]:
    raw = text.split()
    if pauses is not None and len(pauses) != len(raw):
        pauses = None  # can't align; fall back to text-only rules
    toks = [_Tok(m, _clean(m), pauses[i] if pauses else None) for i, m in enumerate(raw)]
    return [t for t in toks if t.w]


def _join(toks: list[_Tok]) -> str:
    return " ".join(t.raw for t in toks)


def _strip_edges(s: str) -> str:
    """Trim the punctuation left behind where a command was cut off. Keeps ? and !."""
    return s.strip().strip(",.;:-").strip()


def _press_key(words: list[str]) -> str | None:
    """'press enter' / 'press the enter key' / 'hit enter' -> 'enter'."""
    rest = [w for w in words if w not in {"the", "a", "key", "button"}]
    if rest and rest[0] in KEYS and len(rest) == 1:
        return KEYS[rest[0]]
    return None


def _trailing(toks: list[_Tok]) -> tuple[list[_Tok], list[Action]]:
    """Peel trailing commands off the end. Several can stack ("... new line press enter")."""
    actions: list[Action] = []
    while toks:
        words = [t.w for t in toks]
        hit = None
        # press/hit <key>, optionally "press the enter key"
        for start in range(max(0, len(words) - 4), len(words)):
            if words[start] in {"press", "hit"}:
                key = _press_key(words[start + 1:])
                if key:
                    hit = (start, Action(Kind.PRESS_KEY, key))
                    break
        if hit is None:
            for phrase, action in TRAILING:
                n = len(phrase)
                if len(words) >= n and tuple(words[-n:]) == phrase:
                    hit = (len(words) - n, action)
                    break
        if hit is None:
            # "presenter." / "present it." after a clear pause (timings required).
            for n in (1, 2):
                if len(words) >= n and words[-n] in ENTER_SOUNDALIKES:
                    start = len(words) - n
                    if n == 2 and words[-1] not in {"it", "there", "that", "her"}:
                        continue
                    if toks[start].pause is not None and (start == 0 or toks[start].pause >= PAUSE_S):
                        hit = (start, Action(Kind.PRESS_KEY, "enter"))
                        break
        if hit is None:
            break
        start, action = hit
        # Said mid-sentence without a pause: it's part of the text, not a command.
        if start > 0 and toks[start].pause is not None:
            needed = PAUSE_AFTER_PUNCT_S if toks[start - 1].raw[-1] in ".,;:!?" else PAUSE_S
            if toks[start].pause < needed:
                break
        actions.insert(0, action)
        toks = toks[:start]
    return toks, actions


# ----------------------------------------------------------------------------
# Entry point
# ----------------------------------------------------------------------------


def route(transcript: "Transcript", audio: "np.ndarray | None" = None) -> Parsed:
    """Parse an ASR transcript, using word timings and audio for pauses when available."""
    if transcript.words and audio is not None:
        from yappy.pauses import pauses_before

        text = " ".join(w.text for w in transcript.words)
        return parse(text, pauses_before(transcript.words, audio))
    return parse(transcript.text)


def parse(transcript: str, pauses: list[float] | None = None) -> Parsed:
    """``pauses``: seconds of silence before each whitespace-separated word, if known."""
    toks = _tokens(transcript, pauses)
    if not toks:
        return Parsed("")

    # 1. Trigger command: optional fillers, wake word, then the command.
    i = 0
    while i < len(toks) - 1 and toks[i].w in LEADING_FILLERS:
        i += 1
    if not wake_strength(toks[i].raw) and (split := _split_glued_wake(toks[i])):
        toks = toks[:i] + split + toks[i + 1:]
    # Allow a split wake word: "yap he", "yeah pi".
    strength, wake_len = wake_strength(toks[i].raw), 1
    if strength < 2 and i + 1 < len(toks) and toks[i + 1].w in JOIN_TAILS:
        joined = toks[i].w + toks[i + 1].w
        s = wake_strength(joined) or (1 if f"{toks[i].w} {toks[i + 1].w}" in WEAK_ALIASES else 0)
        if s > strength:
            strength, wake_len = s, 2
    if strength:
        rest = toks[i + wake_len:]
        trig = _trigger(rest, strong=strength == 2)
        if trig is not None:
            return trig

    # 2. Plain dictation, maybe ending in trailing commands.
    body, actions = _trailing(toks)
    if not actions:
        return Parsed(transcript.strip())
    return Parsed(_strip_edges(_join(body)), actions)


def _trigger(rest: list[_Tok], strong: bool) -> Parsed | None:
    words = [t.w for t in rest]
    if not words:
        # The wake word alone: open the assistant with no query.
        return Parsed("", [Action(Kind.ASK, "")]) if strong else None

    verb = _match_verb(words)
    if verb:
        kind, n = verb
        if kind is Kind.PRESS_KEY:
            key = _press_key(words[n:])
            return Parsed("", [Action(Kind.PRESS_KEY, key)]) if key else None
        if kind in (Kind.UNDO, Kind.DELETE_LAST):
            return Parsed("", [Action(kind)])
        arg_toks = rest if kind in KEEP_VERB_IN_ARG else rest[n:]
        return Parsed("", [Action(kind, _strip_edges(_join(arg_toks)))])

    if strong:
        # "Yappy, what's the address of ..." / "Yappy the meeting notes from Monday"
        return Parsed("", [Action(Kind.ASK, _strip_edges(_join(rest)))])
    return None
