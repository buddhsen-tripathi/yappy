"""Public benchmark suite: materialization, selection, scoring helpers and the leaderboard (no network, no models)."""

from __future__ import annotations

import io
import json
from pathlib import Path

import numpy as np
import pyarrow as pa
import pyarrow.parquet as pq
import pytest
import soundfile as sf

from yappy import bench
from yappy.evalsets import public_benchmarks as PB


def _wav(seconds: float, sr: int = 16000) -> bytes:
    buf = io.BytesIO()
    t = np.arange(int(seconds * sr)) / sr
    sf.write(buf, (0.1 * np.sin(2 * np.pi * 220 * t)).astype(np.float32), sr, format="WAV")
    return buf.getvalue()


# ----------------------------------------------------------------------------
# Reference text
# ----------------------------------------------------------------------------


def test_ami_text_is_lowercased_and_collapsed():
    assert PB.clean_ami("YEAH  WE'RE GONNA   MEET UP") == "yeah we're gonna meet up"
    assert PB.clean_ami("  ") == ""
    assert PB.clean_ami(None) == ""


def test_fleurs_prefers_raw_transcription():
    assert PB.clean_fleurs("Unfortunately, studying  traffic flow.", "unfortunately studying traffic flow") \
        == "Unfortunately, studying traffic flow."
    assert PB.clean_fleurs(None, "lower case only") == "lower case only"
    assert PB.clean_fleurs("", "") == ""


def test_librispeech_text():
    assert PB.clean_librispeech("HE HOPED THERE WOULD BE STEW") == "he hoped there would be stew"


# ----------------------------------------------------------------------------
# Selection
# ----------------------------------------------------------------------------


def _rows(n_speakers=6, per=20):
    return [{"id": f"s{s}_{i:03d}", "speaker": f"s{s}"} for s in range(n_speakers) for i in range(per)]


def test_select_is_deterministic_balanced_and_capped():
    rows = _rows()
    a = PB.select(rows, 30)
    b = PB.select(list(reversed(rows)), 30)
    assert a == b  # input order doesn't matter
    assert len(a) == 30
    counts = {}
    for r in a:
        counts[r["speaker"]] = counts.get(r["speaker"], 0) + 1
    assert set(counts.values()) == {5}  # round-robin: every speaker gets the same share
    assert [r["id"] for r in a] == sorted(r["id"] for r in a)


def test_select_smaller_limit_is_subset_and_no_limit_keeps_all():
    rows = _rows()
    assert {r["id"] for r in PB.select(rows, 12)} <= {r["id"] for r in PB.select(rows, 30)}
    assert len(PB.select(rows, None)) == len(rows)
    assert len(PB.select(rows, 0)) == len(rows)
    assert len(PB.select(rows, 10_000)) == len(rows)


# ----------------------------------------------------------------------------
# Materialization
# ----------------------------------------------------------------------------


def test_ami_from_fake_parquet(tmp_path, monkeypatch):
    shard = tmp_path / "hub" / "test-00000-of-00001.parquet"
    shard.parent.mkdir()
    rows = [
        {"meeting_id": "ES2004a", "audio_id": f"AMI_ES2004a_H0{k % 2}_SPK{k % 3}_{k:04d}",
         "text": text, "audio": {"bytes": _wav(1.0 + k * 0.1), "path": None},
         "begin_time": 0.0, "end_time": 1.0, "microphone_id": "H00", "speaker_id": f"SPK{k % 3}"}
        for k, text in enumerate(["YEAH WE'RE GONNA MEET UP", "I MEAN WE'RE NOT EVEN THERE YET", "",
                                  "OKAY", "SO THE REMOTE CONTROL", "MM-HMM"])
    ]
    pq.write_table(pa.Table.from_pylist(rows), shard, row_group_size=2)
    monkeypatch.setattr(PB, "_hf_files", lambda pattern: [str(shard)])

    root = tmp_path / "public"
    path = PB.materialize("ami", root)
    got = PB.load(path)
    assert len(got) == 5  # the empty transcript is dropped
    assert {r["text"] for r in got} >= {"yeah we're gonna meet up", "okay"}
    for r in got:
        assert not Path(r["audio_filepath"]).is_absolute() and ".." not in r["audio_filepath"]
        audio, sr = sf.read(r["path"])
        assert sr == 16000 and abs(len(audio) / sr - r["duration"]) < 0.01
        assert r["speaker"].startswith("ami:")
    assert path == root / "ami" / "ami.jsonl"

    capped = PB.materialize("ami", root, limit=3)
    assert capped.name == "ami_n3.jsonl" and len(PB.load(capped)) == 3
    assert PB.materialize("ami", root, limit=3) == capped  # cached: not rebuilt


def test_fleurs_from_fake_parquet(tmp_path, monkeypatch):
    f = tmp_path / "0000.parquet"
    rows = [{"id": 1980 + k // 2, "num_samples": 16000, "path": f"{k}123.wav",
             "audio": {"bytes": _wav(1.5), "path": f"{k}123.wav"},
             "transcription": "lower case", "raw_transcription": f"Sentence number {k}.", "gender": k % 2,
             "lang_id": 19, "language": "English", "lang_group_id": 0} for k in range(4)]
    pq.write_table(pa.Table.from_pylist(rows), f)
    monkeypatch.setattr(PB, "_hf_files", lambda pattern: [str(f)])
    got = PB.load(PB.materialize("fleurs", tmp_path / "public"))
    assert [r["text"] for r in got] == [f"Sentence number {k}." for k in range(4)]
    assert len({r["id"] for r in got}) == 4  # two readings per sentence, both kept
    assert {r["speaker"] for r in got} == {"fleurs:1980", "fleurs:1981"}


def test_librispeech_from_fake_layout(tmp_path, monkeypatch):
    def fake_download(subset, raw):
        d = raw / "LibriSpeech" / subset / "1089" / "134686"
        d.mkdir(parents=True)
        lines = []
        for i in range(3):
            uid = f"1089-134686-{i:04d}"
            sf.write(d / f"{uid}.flac", np.zeros(16000 * (i + 1), np.float32), 16000)
            lines.append(f"{uid} HE HOPED THERE WOULD BE STEW {i}")
        (d / "1089-134686.trans.txt").write_text("\n".join(lines) + "\n")
        return raw / "LibriSpeech" / subset

    monkeypatch.setattr(PB, "_download_librispeech", fake_download)
    root = tmp_path / "public"
    got = PB.load(PB.materialize("librispeech_clean", root))
    assert [r["duration"] for r in got] == [1.0, 2.0, 3.0]
    assert got[0]["text"] == "he hoped there would be stew 0"
    assert got[0]["audio_filepath"].startswith("raw/LibriSpeech/test-clean/")  # referenced in place
    assert all(Path(r["path"]).exists() for r in got)


def test_unknown_set_is_rejected(tmp_path):
    with pytest.raises(ValueError):
        PB.materialize("timit", tmp_path)


# ----------------------------------------------------------------------------
# Scoring helpers and the leaderboard
# ----------------------------------------------------------------------------


def test_latency_buckets_and_percentiles():
    rows = [{"sec": 1.0, "ms": float(ms)} for ms in range(1, 101)]  # ~1 s bucket: 1..100 ms
    rows += [{"sec": 5.0, "ms": 50.0}, {"sec": 9.0, "ms": 999.0}]  # 9 s falls in no bucket
    t = bench.latency_table(rows)
    assert t["~1s"]["n"] == 100
    assert t["~1s"]["p50"] == pytest.approx(50.5)
    assert t["~1s"]["p99"] == pytest.approx(99.01)
    assert t["~5s"] == {"p50": 50.0, "p99": 50.0, "n": 1}
    assert t["~15s"]["n"] == 0 and t["~15s"]["p50"] != t["~15s"]["p50"]  # NaN when empty


def test_command_summary():
    rows = [
        {"say": "Yappy undo", "want": [["undo", ""]], "got": [("undo", "")], "ok": True},
        {"say": "Yappy search this", "want": [["search", "this"]], "got": [], "ok": False},
        {"say": "Best regards, new paragraph", "want": [["new_paragraph", ""]], "got": [("new_paragraph", "")],
         "ok": True},
        {"say": "Happy birthday Sam", "want": [], "got": [], "ok": True},
        {"say": "To submit the form you just press enter", "want": [], "got": [("press_key", "enter")], "ok": False},
    ]
    c = bench.command_summary(rows)
    assert c["wake"] == 0.5 and c["trailing"] == 1.0
    assert c["false_triggers"] == 0.5 and c["all"] == 0.6
    assert (c["n_wake"], c["n_trailing"], c["n_negative"]) == (2, 1, 2)


def _fake_summary(name, wer, limit=None):
    return {"model": name, "wer": wer, "wer_boost": {},
            "avg_wer": sum(wer.values()) / len(wer),
            "commands": {"all": 0.9, "wake": 0.8, "trailing": 1.0, "false_triggers": 0.0, "n": 209},
            "bundle_mb": 698.4, "memory_mb": 61.9, "load_s": 2.0,
            "latency": {"~1s": {"p50": 42.0, "p99": 51.0, "n": 10}, "~5s": {"p50": 52.0, "p99": 67.0, "n": 10},
                        "~15s": {"p50": float("nan"), "p99": float("nan"), "n": 0}},
            "clips": {k: 100 for k in wer}, "hours": {k: 0.25 for k in wer}, "speakers": {k: 7 for k in wer},
            "limit": limit}


def test_render_public_leaderboard():
    wer = {"edacc": 0.126, "librispeech_clean": 0.021, "librispeech_other": 0.045, "ami": 0.161, "fleurs": 0.052}
    md = bench.render_public([_fake_summary("yappy-0.1-beta", wer),
                              _fake_summary("parakeet-tdt-0.6b-v3", {k: v + 0.01 for k, v in wer.items()})], "run1")
    lines = md.splitlines()
    head = next(l for l in lines if l.startswith("| model |"))
    assert head == ("| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | "
                    "false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |")
    row = next(l for l in lines if l.startswith("| yappy-0.1-beta |"))
    assert "| 12.6% | 2.1% | 4.5% | 16.1% | 5.2% | **8.1%** |" in row
    assert "| 80.0% | 100.0% | 0.0% | 698 MB | 62 MB | 42 / 51 ms | 52 / 67 ms | n/a / n/a ms |" in row
    for lic in ("CC BY-SA 4.0", "CC BY 4.0"):
        assert lic in md
    assert "Whisper's English text normalizer" in md
    assert "Quick run" not in md
    assert "Quick run" in bench.render_public([_fake_summary("m", wer, limit=50)], "quick")


def test_render_public_only_shows_sets_that_ran():
    md = bench.render_public([_fake_summary("m", {"ami": 0.2})], "r")
    head = next(l for l in md.splitlines() if l.startswith("| model |"))
    assert "AMI" in head and "EdAcc" not in head and "FLEURS" not in head


def test_public_report_writes_md_and_json(tmp_path, monkeypatch):
    run = tmp_path / "run"
    (run / bench.PUBLIC_DIR).mkdir(parents=True)
    rows = [{"id": "a", "group": "read", "speaker": "x", "sec": 1.0, "ms": 40.0, "ref": "hello world",
             "hyp": "hello word"}]
    cmd = [{"accent": "native_us", "say": "Yappy undo", "want": [["undo", ""]], "got": [["undo", ""]], "ok": True,
            "sec": 1.2, "ms": 45.0}]
    (run / bench.PUBLIC_DIR / "m.json").write_text(json.dumps({
        "model": "m", "load_s": 1.0, "mem": {"est_model_mb": 60.0}, "bundle_mb": 400.0, "limit": None,
        "sets": {"librispeech_clean": rows}, "sets_boost": {}, "commands": cmd}))
    md = bench.public_report(run)
    assert (run / "public_report.md").read_text() == md
    assert "| m | 50.0% | **50.0%** |" in md
    data = json.loads((run / "public_report.json").read_text())  # standard JSON: NaN written as null
    assert data[0]["latency"]["~15s"]["p50"] is None
    assert data[0]["wer"]["librispeech_clean"] == 0.5


def test_dir_mb_counts_symlinked_files_once(tmp_path):
    blob = tmp_path / "blobs" / "x"
    blob.parent.mkdir()
    blob.write_bytes(b"\0" * 2_000_000)
    snap = tmp_path / "snap"
    snap.mkdir()
    (snap / "a.bin").symlink_to(blob)
    (snap / "b.bin").symlink_to(blob)
    assert bench.dir_mb(snap) == pytest.approx(2.0)
