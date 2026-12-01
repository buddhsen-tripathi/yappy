"""Speech-to-text backends for the lab (benchmarking and training, never shipped).

Every backend takes mono 16 kHz float32 audio and returns a ``Transcript``
with per-word timings, so the command router can use pauses.

Base model (locked after bakeoff_v1): **parakeet-tdt-0.6b-v3**.
  * parakeet-tdt-0.6b-v3-coreml: the FluidAudio CoreML export. The encoder runs
    on the Neural Engine; decoding is TDT greedy in Python. This is what the
    macOS app would ship.
  * parakeet-tdt-0.6b-v3: parakeet-mlx (bf16, GPU). Reference for accuracy.
  * whisper-base: legacy baseline.
Moonshine streaming was retired after bakeoff_v1 (2x worse accented WER). Its
runner is kept only so the old results can be reproduced.

This machine has 16 GB of RAM, so models over ~1B parameters are refused.
"""

from __future__ import annotations

import collections
import glob
import json
from dataclasses import dataclass, field
from functools import cached_property
from pathlib import Path
from typing import Protocol

import numpy as np

from yappy.audio import SAMPLE_RATE


@dataclass(frozen=True)
class Word:
    text: str
    start: float  # seconds
    end: float


@dataclass
class Transcript:
    text: str
    words: list[Word] = field(default_factory=list)  # empty if the backend has no timings


class ASR(Protocol):
    name: str

    def transcribe(self, audio: np.ndarray, keyterms=None, english_only: bool = False) -> Transcript: ...


def _merge_subwords(tokens: list[tuple[str, float, float]]) -> list[Word]:
    """SentencePiece pieces -> words. A piece starting with a space or "▁" starts a new word."""
    words: list[list] = []
    for text, start, end in tokens:
        if not words or text.startswith(" ") or text.startswith("▁"):
            words.append([text.replace("▁", " ").strip(), start, end])
        else:
            words[-1][0] += text
            words[-1][2] = end
    return [Word(t, s, e) for t, s, e in words if t]


# ----------------------------------------------------------------------------
# Parakeet TDT: MLX (accuracy reference)
# ----------------------------------------------------------------------------


class Parakeet:
    """parakeet-mlx. English-only works (it only ever lowers scores). Phrase boosting is NOT supported here:
    parakeet-mlx's beam decoder adds the boost to every vocabulary entry, not just the tokens the
    acoustic model proposes, and in bakeoff_v2 it filled dictation with "yappy yappy ..." (84% WER,
    13 GB peak). The CoreML runner boosts only within the joint's top-64, which is what ships."""

    supports_boost = False

    def __init__(self, name: str, repo: str):
        self.name, self.repo = name, repo

    @cached_property
    def _model(self):
        from parakeet_mlx import from_pretrained

        return from_pretrained(self.repo)

    def transcribe(self, audio: np.ndarray, keyterms=None, english_only: bool = False) -> Transcript:
        import mlx.core as mx
        from parakeet_mlx.audio import get_logmel
        from parakeet_mlx.parakeet import Beam, DecodingConfig

        from yappy import boosting

        m = self._model
        mel = get_logmel(mx.array(audio), m.preprocessor_config)
        booster = boosting.machine(None, m.vocabulary, english_only)  # keyterms ignored, see class doc
        if booster is None:
            res = m.generate(mel)[0]
        else:
            # Beam size 1 = greedy plus the English-only guard (parakeet-mlx's greedy path ignores boosters).
            res = m.generate(mel, decoding_config=DecodingConfig(decoding=Beam(beam_size=1, booster=booster)))[0]
        tokens = [t for s in res.sentences for t in s.tokens]
        return Transcript(res.text.strip(), _merge_subwords(
            [(t.text, float(t.start), float(t.start + t.duration)) for t in tokens]))


# ----------------------------------------------------------------------------
# Parakeet TDT: CoreML / Neural Engine (shipping candidate)
# ----------------------------------------------------------------------------

COREML_REPO = "FluidInference/parakeet-tdt-0.6b-v3-coreml"
WINDOW = 240_000  # the preprocessor takes fixed 15 s windows
FRAME_S = 0.08  # one encoder frame = 8 x 10 ms
BLANK = 8192
DURATIONS = (0, 1, 2, 3, 4)
MAX_SYMBOLS_PER_FRAME = 10


def _split_windows(audio: np.ndarray, max_len: int = WINDOW) -> list[tuple[int, np.ndarray]]:
    """Cut long audio into <= 15 s pieces at the quietest point in the last 5 s of each."""
    out, start = [], 0
    while len(audio) - start > max_len:
        lo, hi = start + max_len - 5 * SAMPLE_RATE, start + max_len
        seg = audio[lo:hi]
        frame = SAMPLE_RATE // 100
        energy = np.convolve(seg ** 2, np.ones(frame), mode="valid")
        cut = lo + int(np.argmin(energy[::frame]) * frame) + frame // 2
        out.append((start, audio[start:cut]))
        start = cut
    out.append((start, audio[start:]))
    return out


class ParakeetCoreML:
    """FluidAudio's CoreML export of Parakeet TDT v3, decoded with TDT greedy in Python.

    encoder: "Encoder_v2" = int8 linear weights; "Encoder" = 6-bit palettized; "EncoderInt4" = int4.
    root: a local export folder (train/export_coreml.sh) instead of the FluidAudio download.
    """

    supports_boost = True

    def __init__(self, name: str, encoder: str = "Encoder_v2", root: Path | None = None):
        self.name, self.encoder_name, self.root = name, encoder, root
        # Per-bundle decoding profile (boost weights); absent = the defaults in yappy/boosting.py.
        prof = root / "decoding.json" if root else None
        self.decoding = json.loads(prof.read_text()) if prof and prof.exists() else {}
        # Recent encoder inputs per encoder function, kept alive (see transcribe).
        self._held = collections.defaultdict(lambda: collections.deque(maxlen=4))

    @cached_property
    def _models(self):
        import coremltools as ct
        from huggingface_hub import snapshot_download

        root = self.root or Path(snapshot_download(COREML_REPO, allow_patterns=[
            "Preprocessor.mlmodelc/*", f"{self.encoder_name}.mlmodelc/*", "Decoder.mlmodelc/*",
            "JointDecisionv3.mlmodelc/*", "parakeet_v3_vocab.json"]))
        cu = ct.ComputeUnit
        load = lambda n, u: ct.models.CompiledMLModel(str(root / f"{n}.mlmodelc"), compute_units=u)
        vocab_map = json.loads((root / "parakeet_v3_vocab.json").read_text())
        vocab = [vocab_map[str(i)] for i in range(len(vocab_map))]
        models = {
            "pre": load("Preprocessor", cu.CPU_ONLY),
            "enc": load(self.encoder_name, cu.CPU_AND_NE),
            # Per-step models are tiny; the CPU avoids per-call Neural Engine dispatch overhead.
            "dec": load("Decoder", cu.CPU_ONLY),
            "joint": load("JointDecisionv3", cu.CPU_ONLY),
            "vocab": vocab,
        }
        # Two-bucket encoder (train/compact_encoder.py): a "short" function traced on a shorter
        # window shares the weights; short clips skip most of the 15 s padding.
        buckets = root / "buckets.json"
        if buckets.exists():
            short = json.loads(buckets.read_text()).get("short")
            if short:
                models["enc_short"] = ct.models.CompiledMLModel(
                    str(root / f"{self.encoder_name}.mlmodelc"), compute_units=cu.CPU_AND_NE, function_name="short")
                models["short_samples"] = int(short["seconds"] * SAMPLE_RATE)
        return models

    def transcribe(self, audio: np.ndarray, keyterms=None, english_only: bool = False) -> Transcript:
        from parakeet_mlx.boost import advance

        from yappy import boosting

        m = self._models
        if keyterms and self.decoding:
            keyterms = boosting.apply_profile(keyterms, self.decoding.get("wake_weight"),
                                              self.decoding.get("command_weight"))
        booster = boosting.machine(keyterms, m["vocab"], english_only)
        tokens: list[tuple[str, float, float]] = []
        # Booster state carries across windows, so the wake-word anchor means "start of the utterance".
        self._bstate = booster.start if booster else None
        for offset, seg in _split_windows(audio):
            n = len(seg)
            if n < SAMPLE_RATE // 10:
                continue
            x = np.zeros((1, WINDOW), np.float32)
            x[0, :n] = seg
            pre = m["pre"].predict({"audio_signal": x, "audio_length": np.array([n], np.int32)})
            mel, which = pre["mel"], "enc"
            if "enc_short" in m and n <= m["short_samples"]:
                # Per-feature normalization only sees valid frames, so the first frames of the
                # zero-padded 15 s mel are the short window's mel (hop 160, centered STFT: +1).
                mel = np.ascontiguousarray(mel[:, :, : m["short_samples"] // 160 + 1])
                which = "enc_short"
            inputs = {"mel": mel, "mel_length": pre["mel_length"]}
            if "enc_short" in m:
                # With two Neural Engine models, CoreML resets the idle one's inputs on its own queue
                # and coremltools then frees the Python objects there, without the GIL: heap
                # corruption, segfaults. The lingering inputs are each model's latest ones; holding
                # them keeps that release a plain decref. Lab-only: Swift has no Python objects here.
                self._held[which].append(inputs)
            enc = m[which].predict(inputs)
            frames = enc["encoder"].astype(np.float32)  # [1, 1024, T]
            T = int(enc["encoder_length"][0])
            for tok, t0, t1 in self._decode(frames, T, booster, advance):
                tokens.append((m["vocab"][tok], offset / SAMPLE_RATE + t0, offset / SAMPLE_RATE + t1))
        text = "".join(p for p, _, _ in tokens).replace("▁", " ").strip()
        return Transcript(" ".join(text.split()), _merge_subwords(tokens))

    def _decode(self, frames: np.ndarray, T: int, booster, advance):
        """TDT greedy decoding (as in FluidAudio's TdtDecoderV3), optionally boosted."""
        dec, joint = self._models["dec"], self._models["joint"]
        one = np.array([1], np.int32)

        def run_decoder(token, h, c):
            out = dec.predict({"targets": np.array([[token]], np.int32), "target_length": one, "h_in": h, "c_in": c})
            return out["decoder"], out["h_out"], out["c_out"]

        h = np.zeros((2, 1, 640), np.float32)
        c = np.zeros_like(h)
        dec_out, h, c = run_decoder(BLANK, h, c)  # blank doubles as start-of-sequence
        bstate = self._bstate
        t, emitted_here = 0, 0
        while t < T:
            j = joint.predict({"encoder_step": frames[:, :, t:t + 1], "decoder_step": dec_out})
            token = int(j["token_id"].reshape(-1)[0])
            if booster is not None:
                ids = j["top_k_ids"].reshape(-1)
                logits = j["top_k_logits"].reshape(-1).astype(np.float64)
                best, best_score, best_state = token, -np.inf, bstate
                for tid, lg in zip(ids.tolist(), logits.tolist()):
                    if tid == BLANK or tid >= len(self._models["vocab"]):
                        score, nstate = lg, bstate
                    else:
                        nstate, delta = advance(booster, bstate, tid)
                        score = lg + delta
                    if score > best_score:
                        best, best_score, best_state = tid, score, nstate
                token = best
            dur = DURATIONS[int(j["duration"].reshape(-1)[0])]
            if token != BLANK:
                if booster is not None:
                    bstate = self._bstate = best_state
                yield token, t * FRAME_S, (t + max(dur, 1)) * FRAME_S
                dec_out, h, c = run_decoder(token, h, c)
                emitted_here += 1
                if dur == 0 and emitted_here >= MAX_SYMBOLS_PER_FRAME:
                    dur = 1
            elif dur == 0:
                dur = 1
            if dur > 0:
                emitted_here = 0
            t += dur


# ----------------------------------------------------------------------------
# Whisper: MLX (legacy baseline)
# ----------------------------------------------------------------------------


class MLXWhisper:
    supports_boost = True  # via the prompt (weak)

    def __init__(self, name: str, repo: str):
        self.name, self.repo = name, repo

    def transcribe(self, audio: np.ndarray, keyterms=None, english_only: bool = False) -> Transcript:
        import mlx_whisper

        terms = list(keyterms) if keyterms else []
        out = mlx_whisper.transcribe(
            audio,
            path_or_hf_repo=self.repo,
            language="en",
            temperature=0.0,
            condition_on_previous_text=False,
            word_timestamps=True,
            # Whisper's only biasing tool is the prompt. A bare "Yappy" prompt made
            # whisper-base drop the wake word, so only a list of terms is passed.
            initial_prompt=", ".join(terms) if len(terms) > 1 else None,
            verbose=None,
        )
        words = [Word(w["word"].strip(), float(w["start"]), float(w["end"]))
                 for seg in out["segments"] for w in seg.get("words", [])]
        return Transcript(out["text"].strip(), words)


# ----------------------------------------------------------------------------
# Moonshine streaming: retired after bakeoff_v1, kept to reproduce old results
# ----------------------------------------------------------------------------


class MoonshineVoice:
    supports_boost = True  # moonshine keyterms

    def __init__(self, name: str, arch: str):
        self.name, self.arch = name, arch

    @cached_property
    def _t(self):
        from moonshine_voice import ModelArch, Transcriber, get_model_for_language

        path, arch = get_model_for_language("en", getattr(ModelArch, self.arch), include_word_timestamps=True)
        return Transcriber(path, arch, options={"word_timestamps": "true"})

    def transcribe(self, audio: np.ndarray, keyterms=None, english_only: bool = False) -> Transcript:
        self._t.set_keyterms(list(keyterms) if keyterms else None)
        out = self._t.transcribe_without_streaming(audio.tolist(), SAMPLE_RATE)
        words = [Word(w.word.strip(), float(w.start), float(w.end)) for line in out.lines for w in line.words or []]
        return Transcript(" ".join(l.text.strip() for l in out.lines if l.text.strip()), words)


# ----------------------------------------------------------------------------
# Registry
# ----------------------------------------------------------------------------

MODELS = {
    "parakeet-tdt-0.6b-v3-coreml": lambda: ParakeetCoreML("parakeet-tdt-0.6b-v3-coreml", "Encoder_v2"),
    "parakeet-tdt-0.6b-v3-coreml-6bit": lambda: ParakeetCoreML("parakeet-tdt-0.6b-v3-coreml-6bit", "Encoder"),
    "parakeet-tdt-0.6b-v3-coreml-int4": lambda: ParakeetCoreML("parakeet-tdt-0.6b-v3-coreml-int4", "EncoderInt4"),
    "parakeet-tdt-0.6b-v3": lambda: Parakeet("parakeet-tdt-0.6b-v3", "mlx-community/parakeet-tdt-0.6b-v3"),
    "whisper-base": lambda: MLXWhisper("whisper-base", "mlx-community/whisper-base-mlx"),
    # retired
    "moonshine-streaming-small": lambda: MoonshineVoice("moonshine-streaming-small", "SMALL_STREAMING"),
    "moonshine-streaming-medium": lambda: MoonshineVoice("moonshine-streaming-medium", "MEDIUM_STREAMING"),
}
ROSTER = ["parakeet-tdt-0.6b-v3-coreml", "parakeet-tdt-0.6b-v3"]

BANNED = ("large", "turbo", "4b", "7b", "8b", "9b")


LOCAL_PREFIXES = ("parakeet-coreml:", "parakeet-mlx:")


def get(name: str) -> ASR:
    """A registered model, or a local Tier-1 export: ``parakeet-coreml:<dir>`` / ``parakeet-mlx:<dir>``."""
    if name.startswith("parakeet-coreml:"):
        root = Path(name.split(":", 1)[1]).expanduser().resolve()
        if not (root / "Encoder_v2.mlmodelc").exists():
            raise FileNotFoundError(f"{root} is not a CoreML export (train/export_coreml.sh)")
        return ParakeetCoreML(name, "Encoder_v2", root=root)
    if name.startswith("parakeet-mlx:"):
        root = Path(name.split(":", 1)[1]).expanduser().resolve()
        if not (root / "model.safetensors").exists():
            raise FileNotFoundError(f"{root} is not an MLX export (train/export_mlx.py)")
        return Parakeet(name, str(root))
    if name not in MODELS:
        if any(b in name.lower() for b in BANNED):
            raise ValueError(f"{name} is too large for this 16 GB machine; run it elsewhere.")
        raise ValueError(f"Unknown model {name}. Choose from: {', '.join(MODELS)}")
    return MODELS[name]()
