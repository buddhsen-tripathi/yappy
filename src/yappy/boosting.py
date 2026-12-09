"""Boost chosen phrases while decoding: the wake word and the core commands.

Uses parakeet-mlx's character-level boosting machine (``parakeet_mlx.boost``).
It works on characters, so it doesn't matter how the tokenizer splits "Yappy".
A phrase gets a bonus spread across its characters: a partial match earns part
of it, and abandoning a phrase midway takes that part back. So the decoder
isn't pulled into half-words.

The wake word is anchored: "Yappy" is boosted only as the FIRST word of an
utterance, which is the only place the router acts on it. Unanchored, the +15
bonus turned mid-sentence "you" / "it" into phantom "yappy" (6 of 1038 EdAcc
clips in bakeoff_v2, +1.0 pt WER). Command phrases stay unanchored but weak.

It also carries an English-only guard. Parakeet v3 is multilingual: on heavy
accents it sometimes switches language mid-utterance ("Епи серчизис" for
"Yappy, search this"). The guard penalizes non-ASCII characters, so the
decoder stays in English (FluidAudio filters the same top-K list).

The same machine drives both backends:
  * Parakeet MLX: passed to parakeet-mlx's beam decoder (beam size 1, so greedy plus boosting).
  * Parakeet CoreML: re-ranks the top-64 tokens JointDecisionv3 returns at each step.
"""

from __future__ import annotations

from functools import lru_cache

# Log-probability bonus for a full match. The wake word gets the most: it is
# made up and rare in training data. Command phrases get less, because they
# are ordinary English words that also appear in normal speech.
# Picked on the synthetic command set (bakeoff_v2 sweep):
#   wake/cmd 5/2: 45.5% "Yappy" commands | 10/2: 55.8% | 15/3: 59.7% | 25/4: 61.0% but 1 false trigger.
# The dictation check (EdAcc WER, phantom "Yappy") is in the bake-off report, section 3b.
# bakeoff_v3 (wake word anchored to the utterance start): EdAcc WER 13.0% -> 13.1%, 0 phantom "yappy",
# "Yappy" commands 59.7%, false triggers 0%.
WAKE_WEIGHT = 15.0
WAKE_TERMS = frozenset({"yappy"})  # anchored to the first word (lower-cased match)
COMMAND_WEIGHT = 3.0

APP_KEYTERMS: dict[str, float] = {
    "Yappy": WAKE_WEIGHT,
    "search": COMMAND_WEIGHT,
    "answer": COMMAND_WEIGHT,
    "press enter": COMMAND_WEIGHT,
    "scratch that": COMMAND_WEIGHT,
    "new line": COMMAND_WEIGHT,
    "new paragraph": COMMAND_WEIGHT,
    "undo": COMMAND_WEIGHT,
    "translate": COMMAND_WEIGHT,
    "rewrite": COMMAND_WEIGHT,
}


# Fine-tuned models recognise "Yappy" on their own: a lab fine-tune got 80.5% of "Yappy" commands with
# or without the +15 wake boost, and the boost then put a phantom "yappy" into 139/1038 EdAcc dictation
# clips (short-clip WER 36.3% -> 43.8%). Their exports ship ``decoding.json`` with wake +0 / commands +3
# instead (train/export_coreml.sh); the FluidAudio base bundle has none and keeps the default.


def apply_profile(keyterms, wake_weight: float | None = None, command_weight: float | None = None):
    """Re-weight keyterms for a model's decoding profile: wake terms get ``wake_weight``, terms at the
    default command weight get ``command_weight``; 0 drops a term. None leaves that class unchanged."""
    w = weights_for(keyterms)
    out = {}
    for term, weight in w.items():
        if term.lower() in WAKE_TERMS and wake_weight is not None:
            weight = wake_weight
        elif term.lower() not in WAKE_TERMS and command_weight is not None and weight == COMMAND_WEIGHT:
            weight = command_weight
        if weight > 0:
            out[term] = weight
    return out


def weights_for(keyterms: list[str] | dict[str, float] | None) -> dict[str, float]:
    if not keyterms:
        return {}
    if isinstance(keyterms, dict):
        return dict(keyterms)
    # A plain list: use the app weights where known, the command weight otherwise.
    return {k: APP_KEYTERMS.get(k, COMMAND_WEIGHT) for k in keyterms}


# Log-probability penalty per non-ASCII character.
NON_ENGLISH_PENALTY = 8.0


def _is_word_char(ch: str) -> bool:
    import unicodedata

    return unicodedata.category(ch)[0] in "LMN"


def _first_word_only(inner):
    """Run ``inner`` only over the first word of the utterance, then switch it off.

    State is (active, seen_word_char, inner_state). When the first word ends (a
    non-word character after word characters), the inner machine is paid for a
    completed match (``step`` weight) and its partial-match potential is dropped,
    so an abandoned half-wake-word is charged back as usual.
    """
    from parakeet_mlx.boost import Machine

    def step(state, ch):
        active, seen, s = state
        if not active:
            return state, 0.0
        ns, w = inner.step(s, ch)
        word = _is_word_char(ch)
        if seen and not word:
            return (False, True, None), w  # first word finished
        return (True, seen or word, ns), w

    def potential(state):
        return inner.potential(state[2]) if state[0] else 0.0

    def at_end(state):
        return inner.at_end(state[2]) if state[0] else 0.0

    return Machine((True, False, inner.start), step, potential, at_end)


def _english_only(penalty: float, allowed: frozenset[str] = frozenset()):
    """Penalize each character that is neither ASCII nor one of ``allowed`` (the letters of the
    other languages the user speaks, ``yappy.languages``)."""
    from parakeet_mlx.boost import Machine

    def step(state, ch):
        return state, (0.0 if ch.isascii() or ch in allowed else -penalty)

    return Machine(None, step)


@lru_cache(maxsize=8)
def _machine(items: tuple[tuple[str, float], ...], english_only: bool, vocab: tuple[str, ...],
             allowed: frozenset[str] = frozenset()):
    from parakeet_mlx.boost import combine, lift, words

    parts = []
    # Boost lower-case and capitalized forms; ASR casing varies.
    wake: dict[str, float] = {}
    rest: dict[str, float] = {}
    for term, weight in items:
        target = wake if term.lower() in WAKE_TERMS else rest
        for form in {term, term.lower(), term[:1].upper() + term[1:]}:
            target[form] = max(target.get(form, 0.0), weight)
    if wake:
        parts.append(_first_word_only(words(wake)))
    if rest:
        parts.append(words(rest))
    if english_only:
        parts.append(_english_only(NON_ENGLISH_PENALTY, allowed))
    if not parts:
        return None
    return lift(parts[0] if len(parts) == 1 else combine(*parts), list(vocab))


def machine(keyterms, vocab: list[str], english_only: bool = False, allowed: frozenset[str] = frozenset()):
    """Token-level boosting machine for ``vocab``, or None if there is nothing to apply.

    ``english_only`` keeps output to ASCII plus ``allowed`` (see ``yappy.languages``)."""
    w = weights_for(keyterms)
    if not w and not english_only:
        return None
    return _machine(tuple(sorted(w.items())), english_only, tuple(vocab), frozenset(allowed))
