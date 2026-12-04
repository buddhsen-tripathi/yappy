import io

import numpy as np
import pyarrow as pa
import pyarrow.parquet as pq
import pytest

from yappy.trainset import extras as X
from yappy.trainset import manifest as M
from yappy.trainset import mix
from yappy.trainset.sources import COMMERCIAL_OK, LICENSES, commercial_ok, weights_licence


def _wav(sec=1.5):
    import soundfile as sf

    buf = io.BytesIO()
    sf.write(buf, 0.2 * np.sin(np.arange(int(16000 * sec)) / 7), 16000, format="WAV")
    return buf.getvalue()


def test_licences_allow_sharealike_but_never_noncommercial():
    assert LICENSES["earnings22"] == "CC BY-SA 4.0" and LICENSES["nigerian_english"] == "Apache-2.0"
    assert all(LICENSES[e] in COMMERCIAL_OK for e in X.EXTRAS)
    assert not commercial_ok(M.row("a.flac", "t", 1.0, "afrispeech:1", "afrispeech", "nigerian"))
    assert weights_licence({"CC0 1.0", "CC BY 4.0"}) == "CC BY 4.0"
    assert weights_licence({"CC0 1.0", "CC BY-SA 4.0"}) == "CC BY-SA 4.0"


def test_earnings22_maps_company_country_to_groups_and_drops_native():
    e = X.EXTRAS["earnings22"]
    countries = {"1": "Spain", "2": "Ghana", "3": "India", "4": "United States"}
    assert X.classify(e, {"file_id": "1"}, countries) == ("spanish", "spain")
    assert X.classify(e, {"file_id": "2"}, countries) == ("nigerian", "ghanaian")
    assert X.classify(e, {"file_id": "3"}, countries) == ("other_l2", "south_asian")
    assert X.classify(e, {"file_id": "4"}, countries) is None


def test_build_parquet_reads_text_first_and_converts_only_chosen_rows(tmp_path, monkeypatch):
    import fsspec

    monkeypatch.setattr(X, "_hf", lambda: fsspec.filesystem("file"))
    rows = [{"audio": {"bytes": _wav(), "path": f"{i}.wav"}, "sentence": f"Speaker {i % 30} reads line number {i}.",
             "client_id": f"user_{i % 30}", "age": 30 if i % 10 else 8} for i in range(300)]
    path = tmp_path / "src" / "train.parquet"
    path.parent.mkdir()
    pq.write_table(pa.Table.from_pylist(rows), path, row_group_size=40)
    e = X.Extra("fake_ng", "parquet", "x/y", "Apache-2.0", "nigerian", "nigerian", text="sentence",
                speaker="client_id", per_speaker=8, filters={"age": X._adult})
    out = X.build_parquet(tmp_path / "root", e, workers=2, shards=[str(path)])
    allrows = [r for rs in out.values() for r in rs]
    assert len(allrows) == 27 * 8  # speakers 0, 10, 20 are children in every row: filtered out; the rest capped at 8
    assert all(r["group"] == "nigerian" and r["accent"] == "nigerian" and r["speaker"].startswith("fake_ng:user_")
               for r in allrows)
    assert out["eval"] or out["dev"]  # a target accent gets held-out speakers
    M.assert_speaker_disjoint(out)
    flacs = list((tmp_path / "root" / "audio" / "fake_ng").glob("*.flac"))
    assert len(flacs) == len(allrows) and all(1.4 < r["duration"] < 1.6 for r in allrows)


def test_split_rows_keeps_non_target_eval_speakers_in_training():
    rows = [M.row(f"a/{s}_{i}.flac", f"line {i} by {s}", 2.0, f"x:{s}", "x", "other_l2", accent="east_asian")
            for s in range(40) for i in range(3)]
    out = X.split_rows(rows)
    assert not out["eval"] and out["dev"] and len(out["train"]) + len(out["dev"]) == len(rows)
    assert X.split_rows(rows[:6]) == {"train": rows[:6], "dev": [], "eval": []}  # 2 speakers: all train


def test_parse_learner_tables_matches_columns_and_files_loosely():
    audio = {"/x/clips/spk1/a_01.wav", "/x/clips/spk2/b_02.webm"}
    tables = {"meta.tsv": "Participant\tFile Name\tTranscript\nP1\ta_01.wav\tI live in Puebla.\n"
                          "P2\tb_02\tWe go to school.\nP3\tmissing.wav\tNot here.\n"}
    got = X.parse_learner_tables(tables, audio)
    assert got == [("/x/clips/spk1/a_01.wav", "I live in Puebla.", "P1"), ("/x/clips/spk2/b_02.webm", "We go to school.", "P2")]
    assert X.parse_learner_tables({"bad.csv": "foo,bar\n1,2\n"}, audio) == []


def test_source_hours_caps_seen_data_but_not_held_out(tmp_path):
    def write(name, rows):
        M.write_jsonl(tmp_path / name, rows)

    write("voxpopuli_en_train.jsonl", [M.row(f"audio/vp/{s}_{i}.flac", f"member {s} speaks on item {i} now", 10.0,
                                             f"voxpopuli:{s}", "voxpopuli_en", "other_l2", accent="european")
                                       for s in range(30) for i in range(36)])  # 3 h
    write("librispeech_pc_train.jsonl", [M.row(f"audio/ls/{s}_{i}.flac", f"native {s} reads line {i} aloud", 12.0,
                                               f"librispeech:{s}", "librispeech_pc", "native")
                                         for s in range(10) for i in range(100)])
    rep = mix.build(tmp_path, {"other_l2": mix.ALL}, source_hours={"voxpopuli_en": 1.0}, commercial_only=True)
    assert rep["source_caps"]["voxpopuli_en"] == {"available_h": 3.0, "kept_h": 1.0}
    assert rep["groups"]["other_l2"]["used_h"] == pytest.approx(1.0, abs=0.05)
    assert rep["weights_licence"] == "CC BY 4.0"


@pytest.mark.parametrize("raw,clean", [
    ("Uh, there are a number of brands within uh, the group uh, but indeed", "There are a number of brands within the group but indeed"),
    ("We, um, expect growth. Hmm.", "We expect growth."),
    ("THIS IS A PRETTY GOOD PLACE TO START", "THIS IS A PRETTY GOOD PLACE TO START"),
    ("the summer was hot", "the summer was hot"),  # 'er' inside words is untouched
    ("uh", None),
])
def test_extras_text_drops_fillers(raw, clean):
    assert X._text(raw) == clean


def test_audio_column_found_by_type_whatever_its_name():
    schema = pa.schema([("text", pa.string()), ("audio_filepath", pa.struct([("bytes", pa.binary()), ("path", pa.string())]))])
    assert X.audio_column(schema) == "audio_filepath"
    assert X.audio_column(pa.schema([("audio", pa.binary()), ("x", pa.int32())])) == "audio"
    with pytest.raises(KeyError):
        X.audio_column(pa.schema([("text", pa.string())]))


def test_hour_budget_reads_whole_row_groups_not_rows_from_all_of_them(tmp_path, monkeypatch):
    import fsspec

    monkeypatch.setattr(X, "_hf", lambda: fsspec.filesystem("file"))
    rows = [{"clip": {"bytes": _wav(1.0), "path": f"{i}.wav"}, "transcription": f"LECTURE {i % 40} LINE NUMBER {i}",
             "speaker_name": f"Prof {i % 40}"} for i in range(800)]
    path = tmp_path / "src" / "train.parquet"
    path.parent.mkdir()
    pq.write_table(pa.Table.from_pylist(rows), path, row_group_size=50)  # 16 row groups
    e = X.Extra("fake_nptel", "parquet", "x/y", "CC BY 3.0", "other_l2", "south_asian", text="transcription",
                speaker="speaker_name", hours=50 * 5.0 / 3600 * 2, per_speaker=1000)  # about two row groups' worth
    out = X.build_parquet(tmp_path / "root", e, workers=2, shards=[str(path)])
    kept = [r for rs in out.values() for r in rs]
    assert 0 < len(kept) <= 150  # whole row groups up to the budget (+ headroom), not rows from all 16
    assert {r["accent"] for r in kept} == {"south_asian"}


def test_sets_needing_permission_are_skipped_unless_permitted(tmp_path, monkeypatch, capsys):
    from yappy.trainset import curate as C

    built = []
    monkeypatch.setattr(X, "build", lambda root, name, workers: built.append(name))
    monkeypatch.setattr(C, "stage", lambda *a, **k: None)
    monkeypatch.setattr(C, "is_staged", lambda staging, name: False)
    cfg = {"extras": ["mexico_learners", "indolearner", "bahana"], "workers": 1}
    C._extras(tmp_path, None, cfg)
    assert built == ["mexico_learners"]
    assert "bahana: skipped" in capsys.readouterr().out
    C._extras(tmp_path, None, {**cfg, "permitted": ["bahana"]})
    assert built[1:] == ["mexico_learners", "bahana"]
