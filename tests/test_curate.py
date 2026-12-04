import io
import tarfile

import numpy as np
import pytest

from yappy.trainset import curate
from yappy.trainset import manifest as M


def _flac(root, rel, sec=1.0):
    t = np.linspace(0, sec, int(16000 * sec), dtype=np.float32)
    M.write_flac(0.2 * np.sin(2 * np.pi * 200 * t), root / rel)


def _source(root, name, n, group="other_l2"):
    rows = []
    for i in range(n):
        rel = f"audio/{name}/{i}.flac"
        _flac(root, rel)
        rows.append(M.row(rel, f"{name} line {i}", 1.0, f"{name}:s{i % 3}", name, group))
    M.write_jsonl(root / f"{name}_train.jsonl", rows)
    return rows


def test_stage_final_pack_unpack_round_trip(tmp_path):
    root, staging, out, box = tmp_path / "work", tmp_path / "store/staging", tmp_path / "store/curated", tmp_path / "box"
    a, b = _source(root, "srcA", 6), _source(root, "srcB", 5)
    curate.stage(root, "srcA", staging, ["srcA_*.jsonl"])
    curate.stage(root, "srcB", staging, ["srcB_*.jsonl"])
    assert curate.is_staged(staging, "srcA") and not list((root / "audio").rglob("*.flac"))  # local audio gone

    # A fresh session: manifests come back from staging; the "mix" keeps only some rows.
    (root / "srcA_train.jsonl").unlink()
    assert sorted(curate.restore_manifests(staging, root)) == ["srcA_train.jsonl", "srcB_train.jsonl"]
    M.write_jsonl(root / "train.jsonl", a[:4] + a[:4] + b[:2])  # repeats are packed once
    M.write_jsonl(root / "dev.jsonl", [b[3]])
    M.write_jsonl(root / "eval_ami.jsonl", [b[4]])
    (root / "mix_report.json").write_text("{}")

    index = curate.final_pack(root, staging, out, shard_bytes=40_000)
    assert index["files"] == 8 and len(index["shards"]) > 1
    assert not staging.exists() or not any(staging.iterdir())  # only the curated set is left
    assert {p.name for p in out.glob("*.jsonl")} == {"train.jsonl", "dev.jsonl", "eval_ami.jsonl"}

    curate.unpack(out, box)
    assert (box / "mix_report.json").exists()
    used = {r["audio_filepath"] for n in ("train", "dev", "eval_ami") for r in M.read_jsonl(box / f"{n}.jsonl")}
    assert used == {p.relative_to(box).as_posix() for p in (box / "audio").rglob("*.flac")}
    assert M.decode(box / a[0]["audio_filepath"])[1] == 16000


def test_final_pack_refuses_before_deleting_when_audio_is_missing(tmp_path):
    root, staging = tmp_path / "work", tmp_path / "staging"
    rows = _source(root, "srcA", 3)
    curate.stage(root, "srcA", staging, ["srcA_*.jsonl"])
    M.write_jsonl(root / "train.jsonl", rows + [M.row("audio/elsewhere/x.flac", "x", 1.0, "z:1", "srcA", "other_l2")])
    with pytest.raises(FileNotFoundError, match="in no staging shard"):
        curate.final_pack(root, staging, tmp_path / "out")
    assert curate.is_staged(staging, "srcA")  # nothing deleted


def test_stage_fails_on_missing_audio_and_leaves_no_done_marker(tmp_path):
    root, staging = tmp_path / "work", tmp_path / "staging"
    rows = _source(root, "srcA", 2)
    (root / rows[0]["audio_filepath"]).unlink()
    with pytest.raises(FileNotFoundError):
        curate.stage(root, "srcA", staging, ["srcA_*.jsonl"])
    assert not curate.is_staged(staging, "srcA")


def _cv_tarball(path, n=6):
    def add(tf, name, data):
        info = tarfile.TarInfo(name)
        info.size = len(data)
        tf.addfile(info, io.BytesIO(data))

    with tarfile.open(path, "w:gz") as tf:
        for i in range(n):  # clips first, as in a real release: pass 1 has to read past them
            add(tf, f"cv-corpus-27.0/en/clips/c{i}.mp3", f"audio {i}".encode())
        add(tf, "cv-corpus-27.0/en/validated.tsv", b"client_id\tpath\tsentence\taccents\n")
        add(tf, "cv-corpus-27.0/en/clip_durations.tsv", b"clip\tduration[ms]\nc0.mp3\t4100\n")
        add(tf, "cv-corpus-27.0/fr/validated.tsv", b"nope")


def test_cv_fetch_streams_only_what_is_needed(tmp_path):
    tarball, cv = tmp_path / "cv.tar.gz", tmp_path / "cv"
    _cv_tarball(tarball)
    assert curate.cv_fetch_tsv(str(tarball), cv) == "cv-corpus-27.0/en"
    assert (cv / "validated.tsv").read_bytes().startswith(b"client_id") and (cv / "clip_durations.tsv").exists()
    assert curate.cv_fetch_clips(str(tarball), cv, {"c1.mp3", "c4.mp3", "missing.mp3"}) == 2
    assert sorted(p.name for p in (cv / "clips").iterdir()) == ["c1.mp3", "c4.mp3"]
    assert curate.cv_fetch_clips(str(tarball), cv, {"c1.mp3", "c4.mp3"}) == 0  # resumable

    from yappy.trainset.sources import read_cv

    assert read_cv(cv)[1] == {"c0.mp3": 4.1}


class _Voices:
    from yappy.trainset.command_clips import KOKORO_VOICES as voices
    variants = (1.0,)

    def __init__(self, *a):
        pass

    def check(self):
        pass

    def random_variant(self, rng):
        return 1.0

    def __call__(self, spoken, voice, speed, rng):
        return (0.2 * np.sin(np.arange(int(16000 * 0.8)) / 9)).astype(np.float32)


def _fake_builder(source, group, n_spk, per, sec, splits=("train",)):
    from yappy.trainset.sources import _save

    def build(root, *a, **k):
        out = {"train": [], "dev": [], "eval": []}
        for split in splits:
            for s in range(n_spk):
                for i in range(per):
                    rel = f"audio/{source}/{split}{s}_{i}.flac"
                    _flac(root, rel, sec)
                    out[split].append(M.row(rel, f"{source} {split} speaker {s} said line {i} today", sec,
                                            f"{source}:{split}{s}", source, group,
                                            **({"accent": "european"} if group == "other_l2" else {})))
        return _save(root, source, out)
    return build


def test_colab_pipeline_resumes_and_leaves_only_the_curated_set(tmp_path, monkeypatch):
    import json

    from yappy.trainset import command_clips as commands, sources

    monkeypatch.setattr(commands, "KokoroVoices", _Voices)
    monkeypatch.setattr(curate, "_repunct", lambda root, manifests: None)
    monkeypatch.setattr(sources, "build_voxpopuli_full", _fake_builder("voxpopuli_en", "other_l2", 6, 4, 6.0))
    monkeypatch.setattr(sources, "build_librispeech_pc",
                        _fake_builder("librispeech_pc", "native", 4, 6, 8.0, ("train", "dev")))
    monkeypatch.setattr(sources, "build_ami", _fake_builder("ami", "conversational", 4, 4, 3.0, ("train", "dev", "eval")))
    cfg = curate.DEFAULT_CONFIG | {"root": str(tmp_path / "local"), "staging": str(tmp_path / "store/staging"),
                                   "curated": str(tmp_path / "store/curated"), "n_tts": 120, "workers": 1,
                                   "n_splice": {"voxpopuli_en": 5}, "device": "cpu",
                                   "allow_missing": ["voxpopuli", "commonvoice"]}
    for step in ("commands", "voxpopuli_en", "librispeech", "ami"):
        curate.run_step(step, cfg)
    staged = sorted(p.name for p in (tmp_path / "store/staging").iterdir())
    assert staged == ["ami", "commands", "librispeech_pc", "voxpopuli_en"]
    assert (tmp_path / "store/staging/voxpopuli_en/commands_kokoro_splice_vp.jsonl").exists()  # splices travel with their source

    # The session dies: local disk is gone. Staged steps skip themselves; mix runs from staged manifests.
    import shutil

    shutil.rmtree(tmp_path / "local")
    curate.run_step("voxpopuli_en", cfg)
    assert not (tmp_path / "local/audio/voxpopuli_en").exists()  # skipped, not rebuilt
    with pytest.raises(SystemExit, match="run the mix step first"):
        curate.run_step("final", cfg)
    with pytest.raises(SystemExit, match="commonvoice not staged"):
        curate.run_step("final", cfg | {"allow_missing": ["voxpopuli"]})
    curate.run_step("mix", cfg)

    # The pack is cut off after one source (its staging folder already deleted), and the session dies
    # again. A fresh session resumes from the PACKED_ markers and the mix the pack uploaded first.
    real_put_dir, calls = curate.LocalStore.put_dir, []

    def flaky_put_dir(self, local, rel, exclude=()):
        calls.append(rel)
        if len(calls) == 2:
            raise OSError("connection lost")
        real_put_dir(self, local, rel, exclude)

    monkeypatch.setattr(curate.LocalStore, "put_dir", flaky_put_dir)
    with pytest.raises(OSError):
        curate.run_step("final", cfg)
    monkeypatch.setattr(curate.LocalStore, "put_dir", real_put_dir)
    assert list((tmp_path / "store/curated").glob("PACKED_*.json"))
    shutil.rmtree(tmp_path / "local")
    curate.run_step("final", cfg)
    curate.run_step("final", cfg)  # already complete: a no-op, not an error

    store = tmp_path / "store"
    assert not any((store / "staging").iterdir())
    assert not list((store / "curated").glob("PACKED_*.json")) and not (store / "curated/MIX_OK").exists()
    cur = store / "curated"
    assert (cur / "mix_report.json").exists() and (cur / "INDEX.json").exists()
    rep = json.loads((cur / "mix_report.json").read_text())
    assert rep["commercial_only"] and not any(rep["leaks"].values())
    assert rep["groups"]["other_l2"]["target_h"] == "all"
    box = tmp_path / "box"
    curate.unpack(cur, box)
    packed = {p.relative_to(box).as_posix() for p in (box / "audio").rglob("*.flac")}
    used = {r["audio_filepath"] for m in box.glob("*.jsonl") for r in M.read_jsonl(m)}
    assert packed == used and any("/splice_vp_" in p for p in packed)


def test_kokoro_steps_run_under_the_tts_interpreter_when_there_is_one(tmp_path, monkeypatch):
    import subprocess
    import sys

    from yappy.trainset import __main__ as cli

    calls = []
    monkeypatch.setattr(subprocess, "run", lambda cmd, **kw: calls.append((cmd, kw)))
    monkeypatch.setattr(curate, "stage", lambda *a, **k: None)
    cfg = curate.DEFAULT_CONFIG | {"root": str(tmp_path / "r"), "staging": str(tmp_path / "s"),
                                   "tts_python": sys.executable, "n_tts": 7, "device": "cuda"}
    curate.run_step("commands", cfg)
    cmd, kw = calls[0]
    assert cmd[:4] == [sys.executable, "-m", "yappy.trainset", "commands"] and kw["check"]
    assert cmd[cmd.index("--n-tts") + 1] == "7" and cmd[cmd.index("--engine") + 1] == "kokoro"
    # ...and it is a command line the CLI accepts.
    monkeypatch.setattr(sys, "argv", ["yappy.trainset", *cmd[3:]])
    monkeypatch.setattr("yappy.trainset.command_clips.build", lambda *a, **k: calls.append(("build", a, k)))
    cli.main()
    assert calls[-1][0] == "build" and calls[-1][2]["engine"] == "kokoro"


def test_mdc_link_comes_from_the_api_key_and_errors_say_what_to_do(monkeypatch):
    import json
    import urllib.error

    seen = {}

    class Resp(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *a):
            pass

    def ok(req, timeout):
        seen.update(url=req.full_url, auth=req.get_header("Authorization"), method=req.get_method())
        return Resp(json.dumps({"downloadUrl": "https://signed.example/cv.tar.gz?sig=1"}).encode())

    monkeypatch.setattr(curate.urllib.request, "urlopen", ok)
    monkeypatch.setenv("MDC_API_KEY", "k123")
    cfg = curate.DEFAULT_CONFIG
    assert curate._cv_src(cfg) == "https://signed.example/cv.tar.gz?sig=1"
    assert seen == {"url": f"{curate.MDC_API}/datasets/{cfg['mdc_dataset']}/download", "auth": "Bearer k123",
                    "method": "POST"}
    assert curate._cv_src(cfg | {"cv_source": "/data/cv.tar.gz"}) == "/data/cv.tar.gz"  # a path wins

    def refused(req, timeout):
        raise urllib.error.HTTPError(req.full_url, 403, "Forbidden", {}, None)

    monkeypatch.setattr(curate.urllib.request, "urlopen", refused)
    with pytest.raises(SystemExit, match="accept the dataset's terms"):
        curate._cv_src(cfg)
    monkeypatch.delenv("MDC_API_KEY")
    with pytest.raises(SystemExit, match="MDC_API_KEY"):
        curate._cv_src(cfg)


@pytest.mark.skipif(not __import__("shutil").which("rclone"), reason="rclone not installed")
def test_rclone_store_round_trip_and_resumable_final_pack(tmp_path):
    """Staging and curated behind rclone (here a
    local folder as the remote, which exercises the same rclone commands)."""
    root, box = tmp_path / "work", tmp_path / "box"
    staging, out = f"rclone:{tmp_path}/remote/staging", f"rclone:{tmp_path}/remote/curated"
    a, b = _source(root, "srcA", 6), _source(root, "srcB", 5)
    curate.stage(root, "srcA", staging, ["srcA_*.jsonl"])
    curate.stage(root, "srcB", staging, ["srcB_*.jsonl"])
    st = curate.as_store(staging)
    assert isinstance(st, curate.RcloneStore) and curate.is_staged(staging, "srcA")
    assert not curate.is_staged(staging, "nope") and st.ls("", "*", dirs=True) == ["srcA", "srcB"]
    assert not (root / ".stage").exists() or not any((root / ".stage").iterdir())

    (root / "srcA_train.jsonl").unlink()
    assert sorted(curate.restore_manifests(staging, root)) == ["srcA_train.jsonl", "srcB_train.jsonl"]
    M.write_jsonl(root / "train.jsonl", a[:4] + b[:2])
    M.write_jsonl(root / "dev.jsonl", [b[3]])

    # A pack cut off after the first source: srcA is packed and gone, srcB still staged.
    real_remove = curate.RcloneStore.remove
    calls = []

    def flaky_remove(self, rel):
        calls.append(rel)
        real_remove(self, rel)
        if rel == "srcA":
            raise KeyboardInterrupt("session lost")

    curate.RcloneStore.remove = flaky_remove
    try:
        with pytest.raises(KeyboardInterrupt):
            curate.final_pack(root, staging, out, shard_bytes=40_000)
    finally:
        curate.RcloneStore.remove = real_remove
    assert not curate.is_staged(staging, "srcA") and curate.is_staged(staging, "srcB")
    index = curate.final_pack(root, staging, out, shard_bytes=40_000)  # resumes from the PACKED marker
    assert index["files"] == 7
    dst = curate.as_store(out)
    assert not dst.ls("", "PACKED_*.json") and st.ls("", "*", dirs=True) == []

    local = tmp_path / "downloaded"
    for f in dst.ls():
        dst.get(f, local / f)
    curate.unpack(local, box)
    used = {r["audio_filepath"] for n in ("train", "dev") for r in M.read_jsonl(box / f"{n}.jsonl")}
    assert used == {p.relative_to(box).as_posix() for p in (box / "audio").rglob("*.flac")}


def test_parallel_run_spawns_each_step_and_reports_failures(tmp_path):
    import json
    import subprocess
    import sys

    staging = tmp_path / "staging"
    for name in ("librispeech_pc", "ami"):  # already staged: each child process skips itself
        (staging / name).mkdir(parents=True)
        (staging / name / "DONE.json").write_text("{}")
        (staging / name / "files.txt").write_text("")
    cfg = tmp_path / "cfg.json"
    cfg.write_text(json.dumps({"root": str(tmp_path / "root"), "staging": str(staging), "n_splice": {}}))
    cmd = [sys.executable, "-m", "yappy.trainset.curate", "run", "--parallel", "--config", str(cfg)]
    ok = subprocess.run([*cmd, "librispeech", "ami"], capture_output=True, text=True)
    assert ok.returncode == 0, ok.stdout + ok.stderr
    assert "[librispeech] == librispeech: already staged, skipped" in ok.stdout
    assert "[ami] == ami: already staged, skipped" in ok.stdout and "== all done" in ok.stdout
    bad = subprocess.run([*cmd, "ami", "commonvoice"], capture_output=True, text=True,
                         env={k: v for k, v in __import__("os").environ.items() if k != "MDC_API_KEY"})
    assert bad.returncode != 0 and "failed: commonvoice" in bad.stdout + bad.stderr
    assert "[ami] == ami: already staged, skipped" in bad.stdout  # the others still ran
    late = subprocess.run([*cmd, "ami", "mix"], capture_output=True, text=True)
    assert late.returncode != 0 and "must run after the sources" in late.stdout + late.stderr
