import json
import sys
from pathlib import Path

import numpy as np
import pytest

from yappy.trainset import manifest as M
from yappy.trainset import mix
from yappy.trainset.sources import cv_accent, cv_group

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
    # Nigerian and wider West African labels
    ("nigeria", "nigerian"), ("Igbo", "nigerian"), ("Ibo", "nigerian"), ("Hausa", "nigerian"),
    ("West African", "nigerian"), ("Ghanaian English", "nigerian"), ("Akan (Twi)", "nigerian"),
    ("Nigerian Pidgin", "nigerian"), ("Sierra Leonean", "nigerian"),
    ("South African", None), ("Kenyan English", None), ("Macedonian", "eastern_european"),
    ("Ghanaian, Spanish", None),  # ambiguous
])
def test_cv_group(label, group):
    assert cv_group(label) == group


@pytest.mark.parametrize("label,accent", [
    ("Nigerian English", "nigerian"), ("Yoruba accent", "yoruba"), ("Igbo", "igbo"), ("Ibo", "igbo"),
    ("Hausa", "hausa"), ("Ghanaian English", "ghanaian"), ("Twi", "ghanaian"), ("West African", "west african"),
    ("Nigerian English|Yoruba", "nigerian"), ("Polish", None),
])
def test_cv_accent_labels(label, accent):
    assert cv_accent(label) == accent


def test_commonvoice_records_west_african_labels(tmp_path):
    from yappy.trainset.sources import build_commonvoice

    cv = tmp_path / "cv"
    (cv / "clips").mkdir(parents=True)
    tone = 0.2 * np.sin(2 * np.pi * 200 * np.linspace(0, 2, 32000, dtype=np.float32))
    labels = ["Nigerian English", "Ghanaian English", "West African", "Yoruba", "Kenyan English", "Polish"]
    lines = ["client_id\tpath\tsentence\taccents"]
    for s, label in enumerate(labels):
        for i in range(3):
            M.write_flac(tone, cv / "clips" / f"s{s}_{i}.flac")
            lines.append(f"spk{s}\ts{s}_{i}.flac\tSpeaker {s} reads sentence number {i}.\t{label}")
    (cv / "validated.tsv").write_text("\n".join(lines) + "\n")
    out = build_commonvoice(tmp_path / "root", cv, workers=1)
    rows = [r for rs in out.values() for r in rs]
    west = [r for r in rows if r["group"] == "nigerian"]
    assert {r["accent"] for r in west} == {"nigerian", "ghanaian", "west african", "yoruba"}
    assert len({r["speaker"] for r in west}) == 4
    kenyan = [r for r in rows if r["speaker"] == "cv:spk4"]
    assert kenyan and all(r["group"] == "other_l2" and r["accent"] == "african" for r in kenyan)
    assert all("accent" not in r for r in rows if r["group"] in ("eastern_european", "native"))


@pytest.mark.parametrize("label,hit", [
    ("India and South Asia (India, Pakistan, Sri Lanka)", ("other_l2", "south_asian")), ("indian", ("other_l2", "south_asian")),
    ("african", ("other_l2", "african")), ("Southern African (South Africa, Zimbabwe, Namibia)", ("other_l2", "african")),
    ("hongkong", ("other_l2", "east_asian")), ("Filipino", ("other_l2", "east_asian")),
    ("German English,Non native speaker", ("other_l2", "european")),
    ("West African", ("nigerian", "west african")), ("Polish", ("eastern_european", None)),
    ("United States English", ("native", None)), ("Canadian English", None), ("", None),
])
def test_cv_classify_regions(label, hit):
    from yappy.trainset.sources import cv_classify

    assert cv_classify(label) == hit


def test_cv_pick_applies_hour_budgets_before_any_audio(tmp_path):
    from yappy.trainset.sources import cv_pick

    rows = [{"client_id": f"{acc[:3]}{s}", "path": f"{acc[:3]}{s}_{i}.mp3", "sentence": f"Line {i} from {s}.",
             "accents": acc} for acc in ("indian", "African", "Polish") for s in range(40) for i in range(30)]
    durations = {r["path"]: 6.0 for r in rows}
    splits = cv_pick(rows, tmp_path / "cv", durations, budgets={"other_l2:south_asian": 0.5, "eastern_european": None})
    train = splits["train"]
    hours = lambda key: sum(r["duration"] for r in train if r.get("accent", r["group"]) == key) / 3600
    assert 0.5 <= hours("south_asian") < 0.5 + 6 / 3600 + 1e-9  # stops right after the budget
    dev_african = sum(r["duration"] for r in splits["dev"] if r.get("accent") == "african") / 3600
    assert hours("african") + dev_african == pytest.approx(40 * 30 * 6 / 3600)  # no budget, no eval split
    assert not any(r["group"] == "other_l2" for r in splits["eval"])
    assert any(r["group"] == "eastern_european" for r in splits["eval"])  # target accents keep held-out speakers
    assert all(r["src"].endswith(".mp3") for r in train) and not (tmp_path / "cv").exists()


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


# -- per-group dev, command dev voices, missing sources ----------------------------


def _cmd_rows(n_voices=10, per_voice=20):
    return [M.row(f"audio/commands/tts_{v}_{i}.flac", f"Yappy, search item {v} {i}.", 2.5, f"tts:Voice{v}",
                  "commands_tts", "commands") for v in range(n_voices) for i in range(per_voice)]


def _small_world(tmp_path, groups=("nigerian", "arabic"), commands=True):
    for g in groups:
        _write(tmp_path, f"{g}src_train.jsonl",
               [_row(f"{g}:{s}", f"{g} speaker {s} line {i} goes here", g, f"{g}src", 10.0)
                for s in range(6) for i in range(30)])
        _write(tmp_path, f"{g}src_dev.jsonl",
               [_row(f"{g}:d{s}", f"{g} dev speaker {s} line {i} here", g, f"{g}src", 5.0)
                for s in range(2) for i in range(5)])
    _write(tmp_path, "librispeech_pc_train.jsonl",
           [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
            for s in range(10) for i in range(100)])
    _write(tmp_path, "librispeech_pc_dev.jsonl",
           [_row(f"librispeech:d{s}", f"native dev {s} line {i} aloud", "native", "librispeech_pc", 6.0)
            for s in range(3) for i in range(10)])
    if commands:
        _write(tmp_path, "commands_train.jsonl", _cmd_rows())


def test_mix_per_group_dev_and_command_voice_holdout(tmp_path):
    _small_world(tmp_path)
    rep = mix.build(tmp_path, {"nigerian": 1.0, "arabic": 0.5})
    for g in ("nigerian", "arabic", "native", "commands"):
        assert (tmp_path / f"dev_{g}.jsonl").exists(), g
    for g in ("spanish", "eastern_european"):  # no data: no file, a warning instead
        assert not (tmp_path / f"dev_{g}.jsonl").exists()
        assert any(g in w for w in rep["warnings"])
    dev_cmd = M.read_jsonl(tmp_path / "dev_commands.jsonl")
    train = M.read_jsonl(tmp_path / "train.jsonl")
    dev_voices = {r["speaker"] for r in dev_cmd}
    assert dev_voices and not dev_voices & {r["speaker"] for r in train}
    assert 1 <= len(dev_voices) <= 2  # 15% of 10 voices held out (a voice may have no held-out phrasing)
    # dev.jsonl is exactly the union of the per-group files
    union = sum((M.read_jsonl(p) for p in sorted(tmp_path.glob("dev_*.jsonl"))), [])
    assert sorted(r["audio_filepath"] for r in union) == \
           sorted(r["audio_filepath"] for r in M.read_jsonl(tmp_path / "dev.jsonl"))


def test_mix_tolerates_missing_sources_and_strict_fails(tmp_path):
    _small_world(tmp_path, groups=("nigerian",), commands=False)
    rep = mix.build(tmp_path, {"nigerian": 1.0})
    assert "l2arctic" in " ".join(rep["warnings"]) and "arabic: NO training data" in rep["warnings"]
    assert (tmp_path / "train.jsonl").exists()
    with pytest.raises(ValueError, match="arabic"):
        mix.build(tmp_path, {"nigerian": 1.0}, strict=True)


def test_mix_removes_stale_per_group_files(tmp_path):
    _small_world(tmp_path)
    mix.build(tmp_path, {"nigerian": 1.0, "arabic": 0.5})
    (tmp_path / "arabicsrc_dev.jsonl").unlink()
    mix.build(tmp_path, {"nigerian": 1.0, "arabic": 0.5})
    assert not (tmp_path / "dev_arabic.jsonl").exists()


# -- per-group validation metrics ------------------------------------------------------


def test_group_wers_and_macro():
    from finetune_parakeet import format_groups, group_wers

    metrics = {"val_wer": 0.2, "dev_val_wer": 0.2, "dev_nigerian_val_wer": 0.3, "dev_arabic_val_wer/dataloader_idx_2": 0.1,
               "dev_native_val_wer": 0.05, "dev_commands_val_wer": 0.4, "val_loss": 1.0, "dev_nigerian_val_loss": 2.0}
    out = group_wers(metrics)
    assert out == {"val_wer": 0.2, "nigerian": 0.3, "arabic": 0.1, "native": 0.05, "commands": 0.4,
                   "accented_macro": pytest.approx(0.2)}
    table = format_groups({"best": out})
    assert "| best | 20.00% | 30.00% | 10.00% | 5.00% | 40.00% | 20.00% |" in table


def test_dev_manifests_order(tmp_path):
    from finetune_parakeet import dev_manifests

    for name in ("dev.jsonl", "dev_native.jsonl", "dev_nigerian.jsonl", "dev_other_l2.jsonl"):
        (tmp_path / name).write_text("")
    assert [p.name for p in dev_manifests(tmp_path, None, 0)] == ["dev.jsonl", "dev_nigerian.jsonl", "dev_native.jsonl"]


def test_command_split_keeps_train_when_voices_share_phrasings():
    phrasings = [f"Yappy, search the report number {i} today." for i in range(40)] + ["Press enter.", "New line."]
    rows = [M.row(f"audio/commands/{v}_{i}.flac", t, 2.0, f"tts:V{v}", "commands_tts", "commands")
            for v in range(20) for i, t in enumerate(phrasings)]
    train, dev = mix.split_commands(rows)
    held_long = {M.norm_key(r["text"]) for r in dev if len(r["text"].split()) >= 4}
    assert not held_long & {M.norm_key(r["text"]) for r in train}  # no 4+ word sentence in both
    assert {"Press enter.", "New line."} <= {r["text"] for r in train} & {r["text"] for r in dev}
    assert len(train) > 0.6 * len(rows) * 17 / 20  # most of the non-held voices' clips survive
    assert not {r["speaker"] for r in dev} & {r["speaker"] for r in train}


# -- command share, splicing, leak report ----------------------------------------------


def test_mix_commands_frac_sets_share_and_reports_zero_leaks(tmp_path):
    _small_world(tmp_path)
    rep = mix.build(tmp_path, {"nigerian": 1.0, "arabic": 0.5}, commands_frac=0.06, commands_max_repeat=50)
    cmd = rep["groups"]["commands"]
    assert cmd["share"] == pytest.approx(0.06, abs=0.01)
    assert cmd["repeat"] > 1
    assert rep["groups"]["native_replay"]["share"] == pytest.approx(0.18, abs=0.02)
    assert rep["leaks"] and not any(rep["leaks"].values())


def test_spliced_rows_with_held_command_voice_stay_out_of_train():
    tts = _cmd_rows()
    train0, dev0 = mix.split_commands(tts)
    held = {r["speaker"] for r in dev0}
    free = sorted({r["speaker"] for r in tts} - held)
    sp = [M.row(f"audio/commands/splice_{i}.flac", f"Real accented speech number {i}. Press enter.", 6.0,
                f"afrispeech:s{i}", "commands_splice", "commands", cmd_voice=v)
          for i, v in enumerate([*held, *free[:2]])]
    train, _ = mix.split_commands(tts + sp)
    kept = {r["cmd_voice"] for r in train if r["source"] == "commands_splice"}
    assert kept == set(free[:2])


def test_splice_from_bank_without_say(tmp_path):
    import numpy as np

    from yappy.trainset import command_clips as commands

    t = np.linspace(0, 1, 16000, dtype=np.float32)
    M.write_flac(0.3 * np.sin(2 * np.pi * 220 * t), tmp_path / "audio/commands/bank/press_enter.flac")
    M.write_jsonl(tmp_path / "commands_bank.jsonl", [{"audio_filepath": "audio/commands/bank/press_enter.flac",
                                                      "spoken": "press enter", "target": "Press enter.",
                                                      "voice": "Flo (English (US))", "group": "native",
                                                      "rate": 190}])
    M.write_flac(0.2 * np.sin(2 * np.pi * 150 * np.linspace(0, 3, 48000, dtype=np.float32)),
                 tmp_path / "audio/ng/a.flac")
    src = tmp_path / "afrispeech_train.jsonl"
    M.write_jsonl(src, [M.row("audio/ng/a.flac", "I went to the market today", 3.0, "afrispeech:x",
                              "afrispeech", "nigerian")])
    rows = commands.splice(tmp_path, 3, [src], workers=1, engine="say")
    assert len(rows) == 3 and all(r["text"] == "I went to the market today. Press enter." for r in rows)
    assert all(r["speaker"] == "afrispeech:x" and r["cmd_voice"] == "tts:Flo (English (US))" for r in rows)
    assert all(4.0 < r["duration"] < 6.0 for r in rows)
    assert len(M.read_jsonl(tmp_path / "commands_splice.jsonl")) == 3


def test_average_checkpoints(tmp_path):
    torch = pytest.importorskip("torch")
    from finetune_parakeet import average_checkpoints

    paths = []
    for i, w in enumerate((1.0, 2.0, 6.0)):
        sd = {"w": torch.full((2, 2), w, dtype=torch.bfloat16), "bn.num_batches_tracked": torch.tensor(7 + i)}
        torch.save({"state_dict": sd, "optimizer_states": []}, tmp_path / f"c{i}.ckpt")
        paths.append(str(tmp_path / f"c{i}.ckpt"))
    avg = average_checkpoints(paths)
    assert avg["w"].dtype == torch.bfloat16 and torch.allclose(avg["w"].float(), torch.full((2, 2), 3.0))
    assert int(avg["bn.num_batches_tracked"]) == 7  # integer buffers come from the best (first) checkpoint


def test_top_checkpoints_falls_back_to_filenames(tmp_path):
    pytest.importorskip("lightning")
    from lightning.pytorch.callbacks import ModelCheckpoint

    from finetune_parakeet import top_checkpoints

    for name in ("r--val_wer=0.1200-step=30.ckpt", "r--val_wer=0.1100-step=60.ckpt",
                 "r--val_wer=0.1100-step=60-last.ckpt", "r--val_wer=0.1300-step=90.ckpt"):
        (tmp_path / name).write_bytes(b"")
    cb = ModelCheckpoint(dirpath=str(tmp_path), monitor="val_wer")

    class T:
        callbacks = [cb]

    assert [Path(p).name for p in top_checkpoints(T, 2)] == ["r--val_wer=0.1100-step=60.ckpt",
                                                           "r--val_wer=0.1200-step=30.ckpt"]
    # A stale best_k_models (restored from an older checkpoint's callback state) must not hide newer files.
    cb.best_k_models = {str(tmp_path / "r--val_wer=0.1200-step=30.ckpt"): 0.11999}
    assert [Path(p).name for p in top_checkpoints(T, 5)] == ["r--val_wer=0.1100-step=60.ckpt",
                                                           "r--val_wer=0.1200-step=30.ckpt",
                                                           "r--val_wer=0.1300-step=90.ckpt"]


# -- punctuation / casing projection ---------------------------------------------------


def test_project_takes_format_from_hyp_and_words_from_ref():
    from yappy.trainset.punct import project

    ref = "in my last intervention I would I would also link to what Mrs Burs has said to Mr McCreevy"
    hyp = "In my last intervention, I would I would also link to what Ms Bires has said to Mr McCreevy."
    out, ov = project(ref, hyp)
    assert out == "In my last intervention, I would I would also link to what Mrs Burs has said to Mr McCreevy."
    assert ov > 0.8
    assert project("Will we ever forget it", "Will we ever forget it?")[0] == "Will we ever forget it?"


def test_project_fixes_shouting_and_falls_back_when_hyp_is_unrelated():
    from yappy.trainset.punct import project

    out, _ = project("INJECTABLE, INJECTION TIGAN, 100MG/ML. BP stable", "injectable, injection tigan, hundred mg per ml.")
    assert out.startswith("Injectable, injection tigan,") and "BP stable" in out and out.endswith(".")
    out, ov = project("the cat sat on the mat", "completely different words here")
    assert out == "The cat sat on the mat." and ov == 0.0
    assert project("BP 230/170 on presentation, most likely from HTN .", "")[0] == \
        "BP 230/170 on presentation, most likely from HTN."


def test_compact_encoder_selects_middle_ffn_weights():
    from compact_encoder import ffn_weights

    names = [f"encoder_layers_{i}_feed_forward{f}_linear{l}_weight_to_fp16"
             for i in range(6) for f in (1, 2) for l in (1, 2)]
    names += ["encoder_layers_3_self_attn_linear_q_weight_to_fp16", "encoder_pre_encode_out_weight_to_fp16",
              "encoder_layers_3_conv_depthwise_conv_weight_to_fp16"]
    picked = ffn_weights(names, n_layers=6, keep_edge=2)
    assert len(picked) == 8  # layers 2 and 3, four FFN matrices each
    assert all("feed_forward" in n and ("_2_" in n or "_3_" in n) for n in picked)


# -- AMI (conversational, CC BY 4.0) ------------------------------------------------------


def test_ami_text_drops_fillers_and_restores_i():
    from yappy.trainset.sources import ami_text

    assert ami_text("UM I THINK WE'RE GONNA MEET UP") == "I think we're gonna meet up"
    assert ami_text("I'M NOT SURE UH") == "I'm not sure"
    assert ami_text("YEAH") is None  # one word
    assert ami_text("MM-HMM UH-HUH") is None  # fillers only
    assert ami_text("YEAH OKAY", min_words=3) is None
    # Spelled acronyms are joined the way Parakeet writes them; false starts are dropped.
    assert ami_text("AND BACK LIGHT L. E. D. S") == "and back light LEDs"
    assert ami_text("IT HAS A L. C. D. AND A T. V.") == "it has a LCD and a TV"
    assert ami_text("W SO WE D WE JUST NEED THIS") == "so we we just need this"
    assert ami_text("NO I THINK TH THE THE TOP BUTTONS") == "no I think the the top buttons"
    assert ami_text("IT'S EASY TO KNOW M IF I PUSH IT") == "it's easy to know if I push it"


def _fake_ami(tmp_path):
    import io

    import pyarrow as pa
    import pyarrow.parquet as pq
    import soundfile as sf

    def wav(sec):
        buf = io.BytesIO()
        sf.write(buf, np.zeros(int(16000 * sec), np.float32), 16000, format="WAV")
        return buf.getvalue()

    def shard(name, rows):
        table = pa.Table.from_pylist([{
            "meeting_id": m, "audio_id": aid, "text": text,
            "audio": {"bytes": wav(end - begin), "path": aid + ".wav"},
            "begin_time": begin, "end_time": end, "microphone_id": "H00", "speaker_id": spk,
        } for m, aid, text, begin, end, spk in rows])
        path = tmp_path / "hub" / name
        path.parent.mkdir(exist_ok=True)
        pq.write_table(table, path, row_group_size=2)
        return str(path)

    return [
        shard("train-00000-of-00001.parquet", [
            ("ES2002a", "a1", "WE SHOULD START WITH THE BUDGET", 1.0, 3.0, "MEE001"),
            ("ES2002a", "a2", "YEAH", 3.0, 3.4, "MEE001"),  # backchannel: dropped
            ("ES2002a", "a3", "UM THE REMOTE NEEDS A BIGGER BUTTON", 4.0, 6.5, "FEE002"),
            ("ES2002a", "a4", "THIS SPEAKER IS ALSO IN TEST", 7.0, 9.0, "MEE009"),  # shared speaker: dropped
        ]),
        shard("validation-00000-of-00001.parquet", [("IS1008a", "d1", "LET'S LOOK AT THE DESIGN AGAIN", 1.0, 3.0, "FEE005")]),
        shard("test-00000-of-00001.parquet", [("EN2002a", "t1", "I MEAN WE'RE NOT EVEN THERE YET", 1.0, 2.5, "MEE009")]),
        shard("other-00000-of-00001.parquet", [("X", "x1", "IGNORED SPLIT NAME HERE", 1.0, 2.0, "MEE010")]),
    ]


def test_build_ami_splits_formats_and_drops_shared_speakers(tmp_path, monkeypatch):
    import huggingface_hub

    from yappy.trainset import sources

    class LocalFS:
        def open(self, path):
            return open(path, "rb")

    monkeypatch.setattr(huggingface_hub, "HfFileSystem", LocalFS)
    out = sources.build_ami(tmp_path, shards=_fake_ami(tmp_path))
    assert [r["text"] for r in out["train"]] == ["We should start with the budget.", "The remote needs a bigger button."]
    assert [r["text"] for r in out["dev"]] == ["Let's look at the design again."]
    assert out["eval"][0]["text_orig"] == "I mean we're not even there yet"
    assert {r["group"] for s in out.values() for r in s} == {"conversational"}
    assert all("_loc" not in r and "_sec" not in r for s in out.values() for r in s)
    assert (tmp_path / "ami_train.jsonl").exists() and (tmp_path / "ami_eval.jsonl").exists()
    assert (tmp_path / out["train"][0]["audio_filepath"]).exists()


# -- licences and --commercial-only ---------------------------------------------------


def _licensed_world(tmp_path):
    _write(tmp_path, "afrispeech_train.jsonl",
           [_row(f"afrispeech:{s}", f"nigerian speaker {s} line {i} goes here", "nigerian", "afrispeech", 10.0)
            for s in range(6) for i in range(30)])
    _write(tmp_path, "afrispeech_dev.jsonl",
           [_row(f"afrispeech:d{s}", f"nigerian dev {s} line {i} here", "nigerian", "afrispeech", 5.0)
            for s in range(2) for i in range(5)])
    _write(tmp_path, "commonvoice_train.jsonl",
           [_row(f"cv:{s}", f"spanish speaker {s} line {i} goes here", "spanish", "commonvoice", 10.0)
            for s in range(6) for i in range(30)])
    _write(tmp_path, "commonvoice_dev.jsonl",
           [_row(f"cv:d{s}", f"spanish dev {s} line {i} here", "spanish", "commonvoice", 5.0)
            for s in range(2) for i in range(5)])
    _write(tmp_path, "ami_train.jsonl",
           [_row(f"ami:M{s}", f"meeting speaker {s} line {i} goes here", "conversational", "ami", 4.0)
            for s in range(8) for i in range(40)])
    _write(tmp_path, "ami_dev.jsonl",
           [_row(f"ami:D{s}", f"meeting dev {s} line {i} here", "conversational", "ami", 3.0)
            for s in range(2) for i in range(5)])
    _write(tmp_path, "ami_eval.jsonl",
           [_row(f"ami:E{s}", f"meeting test {s} line {i} here", "conversational", "ami", 3.0)
            for s in range(2) for i in range(5)])
    _write(tmp_path, "saa_eval.jsonl", [_row("saa:1", "please call stella ask her", "arabic", "saa", 25.0)])
    _write(tmp_path, "librispeech_pc_train.jsonl",
           [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
            for s in range(10) for i in range(100)])
    splice = [M.row(f"audio/commands/splice_{i}.flac", f"spanish speaker 0 line {i} press enter.", 4.0, "cv:0",
                    "commands_splice", "commands", cmd_voice="tts:Voice1") for i in range(5)]
    _write(tmp_path, "commands_train.jsonl", _cmd_rows() + splice)


def test_row_licenses_follow_spliced_speech():
    from yappy.trainset.sources import commercial_ok, row_licenses

    assert row_licenses(_row("cv:1", "a b c d", "spanish", "commonvoice")) == ["CC0 1.0"]
    assert commercial_ok(_row("ami:1", "a b c d", "conversational", "ami"))
    assert not commercial_ok(_row("afrispeech:1", "a b c d", "nigerian", "afrispeech"))
    assert not commercial_ok(_row("x:1", "a b c d", "nigerian", "mystery"))  # unknown is never clean
    splice = M.row("a.flac", "t", 1.0, "afrispeech:7", "commands_splice", "commands", cmd_voice="tts:V")
    assert row_licenses(splice)[1] == "CC BY-NC-SA 4.0"


def test_mix_records_licences_and_adds_conversational_sets(tmp_path):
    _licensed_world(tmp_path)
    rep = mix.build(tmp_path, {"nigerian": 0.5, "spanish": 0.5, "conversational": 0.2})
    assert rep["commercial_only"] is False
    assert rep["licenses"]["ami"]["licenses"] == ["CC BY 4.0"]
    assert rep["licenses"]["afrispeech"]["commercial_ok"] is False
    assert rep["licenses"]["commands_splice"]["licenses"] == sorted(
        ["CC0 1.0", "macOS system voices (Apple licence: personal, non-commercial use)"])
    assert rep["groups"]["conversational"]["used_h"] > 0
    assert M.read_jsonl(tmp_path / "dev_conversational.jsonl")
    assert len(M.read_jsonl(tmp_path / "eval_ami.jsonl")) == 10
    assert rep["eval"]["ami"]["clips"] == 10
    assert any(r["source"] == "afrispeech" for r in M.read_jsonl(tmp_path / "train.jsonl"))


def test_commercial_only_refuses_non_commercial_sources_everywhere(tmp_path):
    _licensed_world(tmp_path)
    rep = mix.build(tmp_path, {"nigerian": 0.5, "spanish": 0.5, "conversational": 0.2}, commercial_only=True)
    written = [r for p in tmp_path.glob("*.jsonl") if p.name in {"train.jsonl", "dev.jsonl"}
               or p.name.startswith(("dev_", "eval_")) for r in M.read_jsonl(p)]
    assert written and {r["source"] for r in written} <= {"commonvoice", "ami", "librispeech_pc"}
    assert not (tmp_path / "dev_nigerian.jsonl").exists()
    assert not (tmp_path / "dev_commands.jsonl").exists()
    assert rep["licenses"]["afrispeech"]["refused_rows"] == 190
    assert rep["licenses"]["saa"]["refused_rows"] == 1
    assert rep["licenses"]["commands_tts"]["refused_rows"] == 200
    assert rep["licenses"]["commonvoice"]["refused_rows"] == 0
    assert "release licences only: CC0 / CC BY / CC BY-SA / Apache-2.0 (--commercial-only)" in rep["checks"]
    refused = next(w for w in rep["warnings"] if w.startswith("--commercial-only refused"))
    assert all(s in refused for s in ("afrispeech", "saa", "commands_tts", "commands_splice"))
    assert any("not commercial-clean" in w for w in rep["warnings"])
    # Sources that are refused anyway are not reported as missing.
    missing = next(w for w in rep["warnings"] if w.startswith("sources not built"))
    assert "l2arctic" not in missing and "voxpopuli" in missing
    saved = json.loads((tmp_path / "mix_report.json").read_text())
    assert saved["licenses"]["ami"]["commercial_ok"] is True


# -- yappy-0.1-beta training preset -----------------------------------------------------


def _finetune_args(monkeypatch, *argv):
    from finetune_parakeet import parse_args

    monkeypatch.setattr(sys, "argv", ["finetune_parakeet.py", "--data", "d", *argv])
    return parse_args()


def test_release_preset_and_defaults(monkeypatch):
    a = _finetune_args(monkeypatch, "--preset", "yappy-0.1-beta")
    assert (a.lr, a.soup, a.run, a.batch_duration) == (2.5e-5, [3, 5], "yappy-0.1-beta", 2400)
    a = _finetune_args(monkeypatch, "--preset", "yappy-0.1-beta", "--lr", "1e-5", "--run", "x")
    assert (a.lr, a.run) == (1e-5, "x")
    a = _finetune_args(monkeypatch)
    assert (a.preset, a.lr, a.soup, a.run) == ("a100", 5e-5, [5], "yappy-0.1-beta")
    assert _finetune_args(monkeypatch, "--soup", "0").soup == []
    assert _finetune_args(monkeypatch, "--smoke").run == "yappy-0.1-beta_smoke"


def test_pick_soup_only_when_it_beats_the_best_checkpoint():
    from finetune_parakeet import pick_soup

    soups = [{"k": 3, "val_wer": 0.101}, {"k": 5, "val_wer": 0.099}]
    assert pick_soup(soups, 0.100)["k"] == 5
    assert pick_soup(soups, 0.098) is None
    assert pick_soup([{"k": 3, "val_wer": 0.09}, {"k": 5, "val_wer": 0.09}], 0.1)["k"] == 3  # tie: fewer
    assert pick_soup([], 0.1) is None


def test_conversational_validation_group(tmp_path):
    from finetune_parakeet import dev_manifests, group_wers

    for name in ("dev.jsonl", "dev_conversational.jsonl", "dev_native.jsonl"):
        (tmp_path / name).write_text("")
    assert [p.name for p in dev_manifests(tmp_path, None, 0)] == ["dev.jsonl", "dev_native.jsonl",
                                                                  "dev_conversational.jsonl"]
    out = group_wers({"val_wer": 0.2, "dev_conversational_val_wer/dataloader_idx_3": 0.15})
    assert out == {"val_wer": 0.2, "conversational": 0.15}


# -- Kokoro command clips (Apache-2.0) ---------------------------------------------------


class _FakeKokoro:
    """Stands in for KokoroVoices: same voice table, a tone instead of speech."""

    from yappy.trainset.command_clips import KOKORO_VOICES as voices
    variants = (0.85, 1.0, 1.15)

    def __init__(self):
        self.calls = []

    def check(self):
        pass

    def random_variant(self, rng):
        return round(rng.uniform(0.85, 1.2), 2)

    def __call__(self, spoken, voice, speed, rng):
        self.calls.append((spoken, voice, speed))
        n = int(16000 * (0.6 + 0.05 * len(spoken.split())) / speed)
        return (0.2 * np.sin(2 * np.pi * 180 * np.arange(n) / 16000)).astype(np.float32)


def test_kokoro_build_tags_rows_and_renders_bank_without_say(tmp_path):
    from yappy.trainset import command_clips as commands
    from yappy.trainset.sources import commercial_ok, row_licenses

    synth = _FakeKokoro()
    rows = commands.build(tmp_path, n_tts=40, n_splice=0, engine="kokoro", synth=synth)
    assert len(rows) == 40 and {r["source"] for r in rows} == {"commands_kokoro"}
    assert all(r["speaker"].startswith("kokoro:") and r["audio_filepath"].startswith("audio/commands_kokoro/")
               for r in rows)
    assert {r["accent"] for r in rows} <= set(commands.KOKORO_VOICES)
    assert all(row_licenses(r) == ["Apache-2.0"] and commercial_ok(r) for r in rows)
    assert M.read_jsonl(tmp_path / "commands_kokoro.jsonl") == rows
    bank = M.read_jsonl(tmp_path / "commands_kokoro_bank.jsonl")
    n_voices = sum(map(len, commands.KOKORO_VOICES.values()))
    assert len(bank) == len(commands.TRAILING) * n_voices * 3 and {b["engine"] for b in bank} == {"kokoro"}
    assert not (tmp_path / "commands_train.jsonl").exists()  # macOS outputs untouched
    # Resuming reuses the cached audio and labels every clip with the same voice.
    again = commands.build(tmp_path, n_tts=40, n_splice=0, engine="kokoro", synth=_FakeKokoro())
    assert [r["speaker"] for r in again] == [r["speaker"] for r in rows]


def test_kokoro_splice_uses_only_commercial_clean_speech(tmp_path):
    from yappy.trainset import command_clips as commands

    commands.render_bank(tmp_path, "kokoro", _FakeKokoro())
    tone = 0.2 * np.sin(2 * np.pi * 150 * np.linspace(0, 3, 48000, dtype=np.float32))
    M.write_flac(tone, tmp_path / "audio/cv/a.flac")
    M.write_flac(tone, tmp_path / "audio/ng/a.flac")
    cv = tmp_path / "commonvoice_train.jsonl"
    M.write_jsonl(cv, [M.row("audio/cv/a.flac", "We met at the market", 3.0, "cv:x", "commonvoice", "nigerian")])
    afri = tmp_path / "afrispeech_train.jsonl"
    M.write_jsonl(afri, [M.row("audio/ng/a.flac", "I went to the clinic", 3.0, "afrispeech:y", "afrispeech",
                               "nigerian")])
    rows = commands.splice(tmp_path, 6, [cv, afri], workers=1)
    assert len(rows) == 6 and {r["speaker"] for r in rows} == {"cv:x"}  # AfriSpeech (NC) never spliced
    assert {r["source"] for r in rows} == {"commands_kokoro_splice"}
    assert all(r["cmd_voice"].startswith("kokoro:") for r in rows)
    assert (tmp_path / "commands_kokoro_splice.jsonl").exists() and not (tmp_path / "commands_splice.jsonl").exists()
    with pytest.raises(ValueError, match="commercial-clean"):
        commands.splice(tmp_path, 2, [afri], workers=1)


def _kokoro_rows(per_voice=6):
    from yappy.trainset.command_clips import KOKORO_VOICES

    return [M.row(f"audio/commands_kokoro/{v}_{i}.flac", f"Yappy, search the folder number {i} now.", 2.5,
                  f"kokoro:{v}", "commands_kokoro", "commands", accent=acc)
            for acc, vs in KOKORO_VOICES.items() for v in vs for i in range(per_voice)]


def test_command_dev_holds_out_whole_voices_per_accent_family():
    rows = _kokoro_rows()
    train, dev = mix.split_commands(rows)
    dev_voices = {r["speaker"] for r in dev}
    assert dev_voices and not dev_voices & {r["speaker"] for r in train}  # voice-disjoint
    accent = {r["speaker"]: r["accent"] for r in rows}
    held = {accent[v] for v in dev_voices}
    assert {"us", "uk", "indian"} <= held  # every family with 3+ voices gets an unseen dev voice
    assert not held & {"spanish", "brazilian", "italian"}  # 2-voice families keep both for training


def test_commercial_only_keeps_kokoro_commands_and_refuses_say_afrispeech_l2arctic(tmp_path):
    _licensed_world(tmp_path)  # AfriSpeech, SAA, macOS TTS + splices, Common Voice, AMI, LibriSpeech
    _write(tmp_path, "l2arctic_train.jsonl",
           [_row(f"l2arctic:A{s}", f"arabic speaker {s} line {i} goes here", "arabic", "l2arctic", 8.0)
            for s in range(4) for i in range(20)])
    _write(tmp_path, "commands_kokoro.jsonl", _kokoro_rows())
    _write(tmp_path, "commands_kokoro_splice.jsonl",
           [M.row(f"audio/commands_kokoro/splice_{i}.flac", f"spanish speaker 1 line {i} press enter.", 4.0,
                  "cv:1", "commands_kokoro_splice", "commands", accent="spanish", cmd_voice="kokoro:ef_dora")
            for i in range(5)]
           + [M.row(f"audio/commands_kokoro/splice_ng_{i}.flac", f"nigerian speaker 2 line {i} press enter.", 4.0,
                    "afrispeech:2", "commands_kokoro_splice", "commands", accent="nigerian",
                    cmd_voice="kokoro:ef_dora") for i in range(5)])
    rep = mix.build(tmp_path, {"nigerian": 0.5, "spanish": 0.5, "arabic": 0.5, "conversational": 0.2},
                    commercial_only=True)

    train = M.read_jsonl(tmp_path / "train.jsonl")
    dev_cmd = M.read_jsonl(tmp_path / "dev_commands.jsonl")
    held_out = [r for p in tmp_path.glob("*.jsonl") if p.name == "dev.jsonl" or p.name.startswith(("dev_", "eval_"))
                for r in M.read_jsonl(p)]
    # Kokoro commands are in: train and a voice-disjoint dev.
    assert {r["source"] for r in train if r["group"] == "commands"} == {"commands_kokoro", "commands_kokoro_splice"}
    assert dev_cmd and {r["source"] for r in dev_cmd} == {"commands_kokoro"}
    assert not {r["speaker"] for r in dev_cmd} & {r["speaker"] for r in train}
    # macOS say, AfriSpeech (incl. Kokoro splices of AfriSpeech speech) and L2-ARCTIC are out, everywhere.
    assert {r["source"] for r in train + held_out} <= {"commonvoice", "ami", "librispeech_pc", "commands_kokoro",
                                                         "commands_kokoro_splice"}
    assert not any(r["speaker"].startswith(("afrispeech:", "l2arctic:", "tts:")) for r in train + held_out)
    lic = rep["licenses"]
    assert lic["commands_kokoro"] == {"licenses": ["Apache-2.0"], "kept_licenses": ["Apache-2.0"],
                                      "commercial_ok": True, "rows": 222, "refused_rows": 0}
    assert lic["commands_kokoro_splice"]["kept_licenses"] == ["Apache-2.0", "CC0 1.0"]
    assert lic["commands_kokoro_splice"]["refused_rows"] == 5  # the AfriSpeech-speech splices
    assert lic["commands_tts"]["refused_rows"] == 200 and lic["l2arctic"]["refused_rows"] == 80
    refused = next(w for w in rep["warnings"] if w.startswith("--commercial-only refused"))
    for s in ("afrispeech", "commands_tts", "commands_splice", "l2arctic", "saa"):
        assert s in refused
    assert not any("no usable command clips" in w for w in rep["warnings"])
    # Speaker and hour counts per source, with the accent families of the TTS voices.
    by_src = rep["groups"]["commands"]["by_source"]
    assert set(by_src) == {"commands_kokoro", "commands_kokoro_splice"}
    assert by_src["commands_kokoro_splice"]["speakers"] == 1 and by_src["commands_kokoro"]["used_h"] > 0


def test_mix_report_breaks_groups_down_by_source_and_accent(tmp_path):
    rows = []
    for label, n_spk in (("nigerian", 3), ("ghanaian", 2), ("yoruba", 1)):
        rows += [M.row(f"audio/cv/{label}{s}_{i}.flac", f"{label} speaker {s} says line {i} today", 10.0,
                       f"cv:{label}{s}", "commonvoice", "nigerian", accent=label)
                 for s in range(n_spk) for i in range(30)]
    _write(tmp_path, "commonvoice_train.jsonl", rows)
    _write(tmp_path, "librispeech_pc_train.jsonl",
           [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
            for s in range(10) for i in range(100)])
    rep = mix.build(tmp_path, {"nigerian": 0.2}, commercial_only=True)
    ng = rep["groups"]["nigerian"]
    assert ng["by_source"]["commonvoice"]["speakers"] == 6
    assert {k: v["speakers"] for k, v in ng["by_accent"].items()} == {"ghanaian": 2, "nigerian": 3, "yoruba": 1}
    assert ng["by_accent"]["nigerian"]["available_h"] == pytest.approx(0.25)
    assert sum(v["used_h"] for v in ng["by_accent"].values()) == pytest.approx(ng["used_h"], abs=0.05)


# -- Phase 2 gates: mix report check, live curves ------------------------------------------


def test_check_report_passes_a_clean_release_mix_and_names_what_is_missing(tmp_path):
    _licensed_world(tmp_path)
    _write(tmp_path, "commands_kokoro.jsonl", _kokoro_rows())
    hours = {"nigerian": 0.5, "spanish": 0.5, "conversational": 0.2}
    errors, _, summary = mix.check_report(mix.build(tmp_path, hours, commercial_only=True))
    assert errors == ["no dev set for native: their val WER can't be watched"]
    _write(tmp_path, "librispeech_pc_dev.jsonl",
           [_row(f"librispeech:d{s}", f"native dev {s} line {i} aloud", "native", "librispeech_pc", 6.0)
            for s in range(3) for i in range(10)])
    errors, warnings, summary = mix.check_report(mix.build(tmp_path, hours, commercial_only=True))
    assert errors == []
    assert "| conversational |" in summary and "commands_kokoro" in summary
    assert "kept licences: Apache-2.0, CC BY 4.0, CC0 1.0" in summary


def test_check_report_fails_lab_mixes_and_leaks(tmp_path):
    _licensed_world(tmp_path)
    rep = mix.build(tmp_path, {"nigerian": 0.5, "spanish": 0.5, "conversational": 0.2})
    errors, _, _ = mix.check_report(rep)
    assert "not built with --commercial-only" in errors
    assert any("non-commercial licences" in e and "CC BY-NC-SA 4.0" in e for e in errors)
    leaky = rep | {"commercial_only": True, "leaks": {**rep["leaks"], "train_speakers_in_dev_or_eval": 2}}
    assert any(e.startswith("leaks:") for e in mix.check_report(leaky)[0])


def test_curves_verdict_guards_conversational_and_native():
    from curves import table, verdict

    base = {"step": 0, "val_wer": 0.10, "conversational": 0.20, "native": 0.05, "nigerian": 0.30, "commands": 0.40}
    good = {"step": 500, "val_wer": 0.08, "conversational": 0.199, "native": 0.05, "nigerian": 0.25, "commands": 0.2}
    drift = {"step": 1000, "val_wer": 0.07, "conversational": 0.213, "native": 0.05, "nigerian": 0.24, "commands": 0.2}
    lines, ok = verdict([base, good])
    assert ok and any("conversational" in l and "flat or better" in l for l in lines)
    assert any("nigerian" in l and "dropping" in l for l in lines)
    lines, ok = verdict([base, good, drift])  # best val_wer is the drifting checkpoint: +1.3 pt
    assert not ok and any("conversational" in l and "REGRESSED" in l and "+1.30 pt" in l for l in lines)
    assert verdict([base]) == (["only the baseline so far"], True)
    assert "| baseline |" in table([base, good]) and "(-5.0)" in table([base, good])


def test_balanced_mix_gives_every_accent_the_same_hours_and_caps_repeats(tmp_path):
    def world(n_ng, n_ar):
        _write(tmp_path, "commonvoice_train.jsonl",
               [_row(f"cv:ng{s}", f"nigerian speaker {s} says line {i} today", "nigerian", "commonvoice", 10.0)
                for s in range(n_ng) for i in range(30)]
               + [_row(f"cv:ar{s}", f"arabic speaker {s} says line {i} today", "arabic", "commonvoice", 10.0)
                  for s in range(n_ar) for i in range(30)]
               + [_row(f"cv:es{s}", f"spanish speaker {s} says line {i} today", "spanish", "commonvoice", 10.0)
                  for s in range(n_ng) for i in range(30)])
        _write(tmp_path, "librispeech_pc_train.jsonl",
               [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
                for s in range(10) for i in range(100)])

    world(n_ng=24, n_ar=2)  # 2 h Nigerian and Spanish, ~0.17 h Arabic
    rep = mix.build(tmp_path, balanced=0.5, commercial_only=True)
    used = rep["balance"]["used_h"]
    assert used["nigerian"] == pytest.approx(0.5, abs=0.02) and used["spanish"] == pytest.approx(0.5, abs=0.02)
    assert rep["groups"]["arabic"]["repeat"] <= 2.0 and used["arabic"] == pytest.approx(0.33, abs=0.05)
    assert rep["groups"]["nigerian"]["target_h"] == rep["groups"]["arabic"]["target_h"] == 0.5
    _, warnings, summary = mix.check_report(rep)
    assert "accent balance" in summary
    assert any(w.startswith("unbalanced accents") and "arabic" in w and "eastern_european" in w for w in warnings)
    assert not any(w.startswith("unbalanced") and "nigerian" in w.split(":")[1].split("get")[0] for w in warnings)


def test_mix_all_uses_a_pool_once_and_loads_per_source_splices(tmp_path):
    _write(tmp_path, "voxpopuli_en_train.jsonl",
           [M.row(f"audio/voxpopuli_en/{s}_{i}.flac", f"member {s} speaks about item {i} today", 10.0,
                  f"voxpopuli:{s}", "voxpopuli_en", "other_l2", accent="european") for s in range(20) for i in range(20)])
    _write(tmp_path, "librispeech_pc_train.jsonl",
           [_row(f"librispeech:{s}", f"native {s} reads line {i} aloud", "native", "librispeech_pc", 12.0)
            for s in range(10) for i in range(100)])
    _write(tmp_path, "commands_kokoro.jsonl", _kokoro_rows())
    for tag in ("cv", "vp"):
        _write(tmp_path, f"commands_kokoro_splice_{tag}.jsonl",
               [M.row(f"audio/commands_kokoro/splice_{tag}_{i:05d}.flac", f"{tag} speech {i} goes on. Press enter.", 5.0,
                      f"voxpopuli:{i}", "commands_kokoro_splice", "commands", accent="other_l2",
                      cmd_voice="kokoro:ef_dora") for i in range(3)])
    rep = mix.build(tmp_path, {"other_l2": mix.ALL}, commercial_only=True)
    g = rep["groups"]["other_l2"]
    assert g["target_h"] == "all" and g["repeat"] == 1.0 and g["used_h"] == g["available_h"]
    assert {"commands_kokoro_splice_cv", "commands_kokoro_splice_vp"} <= set(rep["sources"]["commands"])
    assert rep["groups"]["commands"]["sources"]["commands_kokoro_splice"] > 0  # some held out as dev phrasings
    assert rep["licenses"]["voxpopuli_en"]["kept_licenses"] == ["CC0 1.0"]


def test_splice_tag_names_outputs_per_source(tmp_path):
    from yappy.trainset import command_clips as commands

    commands.render_bank(tmp_path, "kokoro", _FakeKokoro())
    tone = 0.2 * np.sin(2 * np.pi * 150 * np.linspace(0, 3, 48000, dtype=np.float32))
    M.write_flac(tone, tmp_path / "audio/vp/a.flac")
    src = tmp_path / "voxpopuli_en_train.jsonl"
    M.write_jsonl(src, [M.row("audio/vp/a.flac", "We met in Brussels", 3.0, "voxpopuli:1", "voxpopuli_en", "other_l2")])
    rows = commands.splice(tmp_path, 2, [src], workers=1, tag="vp")
    assert len(rows) == 2 and all("/splice_vp_" in r["audio_filepath"] for r in rows)
    assert (tmp_path / "commands_kokoro_splice_vp.jsonl").exists()


def test_convert_all_resumes_after_a_killed_worker(tmp_path, monkeypatch):
    from concurrent.futures.process import BrokenProcessPool

    from yappy.trainset import sources

    calls = []

    def flaky(fn, items, workers, desc=""):
        calls.append(workers)
        if len(calls) == 1:
            raise BrokenProcessPool("worker killed")
        return [1.0 for _ in items]

    monkeypatch.setattr(M, "parallel_map", flaky)
    assert sources._convert_all(tmp_path, [("a", "b")] * 3, 8, "test") == [1.0, 1.0, 1.0]
    assert calls == [8, 4]


def test_mp3_is_decoded_by_ffmpeg_not_libsndfile(monkeypatch):
    import subprocess

    import soundfile

    monkeypatch.setattr(soundfile, "read", lambda *a, **k: (_ for _ in ()).throw(AssertionError("libsndfile used")))
    seen = {}

    def fake_run(cmd, input=None, capture_output=True, check=True):
        seen["cmd"] = cmd
        return subprocess.CompletedProcess(cmd, 0, np.zeros(160, np.float32).tobytes(), b"")

    monkeypatch.setattr(subprocess, "run", fake_run)
    audio, sr = M.decode("/x/common_voice_en_1.mp3")
    assert seen["cmd"][0] == "ffmpeg" and sr == 16000 and len(audio) == 160
    M.decode(b"ID3\x04rest-of-an-mp3")
    assert seen["cmd"][seen["cmd"].index("-i") + 1] == "pipe:0"


def test_edacc_in_a_hash_is_not_edacc(tmp_path):
    # A clip name that happens to contain the letters, as in a real Mexico-learners hash.
    ok = M.row("audio/mexico_learners/95-2b65f645c8a5d70aedaccbc661f26f40.flac", "hello there", 2.0,
               "mexico_learners:95", "mexico_learners", "spanish")
    M.write_jsonl(tmp_path / "x.jsonl", [ok])
    for path in ("audio/edacc_dev/x.flac", "audio/x/edacc-12.flac"):
        with pytest.raises(M.LeakError):
            M.assert_no_edacc([{**ok, "audio_filepath": path}])
