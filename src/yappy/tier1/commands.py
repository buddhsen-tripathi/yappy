"""Synthetic command clips for Tier-1 training (macOS only: uses ``say``).

The point: put "Yappy" and the command phrases into the acoustic model, said
at the start of a request or after a pause at the end of dictation, plus hard
negatives ("happy", "yeah, pick it up", "press enter" mid-sentence) so the
model doesn't start hearing "Yappy" everywhere.

Disjoint from the eval set (``yappy.data.commands_synth``):
  * voices: none of the 11 eval voices is used (checked at build time)
  * text: eval sentences and their arguments are excluded from the templates

Two kinds of clip:
  * tts      the whole utterance from one ``say`` voice, at a random rate
  * splice   a real accented training clip + 250-700 ms of silence + a TTS
             trailing command. Real accent, real pause; only the command is TTS.
             Requires the real-speech manifests (``--splice-from``).

Targets follow Parakeet's own style (case and punctuation), e.g.
"Yappy, search the invoice from March." / "See you tomorrow. Press enter."

There is no Arabic training voice on macOS except Majed, who is an eval voice.
Arabic only appears here through splices of real Arabic-accented speech.
"""

from __future__ import annotations

import json
import random
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np

from yappy.tier1 import manifest as M

# Eval voices live in yappy.data.commands_synth.VOICES; these are all different voices.
TRAIN_VOICES = {
    "spanish": [f"{n} (Spanish ({c}))" for n in ("Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko", "Sandy",
                                                  "Shelley") for c in ("Spain", "Mexico")],
    "eastern_european": ["Zosia", "Lana", "Laura", "Tünde"],
    "other_l2": ["Aman", "Tara"],
    "native": [f"{n} (English ({c}))" for n in ("Eddy", "Flo", "Reed", "Rocko", "Sandy", "Shelley")
               for c in ("US", "UK")] + ["Karen", "Moira", "Tessa", "Albert", "Fred", "Kathy", "Ralph"],
}

# Arguments; the eval set's ("this", "the contract from Lagos", "what did Maria say about the deadline",
# "make it more formal", "translate this to Spanish") are not used.
SEARCH_ARGS = ["the invoice from March", "my notes on the budget", "the email from Tunde", "flights to Madrid",
               "the meeting with Fatima", "the slides for Monday", "the report from Bucharest",
               "the contract with Kowalski", "last week's minutes", "the shipping address", "that PDF",
               "the onboarding doc", "the price list", "the Warsaw office number", "Ahmed's proposal",
               "the release notes", "the lease agreement", "the quarterly numbers", "Chioma's message",
               "the hotel booking"]
ASK_ARGS = ["when is the deadline for the grant", "what did Ana say about the launch",
            "who is presenting on Friday", "how much did we spend in April", "what is the agenda for today",
            "which client asked for a refund", "did Olumide reply to the offer",
            "what time is the call with Cairo", "summarize this thread", "explain this paragraph"]
REWRITE_ARGS = ["make this shorter", "make it sound friendlier", "fix the grammar", "rewrite this politely",
                "turn this into bullet points", "translate this to French", "translate this into Polish",
                "summarize this", "make it more professional", "rewrite this for a customer"]
DICTATION = ["I will call you back after lunch", "the files are in the shared folder",
             "thank you for the quick reply", "we can move the meeting to Thursday",
             "please find the updated draft attached", "let me know if this works for you",
             "I have reviewed the numbers and they look fine", "the delivery should arrive tomorrow",
             "can we talk about this on Monday", "I agree with your proposal",
             "the payment went through this morning", "sorry for the late response"]
TRAILING = [("press enter", "Press enter."), ("new line", "New line."), ("new paragraph", "New paragraph."),
            ("scratch that", "Scratch that."), ("press tab", "Press tab.")]
NEGATIVES = ["I am so happy with the results", "happy new year to the whole team",
             "yeah, pick it up on your way home", "yep, I will search for it later",
             "you happy with the answer", "the answer is in the new line of the report",
             "to undo it you press enter twice", "she was happy to translate the letter",
             "yes, I will rewrite the summary", "a new paragraph starts after the quote",
             "please scratch that item off the list"]


def _cap(s: str) -> str:
    return s[:1].upper() + s[1:]


def _end(s: str) -> str:
    return s if s[-1:] in ".?!" else s + ("?" if s.split()[0] in {"when", "what", "who", "how", "which", "did"}
                                         else ".")


def templates() -> list[tuple[str, str]]:
    """(spoken text for `say`, target transcript). '|' = a pause."""
    out = []
    for a in SEARCH_ARGS:
        out += [(f"Yappy | search {a}", f"Yappy, search {a}."), (f"Yappy search {a}", f"Yappy, search {a}.")]
    for a in ASK_ARGS:
        out.append((f"Yappy {a}", f"Yappy, {_end(a)}"))
    for a in REWRITE_ARGS:
        out.append((f"Yappy | {a}", f"Yappy, {_end(a)}"))
    out += [("Yappy | answer", "Yappy, answer."), ("Yappy answer this", "Yappy, answer this."),
            ("Yappy | undo", "Yappy, undo."), ("Yappy | search", "Yappy, search."),
            ("Yappy | search that", "Yappy, search that.")]
    for d in DICTATION:
        for spoken, target in TRAILING:
            out.append((f"{d} | {spoken}", f"{_cap(d)}. {target}"))
    out += [(s, _cap(s)) for s, _ in TRAILING]
    out += [(n, _end(_cap(n))) for n in NEGATIVES]
    return out


def _say(text: str, voice: str, rate: int, path: Path) -> np.ndarray:
    spoken = text.replace("|", f"[[slnc {random.randint(250, 600)}]]")
    subprocess.run(["say", "-v", voice, "-r", str(rate), "--data-format=LEI16@16000", "-o", str(path), spoken],
                   check=True, capture_output=True)
    audio, sr = M.decode(path)
    return M.to_16k(audio, sr)


def _check_voices() -> None:
    from yappy.data.commands_synth import VOICES as EVAL

    have = subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout
    for voices in TRAIN_VOICES.values():
        for v in voices:
            assert v.split(" (")[0] not in EVAL.values(), f"{v} is an eval voice"
            assert v.split(" (")[0] in have, f"voice {v} is not installed (System Settings > Accessibility > Spoken Content)"


def build(root: Path, n_tts: int = 2500, n_splice: int = 1000, splice_from: list[Path] | None = None,
          seed: int = 0) -> list[dict]:
    """Render ``n_tts`` TTS clips and ``n_splice`` spliced clips into ``<root>/commands_train.jsonl``."""
    from yappy.data.commands_synth import CASES

    _check_voices()
    rng = random.Random(seed)
    random.seed(seed)
    eval_texts = {M.norm_key(c["say"].replace("|", " ")) for c in CASES}
    tpl = [t for t in templates() if M.norm_key(t[0].replace("|", " ")) not in eval_texts]
    voices = [(g, v) for g, vs in TRAIN_VOICES.items() for v in vs]
    adir = root / "audio" / "commands"
    adir.mkdir(parents=True, exist_ok=True)
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        tmpf = Path(tmp) / "x.wav"
        for i in range(n_tts):
            spoken, target = tpl[i % len(tpl)] if i < len(tpl) else rng.choice(tpl)
            group, voice = rng.choice(voices)
            rel = Path("audio/commands") / f"tts_{i:05d}.flac"
            if not (root / rel).exists():
                audio = _say(spoken, voice, rng.randint(150, 230), tmpf)
                audio = np.concatenate([np.zeros(rng.randint(800, 4800), np.float32), audio,
                                        np.zeros(rng.randint(800, 4800), np.float32)])
                M.write_flac(_degrade(audio, rng), root / rel)
            d = M.convert(root / rel, root / rel)
            rows.append(M.row(rel, target, d, f"tts:{voice}", "commands_tts", "commands", accent=group))

    M.write_jsonl(root / "commands_train.jsonl", rows)
    print(f"  commands: {M.summary(rows)}", flush=True)
    render_bank(root)
    if n_splice and splice_from:
        rows += splice(root, n_splice, splice_from, seed)
    return rows


BANK_RATES = (160, 190, 220)


def render_bank(root: Path, rates=BANK_RATES) -> list[dict]:
    """Mac only (needs ``say``): every trailing command in every training voice at a few rates.

    ``commands_bank.jsonl`` + ``audio/commands/bank/`` are copied to the GPU box, where
    ``splice`` attaches them to real accented speech without needing ``say`` (~615 short clips).
    """
    _check_voices()
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        tmpf = Path(tmp) / "x.wav"
        for spoken, target in TRAILING:
            for group, vs in TRAIN_VOICES.items():
                for v in vs:
                    for rate in rates:
                        slug = re.sub(r"[^a-z0-9]+", "_", f"{spoken}_{v}_{rate}".lower()).strip("_")
                        rel = Path("audio/commands/bank") / f"{slug}.flac"
                        if not (root / rel).exists():
                            M.write_flac(_say(spoken, v, rate, tmpf), root / rel)
                        rows.append({"audio_filepath": str(rel), "spoken": spoken, "target": target,
                                     "voice": v, "group": group, "rate": rate})
    M.write_jsonl(root / "commands_bank.jsonl", rows)
    print(f"  command bank: {len(rows)} clips", flush=True)
    return rows


def _splice_one(job) -> float | None:
    src, cmd, dst, gap_s, seed = job
    rng = random.Random(seed)
    speech, sr = M.decode(src)
    speech = M.to_16k(speech, sr)
    c, csr = M.decode(cmd)
    c = M.to_16k(c, csr)
    c = c * (np.abs(speech).max() + 1e-6) / (np.abs(c).max() + 1e-6) * rng.uniform(0.6, 1.0)  # match level
    gap = np.zeros(int(gap_s * M.SAMPLE_RATE), np.float32)
    lead = np.zeros(rng.randint(800, 4800), np.float32)
    M.write_flac(_degrade(np.concatenate([lead, speech, gap, c, lead]), rng), Path(dst))
    return M.convert(Path(dst), Path(dst), max_sec=30.0)


def splice(root: Path, n_splice: int, splice_from: list[Path], seed: int = 0, workers: int = 8) -> list[dict]:
    """Real accented training speech + a trailing command from the bank -> ``commands_splice.jsonl``.

    Runs anywhere (no ``say``): needs ``commands_bank.jsonl`` from ``render_bank``. The real
    speaker's id is kept (their clips are train-only already, so speaker-disjointness holds) and
    ``cmd_voice`` records the bank voice, so ``mix`` can keep dev-held TTS voices out of train.
    """
    root = Path(root)
    bank = M.read_jsonl(root / "commands_bank.jsonl")
    pool = [(r, Path(m)) for m in splice_from for r in M.read_jsonl(Path(m))
            if r["group"] in {"nigerian", "spanish", "arabic", "eastern_european"} and r["duration"] <= 12]
    if not pool:
        raise ValueError(f"no accented training rows to splice from in {splice_from}")
    rng = random.Random(seed + 1)
    jobs, metas = [], []
    for i in range(n_splice):
        r, m = rng.choice(pool)
        b = rng.choice(bank)
        rel = Path("audio/commands") / f"splice_{i:05d}.flac"
        jobs.append((str(M.resolve(r, m)), str(root / b["audio_filepath"]), str(root / rel),
                     rng.uniform(0.25, 0.7), seed * 1_000_003 + i))
        text = r["text"].rstrip()
        text = text if text[-1:] in ".?!" else text + "."
        metas.append((rel, f"{text} {b['target']}", r, f"tts:{b['voice']}"))
    durs = M.parallel_map(_splice_one, jobs, workers, "splice")
    rows = [M.row(rel, text, d, r["speaker"], "commands_splice", "commands", accent=r["group"], cmd_voice=cv)
            for (rel, text, r, cv), d in zip(metas, durs) if d]
    M.write_jsonl(root / "commands_splice.jsonl", rows)
    print(f"  spliced commands: {M.summary(rows)}", flush=True)
    return rows


def _degrade(audio: np.ndarray, rng: random.Random) -> np.ndarray:
    """Make TTS a little less pristine: random gain, light noise, sometimes a phone-ish band limit."""
    out = audio * rng.uniform(0.3, 1.0)
    snr_db = rng.uniform(15, 40)
    p = float(np.mean(out ** 2)) + 1e-10
    out = out + np.random.default_rng(rng.randint(0, 2**31)).normal(0, np.sqrt(p / 10 ** (snr_db / 10)), len(out))
    if rng.random() < 0.3:
        import soxr

        out = soxr.resample(soxr.resample(out, 16000, 8000), 8000, 16000)[: len(out)]
    return out.astype(np.float32)


if __name__ == "__main__":
    import sys

    print(json.dumps(M.summary(build(Path(sys.argv[1] if len(sys.argv) > 1 else "data/tier1"))), indent=1))
