"""Synthetic command clips for training, from one of two TTS engines.

The point: put "Yappy" and the command phrases into the acoustic model, said
at the start of a request or after a pause at the end of dictation, plus hard
negatives ("happy", "yeah, pick it up", "press enter" mid-sentence) so the
model doesn't start hearing "Yappy" everywhere.

Engines (``--engine``):
  kokoro  Kokoro-82M (``hexgrad/Kokoro-82M``, Apache-2.0). Runs anywhere (CPU is fine, so the GPU
          box can build everything), and its clips are commercial-clean: ``mix --commercial-only``
          accepts them. US, UK, Indian, Spanish, Brazilian and Italian voices, all reading English
          phonemes. The release (``yappy-0.1-beta``) uses this. Needs ``uv sync --extra tts``.
  say     macOS system voices. Mac only, and Apple's licence allows personal, non-commercial use only,
          so ``--commercial-only`` refuses these clips. Lab runs only.

Disjoint from the eval set (``yappy.evalsets.commands_synth``, macOS voices):
  * voices: no eval voice is used (Kokoro's are a different engine; ``say`` voices are checked)
  * text: eval sentences and their arguments are excluded from the templates
Train and dev are voice-disjoint too: ``mix.split_commands`` holds out whole voices, per accent.

Two kinds of clip, from either engine:
  * tts      the whole utterance in one voice, at a random speed
  * splice   a real accented training clip + 250-700 ms of silence + a TTS
             trailing command. Real accent, real pause; only the command is TTS.
             Needs the real-speech manifests (``--splice-from``). With Kokoro, only
             CC0 / CC BY 4.0 speech is spliced, so the clip stays commercial-clean.
Both get the same realism: random gain, light noise, sometimes a phone-like band limit.

Outputs (per engine):
  say     commands_train.jsonl, commands_bank.jsonl, commands_splice.jsonl, audio/commands/
  kokoro  commands_kokoro.jsonl, commands_kokoro_bank.jsonl, commands_kokoro_splice.jsonl,
          audio/commands_kokoro/

Targets follow Parakeet's own style (case and punctuation), e.g.
"Yappy, search the invoice from March." / "See you tomorrow. Press enter."

Arabic, Nigerian and Eastern European accents come from splices of real speech: neither engine
has a training voice for them (macOS's one Arabic voice, Majed, is an eval voice).
"""

from __future__ import annotations

import json
import random
import re
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from yappy.trainset import manifest as M
from yappy.trainset.sources import commercial_ok

# Eval voices live in yappy.evalsets.commands_synth.VOICES; these are all different voices.
TRAIN_VOICES = {
    "spanish": [f"{n} (Spanish ({c}))" for n in ("Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko", "Sandy",
                                                  "Shelley") for c in ("Spain", "Mexico")],
    "eastern_european": ["Zosia", "Lana", "Laura", "Tünde"],
    "other_l2": ["Aman", "Tara"],
    "native": [f"{n} (English ({c}))" for n in ("Eddy", "Flo", "Reed", "Rocko", "Sandy", "Shelley")
               for c in ("US", "UK")] + ["Karen", "Moira", "Tessa", "Albert", "Fred", "Kathy", "Ralph"],
}

# Kokoro-82M v1.0 voices (VOICES.md), by accent. Every voice reads English phonemes (misaki's US or UK
# G2P), so the non-English voices give English with that voice's timbre and prosody, not a full
# accent. Left out: the "santa" character voices, ff_siwis (trained on CC BY data, which would add an
# attribution chain), and the Japanese and Chinese voices (they handle English phonemes poorly).
KOKORO_VOICES = {
    "us": ["af_heart", "af_alloy", "af_aoede", "af_bella", "af_jessica", "af_kore", "af_nicole", "af_nova",
           "af_river", "af_sarah", "af_sky", "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam",
           "am_michael", "am_onyx", "am_puck"],
    "uk": ["bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george", "bm_lewis"],
    "indian": ["hf_alpha", "hf_beta", "hm_omega", "hm_psi"],
    "spanish": ["ef_dora", "em_alex"],
    "brazilian": ["pf_dora", "pm_alex"],
    "italian": ["if_sara", "im_nicola"],
}
KOKORO_REPO = "hexgrad/Kokoro-82M"
KOKORO_SR = 24000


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


# ----------------------------------------------------------------------------
# Engines
# ----------------------------------------------------------------------------


@dataclass(frozen=True)
class Engine:
    name: str
    source: str          # TTS clips (also the manifest's licence key in sources.LICENSES)
    splice_source: str   # real speech + a TTS command
    manifest: str        # <root>/<manifest>.jsonl: the TTS clips
    bank: str            # <root>/<bank>.jsonl: every trailing command in every voice
    audio: str           # audio folder under <root>
    prefix: str          # voice ids are "<prefix>:<voice>"


ENGINES = {
    "say": Engine("say", "commands_tts", "commands_splice", "commands_train", "commands_bank",
                  "audio/commands", "tts"),
    "kokoro": Engine("kokoro", "commands_kokoro", "commands_kokoro_splice", "commands_kokoro",
                     "commands_kokoro_bank", "audio/commands_kokoro", "kokoro"),
}


class SayVoices:
    """macOS ``say``. Speed is in words per minute."""

    voices = TRAIN_VOICES
    variants = (160, 190, 220)  # bank rates

    def check(self) -> None:
        from yappy.evalsets.commands_synth import VOICES as EVAL

        have = subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout
        for voices in TRAIN_VOICES.values():
            for v in voices:
                assert v.split(" (")[0] not in EVAL.values(), f"{v} is an eval voice"
                assert v.split(" (")[0] in have, \
                    f"voice {v} is not installed (System Settings > Accessibility > Spoken Content)"

    def random_variant(self, rng: random.Random) -> int:
        return rng.randint(150, 230)

    def __call__(self, spoken: str, voice: str, rate: int, rng: random.Random) -> np.ndarray:
        text = re.sub(r"\s*\|\s*", lambda _: f" [[slnc {rng.randint(250, 600)}]] ", spoken)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "x.wav"
            subprocess.run(["say", "-v", voice, "-r", str(rate), "--data-format=LEI16@16000", "-o", str(path), text],
                           check=True, capture_output=True)
            audio, sr = M.decode(path)
        return M.to_16k(audio, sr)


class KokoroVoices:
    """Kokoro-82M. Speed is a multiplier; a pause ("|") is real silence between separately spoken parts."""

    voices = KOKORO_VOICES
    variants = (0.85, 1.0, 1.15)  # bank speeds

    def __init__(self, device: str | None = None):
        self.device = device
        self._model = None
        self._pipelines: dict[str, object] = {}

    def check(self) -> None:
        try:
            import kokoro  # noqa: F401
        except ImportError as e:
            raise SystemExit("Kokoro is not installed: `uv sync --extra tts` (or `pip install kokoro`)") from e

    def random_variant(self, rng: random.Random) -> float:
        return round(rng.uniform(0.85, 1.2), 2)

    @staticmethod
    def g2p(voice: str) -> str:
        """misaki lang code: UK English phonemes for UK and Indian voices, US English for the rest."""
        return "b" if voice[0] in "bh" else "a"

    def _pipeline(self, lang: str):
        from kokoro import KModel, KPipeline

        if self._model is None:
            self._model = KModel(repo_id=KOKORO_REPO).eval()
            if self.device:
                self._model = self._model.to(self.device)
        if lang not in self._pipelines:
            self._pipelines[lang] = KPipeline(lang_code=lang, repo_id=KOKORO_REPO, model=self._model)
        return self._pipelines[lang]

    def speak(self, text: str, voice: str, speed: float) -> np.ndarray:
        chunks = []
        for r in self._pipeline(self.g2p(voice))(text, voice=voice, speed=speed):
            a = r.audio if hasattr(r, "audio") else r[2]
            if a is not None:
                chunks.append(np.asarray(a.detach().cpu() if hasattr(a, "detach") else a, np.float32).reshape(-1))
        if not chunks:
            raise RuntimeError(f"Kokoro produced no audio for {text!r} ({voice})")
        return M.to_16k(np.concatenate(chunks), KOKORO_SR)

    def __call__(self, spoken: str, voice: str, speed: float, rng: random.Random) -> np.ndarray:
        out = []
        for i, part in enumerate(p.strip() for p in spoken.split("|") if p.strip()):
            if i:
                out.append(np.zeros(int(rng.uniform(0.25, 0.6) * M.SAMPLE_RATE), np.float32))
            out.append(self.speak(part, voice, speed))
        return np.concatenate(out)


def voices_for(engine: str):
    return {"say": SayVoices, "kokoro": KokoroVoices}[engine]()


# ----------------------------------------------------------------------------
# Building
# ----------------------------------------------------------------------------


def build(root: Path, n_tts: int = 2500, n_splice: int = 1000, splice_from: list[Path] | None = None,
          seed: int = 0, engine: str = "kokoro", synth=None) -> list[dict]:
    """Render ``n_tts`` TTS clips (``<engine manifest>.jsonl``), the trailing-command bank, and, with
    ``splice_from``, ``n_splice`` spliced clips. ``synth`` replaces the engine's voices (tests)."""
    from yappy.evalsets.commands_synth import CASES

    eng, synth = ENGINES[engine], synth or voices_for(engine)
    synth.check()
    root = Path(root)
    rng = random.Random(seed)
    eval_texts = {M.norm_key(c["say"].replace("|", " ")) for c in CASES}
    tpl = [t for t in templates() if M.norm_key(t[0].replace("|", " ")) not in eval_texts]
    voices = [(acc, v) for acc, vs in synth.voices.items() for v in vs]
    rows = []
    for i in range(n_tts):
        spoken, target = tpl[i % len(tpl)] if i < len(tpl) else rng.choice(tpl)
        accent, voice = rng.choice(voices)
        crng = random.Random(seed * 1_000_003 + i)  # per clip, so a resumed build labels cached clips right
        rel = Path(eng.audio) / f"tts_{i:05d}.flac"
        if not (root / rel).exists():
            audio = synth(spoken, voice, synth.random_variant(crng), crng)
            audio = np.concatenate([np.zeros(crng.randint(800, 4800), np.float32), audio,
                                    np.zeros(crng.randint(800, 4800), np.float32)])
            M.write_flac(_degrade(audio, crng), root / rel)
        d = M.convert(root / rel, root / rel)
        rows.append(M.row(rel, target, d, f"{eng.prefix}:{voice}", eng.source, "commands", accent=accent))

    M.write_jsonl(root / f"{eng.manifest}.jsonl", rows)
    print(f"  commands ({engine}): {M.summary(rows)}", flush=True)
    render_bank(root, engine, synth)
    if n_splice and splice_from:
        rows += splice(root, n_splice, splice_from, seed, engine=engine)
    return rows


def render_bank(root: Path, engine: str = "kokoro", synth=None) -> list[dict]:
    """Every trailing command in every training voice at a few speeds (~600 short clips).

    ``splice`` attaches them to real accented speech. The ``say`` bank has to be rendered on a Mac
    and copied to the GPU box; Kokoro renders anywhere.
    """
    eng, synth = ENGINES[engine], synth or voices_for(engine)
    synth.check()
    root = Path(root)
    rows = []
    for spoken, target in TRAILING:
        for accent, vs in synth.voices.items():
            for v in vs:
                for variant in synth.variants:
                    slug = re.sub(r"[^a-z0-9]+", "_", f"{spoken}_{v}_{variant}".lower()).strip("_")
                    rel = Path(eng.audio) / "bank" / f"{slug}.flac"
                    if not (root / rel).exists():
                        crng = random.Random(slug)
                        M.write_flac(synth(spoken, v, variant, crng), root / rel)
                    rows.append({"audio_filepath": str(rel), "spoken": spoken, "target": target, "engine": engine,
                                 "voice": v, "group": accent, "rate": variant})
    M.write_jsonl(root / f"{eng.bank}.jsonl", rows)
    print(f"  command bank ({engine}): {len(rows)} clips", flush=True)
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


SPLICE_GROUPS = {"nigerian", "spanish", "arabic", "eastern_european", "other_l2"}


def splice(root: Path, n_splice: int, splice_from: list[Path], seed: int = 0, workers: int = 8,
           engine: str = "kokoro", commercial_only: bool | None = None, tag: str = "") -> list[dict]:
    """Real accented training speech + a trailing command from the bank -> ``<splice source>.jsonl``.

    Needs the engine's bank from ``render_bank``. The real speaker's id is kept (their clips are
    train-only already, so speaker-disjointness holds) and ``cmd_voice`` records the bank voice, so
    ``mix`` can keep dev-held voices out of train. ``commercial_only`` (default: on for Kokoro)
    splices only CC0 / CC BY 4.0 speech, so the result stays commercial-clean. ``tag`` writes a
    separate ``<splice source>_<tag>.jsonl`` (one per speech source, spliced while its audio is on disk);
    ``mix`` loads them all.
    """
    eng = ENGINES[engine]
    commercial_only = engine == "kokoro" if commercial_only is None else commercial_only
    root = Path(root)
    bank = M.read_jsonl(root / f"{eng.bank}.jsonl")
    pool = [(r, Path(m)) for m in splice_from for r in M.read_jsonl(Path(m))
            if r["group"] in SPLICE_GROUPS and r["duration"] <= 12 and (not commercial_only or commercial_ok(r))]
    if not pool:
        raise ValueError(f"no {'commercial-clean ' if commercial_only else ''}accented training rows to splice "
                         f"from in {splice_from}")
    rng = random.Random(seed + 1)
    jobs, metas = [], []
    for i in range(n_splice):
        r, m = rng.choice(pool)
        b = rng.choice(bank)
        rel = Path(eng.audio) / f"splice_{tag + '_' if tag else ''}{i:05d}.flac"
        jobs.append((str(M.resolve(r, m)), str(root / b["audio_filepath"]), str(root / rel),
                     rng.uniform(0.25, 0.7), seed * 1_000_003 + i))
        text = r["text"].rstrip()
        text = text if text[-1:] in ".?!" else text + "."
        metas.append((rel, f"{text} {b['target']}", r, f"{eng.prefix}:{b['voice']}"))
    durs = M.parallel_map(_splice_one, jobs, workers, "splice")
    rows = [M.row(rel, text, d, r["speaker"], eng.splice_source, "commands", accent=r["group"], cmd_voice=cv)
            for (rel, text, r, cv), d in zip(metas, durs) if d]
    M.write_jsonl(root / f"{eng.splice_source}{'_' + tag if tag else ''}.jsonl", rows)
    print(f"  spliced commands ({engine}): {M.summary(rows)}", flush=True)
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

    print(json.dumps(M.summary(build(Path(sys.argv[1] if len(sys.argv) > 1 else "data/trainset"))), indent=1))
