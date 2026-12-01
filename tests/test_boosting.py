import pytest

pytest.importorskip("parakeet_mlx")

from parakeet_mlx.boost import advance  # noqa: E402

from yappy import boosting  # noqa: E402

VOCAB = ["▁Yappy", "▁yappy", "▁you", ",", "▁search", "▁Ya", "pp", "y", "▁this", "▁happy"]
TOK = {t: i for i, t in enumerate(VOCAB)}


def run(seq, english_only=False):
    m = boosting.machine(boosting.APP_KEYTERMS, VOCAB, english_only)
    state, deltas = m.start, []
    for t in seq:
        state, d = advance(m, state, TOK[t])
        deltas.append(d)
    return deltas


def test_wake_word_boosted_at_start():
    d = run(["▁Yappy", ",", "▁search", "▁this"])
    assert d[0] == pytest.approx(boosting.WAKE_WEIGHT)
    assert d[1] == pytest.approx(0.0)  # completion is paid, not taken back
    assert d[2] > 0  # command verb still boosted


def test_wake_word_split_into_pieces_at_start():
    d = run(["▁Ya", "pp", "y", ","])
    assert sum(d) == pytest.approx(boosting.WAKE_WEIGHT)


def test_wake_word_not_boosted_mid_utterance():
    d = run(["▁you", "▁yappy", "▁this"])
    assert d[1] == pytest.approx(0.0)
    assert d[2] == pytest.approx(0.0)


def test_abandoned_wake_prefix_is_charged_back():
    d = run(["▁Ya", "▁this"])
    assert d[0] > 0
    assert sum(d) == pytest.approx(0.0)


def test_lookalike_first_word_gets_nothing_net():
    # "happy" shares no prefix with "yappy": no boost at all.
    assert run(["▁happy", "▁this"]) == [pytest.approx(0.0), pytest.approx(0.0)]


def test_apply_profile_drops_wake_and_keeps_commands():
    from yappy.boosting import APP_KEYTERMS, COMMAND_WEIGHT, apply_profile

    w = apply_profile(APP_KEYTERMS, wake_weight=0.0, command_weight=COMMAND_WEIGHT)
    assert "Yappy" not in w and w["press enter"] == COMMAND_WEIGHT
    assert apply_profile(APP_KEYTERMS, 0.0, 0.0) == {}
    assert apply_profile(APP_KEYTERMS)["Yappy"] == APP_KEYTERMS["Yappy"]  # no profile: unchanged
