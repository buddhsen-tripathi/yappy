import json
import sys
from pathlib import Path

import numpy as np
import pytest

from yappy.tier1 import manifest as M
from yappy.tier1 import mix
from yappy.tier1.sources import cv_group

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "train"))


def _row(spk, text, group="nigerian", source="afrispeech", dur=5.0, name=None):
    return M.row(f"audio/{source}/{name or spk + str(abs(hash(text)))}.flac", text, dur, spk, source, group)


# -- text -------------------------------------------------------------------


def test_clean_text_keeps_punctuation_and_folds_accents():
    assert M.clean_text("José’s  café — open?") == "Jose's cafe - open?"
    assert M.clean_text("[noise] Hello <unk> there.") == "Hello there."
    assert M.clean_text("Привет") is None
    assert M.clean_text("   ") is None


# -- splits -----------------------------------------------------------------


def test_speaker_split_is_deterministic_and_disjoint():
    rows = [_row(f"cv:{i % 50}", f"sentence number {i}") for i in range(1000)]
    a = M.speaker_split(rows, 0.1, 0.05)
    b = M.speaker_split(list(reversed(rows)), 0.1, 0.05)
    assert {k: sorted(r["audio_filepath"] for r in v) for k, v in a.items()} == \
           {k: sorted(r["audio_filepath"] for r in v) for k, v in b.items()}
    M.assert_speaker_disjoint(a)
    assert a["eval"] and a["train"]


def test_disjoint_check_catches_leak():
    with pytest.raises(M.LeakError):
        M.assert_speaker_disjoint({"train": [_row("s1", "a b c d")], "eval": [_row("s1", "e f g h")]})


def test_edacc_is_refused(tmp_path):
    bad = M.row("audio/edacc/x.flac", "hello there", 2.0, "edacc:1", "edacc", "nigerian")
    with pytest.raises(M.LeakError):
        M.write_jsonl(tmp_path / "x.jsonl", [bad])


def test_decontaminate_drops_shared_speakers_and_sentences():
    held = [_row("s9", "the quick brown fox jumps")]
    train = [_row("s9", "anything else at all"), _row("s1", "The quick, brown fox jumps!"), _row("s2", "yes"),
             _row("s3", "a different long sentence here")]
    kept, dropped = M.decontaminate(train, held)
    assert [r["speaker"] for r in kept] == ["s2", "s3"]
    assert dropped == {"speaker": 1, "text": 1}


# -- Common Voice accent mapping -----------------------------------------------


@pytest.mark.parametrize("label,group", [
    ("Nigerian English", "nigerian"), ("Yoruba accent", "nigerian"), ("Spanish accent,Non native speaker", "spanish"),
    ("Mexican", "spanish"), ("Egyptian Arabic", "arabic"), ("Polish", "eastern_european"),
    ("Russian accent", "eastern_european"), ("United States English", "native"), ("England English", "native"),
    ("India and South Asia (India, Pakistan, Sri Lanka)", None), ("", None),
    ("Spanish, Russian", None),  # ambiguous
])
def test_cv_group(label, group):
    assert cv_group(label) == group


# -- mix ----------------------------------------------------------------------


def _write(root, name, rows):
    M.write_jsonl(root / name, rows)


def test_mix_replay_share_and_no_leaks(tmp_path):
    groups = ["nigerian", "spanish", "arabic", "eastern_european"]
    train = [_row(f"{g}:{s}", f"{g} speaker {s} says line {i} today", g, "src", 10.0)
             for g in groups for s in range(10) for i in range(40)]
    dev = [_row(f"{g}:dev{s}", f"{g} dev {s} line {i} here now", g, "src", 5.0) for g in groups
           for s in range(2) for i in range(5)]
    ev = [_row(f"{g}:ev{s}", f"{g} eval {s} line {i} here now", g, "src", 5.0) for g in groups
          for s in range(2) for i in range(5)]
    # A training sentence that also appears in eval must be dropped.
    train.append(_row("nigerian:0", ev[0]["text"], "nigerian", "src", 10.0, name="leak"))
    native = [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
              for s in range(20) for i in range(200)]
    _write(tmp_path, "src_train.jsonl", train)
    _write(tmp_path, "src_dev.jsonl", dev)
    _write(tmp_path, "src_eval.jsonl", ev)
    _write(tmp_path, "librispeech_pc_train.jsonl", native)
    hours = {"nigerian": 1.0, "spanish": 1.0, "arabic": 2.0, "eastern_european": 0.5, "other_l2": 0.0}
    rep = mix.build(tmp_path, hours)
    out = M.read_jsonl(tmp_path / "train.jsonl")
    share = rep["groups"]["native_replay"]["share"]
    assert 0.15 <= share <= 0.20
    assert rep["dropped_from_train"] == {"text": 1}
    assert rep["groups"]["arabic"]["repeat"] == 1.8  # 1.11 h available, 2 h wanted, < 3x cap
    assert all(r["audio_filepath"] != "audio/src/leak.flac" for r in out)
    for g in groups:
        assert (tmp_path / f"eval_{g}.jsonl").exists()


# -- MLX export mapping ---------------------------------------------------------


def test_convert_state_layout():
    torch = pytest.importorskip("torch")
    from export_mlx import convert_state

    sd = {
        "preprocessor.featurizer.window": torch.zeros(400),
        "encoder.layers.0.conv.batch_norm.num_batches_tracked": torch.tensor(3),
        "encoder.layers.0.conv.depthwise_conv.weight": torch.arange(1024 * 9.0).reshape(1024, 1, 9),
        "encoder.pre_encode.conv.0.weight": torch.zeros(256, 1, 3, 3),
        "decoder.prediction.dec_rnn.lstm.weight_ih_l0": torch.zeros(2560, 640),
        "decoder.prediction.dec_rnn.lstm.weight_hh_l1": torch.zeros(2560, 640),
        "decoder.prediction.dec_rnn.lstm.bias_ih_l0": torch.ones(2560),
        "decoder.prediction.dec_rnn.lstm.bias_hh_l0": torch.ones(2560) * 2,
        "joint.enc.weight": torch.zeros(640, 1024),
    }
    out = convert_state(sd)
    assert set(out) == {"encoder.layers.0.conv.depthwise_conv.weight", "encoder.pre_encode.conv.0.weight",
                        "decoder.prediction.dec_rnn.lstm.0.Wx", "decoder.prediction.dec_rnn.lstm.1.Wh",
                        "decoder.prediction.dec_rnn.lstm.0.bias", "joint.enc.weight"}
    dw = out["encoder.layers.0.conv.depthwise_conv.weight"]
    assert dw.shape == (1024, 9, 1) and dw[1, 2, 0] == 9 + 2
    assert out["encoder.pre_encode.conv.0.weight"].shape == (256, 3, 3, 1)
    assert np.all(out["decoder.prediction.dec_rnn.lstm.0.bias"] == 3)
