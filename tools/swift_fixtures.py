#!/usr/bin/env python3
"""Golden fixtures for the Swift app's ports (app/Tests/YappyTests/Fixtures).

    uv run python tools/swift_fixtures.py            # everything (loads the CoreML bundle: ~1 GB RAM)
    uv run python tools/swift_fixtures.py --no-asr   # skip the end-to-end transcripts

The Swift app re-implements the command router, pause detector, phonetic matching and phrase
boosting. These fixtures are what the Python reference produces for the same inputs, so
`swift test` checks the ports against it instead of against a re-reading of the code.
"""

from __future__ import annotations

import argparse
import ast
import json
import sys
from pathlib import Path

import jellyfish
import numpy as np
from rapidfuzz.distance import JaroWinkler

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from yappy import boosting, commands  # noqa: E402
from yappy.asr import Word  # noqa: E402
from yappy.pauses import pauses_before  # noqa: E402

OUT = ROOT / "app" / "Tests" / "YappyTests" / "Fixtures"
BUNDLE = ROOT / "exports" / "yappy-0.1-beta-coreml"
CLIPS = [
    "data/commands_synth/native_us_00.wav",  # trailing "press enter" after a pause
    "data/commands_synth/native_us_08.wav",  # "Yappy search ..."
    "data/commands_synth/native_us_16.wav",  # "press enter" mid-sentence: stays text
    "data/commands_synth/spanish_mx_10.wav",  # accented "Yappy what did Maria say ..."
]


def _dump(name: str, obj, compact: bool = False) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    text = json.dumps(obj, ensure_ascii=False, separators=(",", ":")) if compact else json.dumps(obj, indent=1, ensure_ascii=False)
    (OUT / name).write_text(text + "\n")
    print(f"wrote {name}")


def _parsed(p: commands.Parsed) -> dict:
    return {"text": p.text, "actions": [{"kind": a.kind.value, "arg": a.arg} for a in p.actions]}


def _test_strings() -> list[str]:
    """Every string literal in tests/test_commands.py that looks like an utterance."""
    tree = ast.parse((ROOT / "tests" / "test_commands.py").read_text())
    out = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and " " in node.value.strip():
            out.append(node.value)
    return out


def _says() -> list[str]:
    rows = [json.loads(l) for l in (ROOT / "data" / "commands_synth" / "manifest.jsonl").read_text().splitlines()]
    return sorted({r["say"] for r in rows})


WORDS = sorted({
    *commands.STRONG_ALIASES, *(w for w in commands.WEAK_ALIASES if " " not in w), *commands.JOIN_TAILS,
    *commands.FUZZY_VERBS, *commands.KEYS, *commands.ENTER_SOUNDALIKES, *commands.QUESTION_WORDS,
    "yappy", "japymake", "yepisorch", "japiondo", "ancer", "enzver", "serch", "ansver", "sorch", "undo", "ondo",
    "knight", "gnome", "pneumonia", "wright", "aesop", "science", "school", "church", "chess", "ghost", "laugh",
    "thumb", "dumb", "edge", "judge", "badge", "phone", "physics", "quick", "shoe", "nation", "patio", "match",
    "watch", "which", "whale", "wrong", "xylophone", "xenon", "box", "yes", "yellow", "zebra", "lagos", "maria",
    "summarise", "summarize", "translate", "rewrite", "explain", "answer", "search", "it's", "don't", "aaa", "cc",
    "acacia", "accent", "mcclain", "sign", "signed", "gnat", "light", "night", "high", "hugh", "ghana", "ciao",
    "facial", "special", "tiara", "tch", "bbc", "comb", "plumber", "happy", "jappy", "yabby", "yeti", "yap", "yup",
})


def phonetics() -> None:
    targets = ["yappy", *commands.FUZZY_VERBS]
    _dump("phonetics.json", {
        "metaphone": {w: jellyfish.metaphone(w) for w in WORDS},
        "phon_key": {w: commands._phon_key(w) for w in WORDS},
        "jaro_winkler": [[w, t, JaroWinkler.similarity(w, t)] for w in WORDS for t in targets],
        "levenshtein": [[w, t, jellyfish.levenshtein_distance(w, t)] for w in WORDS for t in targets],
        "wake_strength": {w: commands.wake_strength(w) for w in WORDS},
    })


def router() -> None:
    cases = []
    for text in [*_test_strings(), *_says()]:
        cases.append({"text": text, "pauses": None, "expect": _parsed(commands.parse(text))})
    # Pause-aware cases: the explicit ones from the tests, then every synthetic command said
    # with and without a pause before its last two words.
    explicit = [
        ("Send it to Sam press enter", [0, 0, 0, 0, 0.4, 0.05]),
        ("Can you please press enter", [0, 0, 0, 0.05, 0.05]),
        ("press enter", [0.0, 0.02]),
        ("Send it press enter", [0.0, 0.1]),
        ("Send the report to Maria tomorrow morning. Press enter.", [0.0, 0.03, 0.02, 0.0, 0.0, 0.0, 0.09, 0.23, 0.2]),
        ("I told her to press enter", [0, 0, 0, 0, 0.2, 0.1]),
        ("Thanks so much, see you tomorrow, presenter.", [0, 0, 0, 0, 0, 0, 0.45]),
        ("Thanks so much, see you tomorrow, presenter.", [0, 0, 0, 0, 0, 0, 0.05]),
        ("Here is your present it", [0, 0, 0, 0.5, 0.1]),
    ]
    for say in _says():
        n = len(say.split())
        if n >= 3:
            for gap in (0.05, 0.4):
                explicit.append((say, [0.0] * (n - 2) + [gap, 0.05]))
    for text, pauses in explicit:
        cases.append({"text": text, "pauses": [float(p) for p in pauses],
                      "expect": _parsed(commands.parse(text, [float(p) for p in pauses]))})
    _dump("router.json", cases)


def _synth(spec: list[dict]) -> np.ndarray:
    parts = []
    for seg in spec:
        t = np.arange(int(16000 * seg["sec"])) / 16000
        parts.append((seg["amp"] * np.sin(2 * np.pi * seg["freq"] * t)).astype(np.float32))
    return np.concatenate(parts)


def pauses() -> None:
    tone = lambda s: {"sec": s, "freq": 220.0, "amp": 0.3}  # noqa: E731
    hush = lambda s: {"sec": s, "freq": 50.0, "amp": 1e-4}  # noqa: E731
    cases = [
        ([tone(0.5), hush(0.4), tone(0.5), tone(0.5)], [("a", 0.0, 0.9), ("b", 0.9, 1.4), ("c", 1.4, 1.9)]),
        ([hush(0.2), tone(0.6), hush(0.25), tone(0.3), hush(0.6), tone(0.4), hush(0.1)],
         [("x", 0.2, 0.8), ("y", 1.05, 1.35), ("z", 1.95, 2.35)]),
        ([tone(0.3), hush(0.1), tone(0.3), hush(0.05), tone(0.3)], [("a", 0.0, 0.3), ("b", 0.4, 0.7), ("c", 0.75, 1.05)]),
        ([tone(1.0)], [("only", 0.0, 1.0)]),
    ]
    out = []
    for spec, words in cases:
        audio = _synth(spec)
        ws = [Word(t, s, e) for t, s, e in words]
        out.append({"segments": spec, "words": [{"text": t, "start": s, "end": e} for t, s, e in words],
                    "pauses": pauses_before(ws, audio)})
    _dump("pauses.json", out)


def _greedy_tokens(text: str, vocab: list[str]) -> list[int]:
    """Longest-match pieces (not the real tokenizer: any valid token sequence will do)."""
    index = {p: i for i, p in enumerate(vocab)}
    s, out, i = text.replace(" ", "▁"), [], 0
    while i < len(s):
        for j in range(len(s), i, -1):
            if s[i:j] in index:
                out.append(index[s[i:j]])
                i = j
                break
        else:
            raise ValueError(f"no piece for {s[i:]!r}")
    return out


def boost() -> None:
    vocab_map = json.loads((BUNDLE / "parakeet_v3_vocab.json").read_text())
    vocab = [vocab_map[str(i)] for i in range(len(vocab_map))]
    phrases = ["▁Yappy search this", "▁yappy new line", "▁please press enter", "▁new paragraph now",
               "▁scratch that", "▁Yap py undo", "▁searching", "▁Привет search"]
    candidates = sorted(set(range(3, 260)) | {i for p in phrases for i in _greedy_tokens(p, vocab)}
                        | set([i for i, v in enumerate(vocab) if not v.replace("▁", "").isascii()][:40])
                        | set(range(8100, 8192)))
    profiles = {
        "finetuned": (boosting.apply_profile(boosting.APP_KEYTERMS, 0.0, 3.0), True),
        "base": (dict(boosting.APP_KEYTERMS), True),
        "english_only": ({}, True),
        "phrases_only": (boosting.apply_profile(boosting.APP_KEYTERMS, 0.0, 3.0), False),
    }
    out = {"candidates": candidates, "profiles": {}}
    from parakeet_mlx.boost import advance

    for name, (keyterms, eng) in profiles.items():
        m = boosting.machine(keyterms, vocab, eng)
        seqs = []
        for p in phrases:
            ids = _greedy_tokens(p, vocab)
            state, steps = m.start, []
            for tid in ids:
                steps.append([round(advance(m, state, c)[1], 6) for c in candidates])
                state, _ = advance(m, state, tid)
            seqs.append({"phrase": p, "tokens": ids, "deltas": steps})
        out["profiles"][name] = {"keyterms": keyterms, "english_only": eng, "sequences": seqs}
    _dump("boost.json", out, compact=True)


def transcripts() -> None:
    from yappy.asr import ParakeetCoreML
    from yappy.audio import load_file

    model = ParakeetCoreML("yappy-0.1-beta", root=BUNDLE)
    out = []
    for rel in CLIPS:
        audio = load_file(ROOT / rel)
        tr = model.transcribe(audio, boosting.APP_KEYTERMS, english_only=True)
        out.append({
            "clip": rel, "text": tr.text,
            "words": [{"text": w.text, "start": w.start, "end": w.end} for w in tr.words],
            "pauses": pauses_before(tr.words, audio) if tr.words else [],
            "route": _parsed(commands.route(tr, audio)),
        })
        print(f"  {rel}: {tr.text!r}")
    _dump("transcripts.json", {"bundle": "exports/yappy-0.1-beta-coreml", "decoding": model.decoding, "clips": out})


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-asr", action="store_true")
    a = ap.parse_args()
    phonetics()
    router()
    pauses()
    boost()
    if not a.no_asr:
        transcripts()
