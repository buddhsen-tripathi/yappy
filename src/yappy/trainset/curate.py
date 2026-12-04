"""Curate the training data somewhere cheap (a Colab CPU/T4 session), train somewhere expensive.

The curation box builds one source at a time on local disk, then moves it into *staging*: ~1 GB
tar shards plus its manifests in object storage (a Cloudflare R2 bucket through rclone) or a local
folder, so local disk never has to hold everything and a lost session resumes from what is staged.
After ``mix`` and ``check-report``, ``final_pack`` copies only the audio the written manifests use
(train / dev / eval) into *curated* shards and deletes each staging folder once it has been read.
What is left is the curated set: shards, the manifests and ``mix_report.json``. The GPU box
downloads that folder and runs ``unpack``.

Common Voice comes as one ~90 GB tarball that the curation box can't store; ``cv_fetch`` streams it
twice instead: once for ``validated.tsv`` (+ ``clip_durations.tsv``), once to extract only the
clips ``sources.cv_pick`` chose.

    python -m yappy.trainset.curate unpack --curated /data/curated --root data/trainset   # on the GPU box
"""

from __future__ import annotations

import argparse
import json
import shutil
import tarfile
import time
import urllib.request
from pathlib import Path

from yappy.trainset import manifest as M

SHARD_BYTES = 1 << 30
FINAL_MANIFESTS = ("train.jsonl", "dev.jsonl", "dev_*.jsonl", "eval_*.jsonl")


class ShardWriter:
    """Uncompressed tar shards (FLAC is already compressed) of about ``shard_bytes`` each."""

    def __init__(self, out: Path, prefix: str = "audio", shard_bytes: int = SHARD_BYTES, start: int | None = None):
        self.out, self.prefix, self.shard_bytes = Path(out), prefix, shard_bytes
        self.out.mkdir(parents=True, exist_ok=True)
        # Numbering continues after existing shards (here, or ``start`` of them already uploaded).
        self.n = len(list(self.out.glob(f"{prefix}-*.tar"))) if start is None else start
        self.tar: tarfile.TarFile | None = None
        self.size = 0
        self.files = 0

    def add(self, name: str, fileobj, size: int) -> None:
        if self.tar is None or self.size >= self.shard_bytes:
            self._roll()
        info = tarfile.TarInfo(name)
        info.size, info.mtime = size, int(time.time())
        self.tar.addfile(info, fileobj)
        self.size += size
        self.files += 1

    def _roll(self) -> None:
        self.close()
        self.tar = tarfile.open(self.out / f"{self.prefix}-{self.n:04d}.tar", "w")
        self.n, self.size = self.n + 1, 0

    def close(self) -> None:
        if self.tar is not None:
            self.tar.close()
            self.tar = None


def _audio_of(manifests: list[Path]) -> list[str]:
    return sorted({r["audio_filepath"] for m in manifests for r in M.read_jsonl(m)})


def _manifests(root: Path, patterns) -> list[Path]:
    return sorted({p for pat in patterns for p in Path(root).glob(pat)})


# ----------------------------------------------------------------------------
# Where staging and the curated set live: a folder, or an rclone remote
# ----------------------------------------------------------------------------


class LocalStore:
    """A folder on local disk."""

    def __init__(self, base):
        self.base = Path(base)

    def _p(self, rel: str) -> Path:
        return self.base / rel if rel else self.base

    def exists(self, rel: str) -> bool:
        return self._p(rel).exists()

    def ls(self, rel: str = "", pattern: str = "*", dirs: bool = False) -> list[str]:
        d = self._p(rel)
        return sorted(p.name for p in d.glob(pattern) if p.is_dir() == dirs) if d.is_dir() else []

    def read_text(self, rel: str) -> str:
        return self._p(rel).read_text()

    def open(self, rel: str):
        return self._p(rel).open("rb")

    def get(self, rel: str, dest: Path) -> None:
        Path(dest).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(self._p(rel), dest)

    def put(self, local: Path, rel: str, move: bool = True) -> None:
        dst = self._p(rel)
        dst.parent.mkdir(parents=True, exist_ok=True)
        (shutil.move if move else shutil.copy2)(str(local), str(dst))

    def remove(self, rel: str) -> None:
        shutil.rmtree(self._p(rel), ignore_errors=True)

    def delete(self, rel: str) -> None:
        self._p(rel).unlink(missing_ok=True)

    def put_dir(self, local: Path, rel: str, exclude: tuple[str, ...] = ()) -> None:
        for f in sorted(Path(local).iterdir()):
            if f.is_file() and f.name not in exclude:
                self.put(f, f"{rel}/{f.name}" if rel else f.name)


class RcloneStore:
    """An rclone remote, e.g. a Cloudflare R2 bucket (``r2:yappy-data/yappy/staging``). Every upload
    blocks until rclone has finished it."""

    # A 1 GB shard can take minutes to confirm: wait well past rclone's 5-minute idle timeout (or it
    # re-sends the shard), and retry visibly.
    FLAGS = ["--timeout", "30m", "--retries", "5", "--low-level-retries", "5"]
    # Uploads: 64 MB multipart chunks, several files at once, a progress line every 30 s, and one line
    # per finished file or error in the notebook.
    UPLOAD = ["--s3-chunk-size", "64M", "--s3-upload-concurrency", "4",
              "--transfers", "4", "--stats", "30s", "--stats-one-line", "--stats-log-level", "NOTICE",
              "--log-level", "INFO"]

    def __init__(self, base: str):
        self.base = base.rstrip("/")

    def _p(self, rel: str) -> str:
        return f"{self.base}/{rel}" if rel else self.base

    def _rc(self, *args: str, check: bool = True, capture: bool = True):
        import subprocess

        return subprocess.run(["rclone", *args, *self.FLAGS], check=check, capture_output=capture, text=True)

    def exists(self, rel: str) -> bool:  # a file, or a non-empty folder (S3 / R2 has no empty folders, and
        r = self._rc("lsf", "--max-depth", "1", self._p(rel), check=False)  # lists a missing path as empty)
        return r.returncode == 0 and bool(r.stdout.strip())

    def ls(self, rel: str = "", pattern: str = "*", dirs: bool = False) -> list[str]:
        r = self._rc("lsf", "--dirs-only" if dirs else "--files-only", "--include", pattern + ("/" if dirs else ""),
                     self._p(rel), check=False)
        return sorted(x.rstrip("/") for x in r.stdout.split("\n") if x.strip()) if r.returncode == 0 else []

    def read_text(self, rel: str) -> str:
        return self._rc("cat", self._p(rel)).stdout

    def open(self, rel: str):
        return _RcloneReader(self._p(rel), self.FLAGS)

    def get(self, rel: str, dest: Path) -> None:
        Path(dest).parent.mkdir(parents=True, exist_ok=True)
        self._rc("copyto", self._p(rel), str(dest))

    def put(self, local: Path, rel: str, move: bool = True) -> None:
        self._rc("moveto" if move else "copyto", str(local), self._p(rel), *self.UPLOAD, capture=False)

    def put_dir(self, local: Path, rel: str, exclude: tuple[str, ...] = ()) -> None:
        """Move a folder's files up in parallel (blocks until done); ``exclude`` stays local."""
        self._rc("move", str(local), self._p(rel), *self.UPLOAD,
                 *[a for x in exclude for a in ("--exclude", x)], capture=False)

    def remove(self, rel: str) -> None:  # a folder and everything in it
        self._rc("purge", self._p(rel), check=False)

    def delete(self, rel: str) -> None:  # one file
        self._rc("deletefile", self._p(rel), check=False)



class _RcloneReader:
    """``rclone cat`` as a readable stream; reads to the end on a clean exit so rclone's exit code counts."""

    def __init__(self, path: str, flags: list[str]):
        import subprocess

        self.path = path
        self.p = subprocess.Popen(["rclone", "cat", path, *flags], stdout=subprocess.PIPE)

    def read(self, size: int = -1) -> bytes:
        return self.p.stdout.read(size)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, *a):
        if exc_type is None:
            while self.p.stdout.read(1 << 20):
                pass
        else:
            self.p.kill()
        self.p.stdout.close()
        rc = self.p.wait()
        if exc_type is None and rc:
            raise OSError(f"rclone cat {self.path} failed (exit {rc})")


def as_store(spec) -> LocalStore | RcloneStore:
    """``rclone:<remote>:<path>`` -> RcloneStore; anything else is a folder."""
    if isinstance(spec, LocalStore | RcloneStore):
        return spec
    s = str(spec)
    return RcloneStore(s[len("rclone:"):]) if s.startswith("rclone:") else LocalStore(s)


def is_staged(staging, name: str) -> bool:
    return as_store(staging).exists(f"{name}/DONE.json")


def _staged_names(staging) -> list[str]:
    st = as_store(staging)
    return [d for d in st.ls("", "*", dirs=True) if not d.startswith("_") and is_staged(st, d)]


def stage(root: Path, name: str, staging, patterns: list[str], delete: bool = True) -> dict:
    """Pack the audio the matching manifests use, with the manifests, into ``<staging>/<name>/``.

    Built on local disk first, then uploaded file by file with ``DONE.json`` last, so a stage that
    was cut off part-way is redone. ``delete`` removes the local audio afterwards.
    """
    root, st = Path(root), as_store(staging)
    manifests = _manifests(root, patterns)
    if not manifests:
        raise FileNotFoundError(f"no manifests match {patterns} in {root}")
    tmp = root / ".stage" / name
    shutil.rmtree(tmp, ignore_errors=True)
    writer, nbytes, missing, files = ShardWriter(tmp), 0, [], []
    for rel in _audio_of(manifests):
        p = root / rel
        if not p.exists():
            missing.append(rel)
            continue
        with p.open("rb") as fh:
            writer.add(rel, fh, p.stat().st_size)
        nbytes += p.stat().st_size
        files.append(rel)
    writer.close()
    if missing:
        shutil.rmtree(tmp, ignore_errors=True)
        raise FileNotFoundError(f"{name}: {len(missing)} audio files missing, e.g. {missing[:3]}")
    for m in manifests:
        shutil.copy2(m, tmp / m.name)
    (tmp / "files.txt").write_text("\n".join(files) + "\n")
    done = {"files": writer.files, "bytes": nbytes, "manifests": [m.name for m in manifests],
            "hours": round(sum(M.hours(M.read_jsonl(m)) for m in manifests), 2)}
    (tmp / "DONE.json").write_text(json.dumps(done, indent=1))
    if st.exists(name):
        st.remove(name)  # a stage that never got its DONE.json
    t0 = time.time()
    st.put_dir(tmp, name, exclude=("DONE.json",))
    st.put(tmp / "DONE.json", f"{name}/DONE.json")
    upload_s = time.time() - t0
    shutil.rmtree(tmp, ignore_errors=True)
    if delete:
        for rel in files:
            (root / rel).unlink(missing_ok=True)
    print(f"  staged {name}: {writer.files} files, {nbytes / 2**30:.1f} GB, {done['hours']} h in manifests; "
          f"upload {upload_s / 60:.1f} min ({nbytes / 2**20 / max(upload_s, 1e-3):.0f} MB/s)", flush=True)
    return done


def restore_manifests(staging, root: Path) -> list[str]:
    """Copy every staged manifest back into ``root`` (a fresh session after a disconnect)."""
    st, root = as_store(staging), Path(root)
    root.mkdir(parents=True, exist_ok=True)
    out = []
    for d in _staged_names(st):
        for m in st.ls(d, "*.jsonl"):
            st.get(f"{d}/{m}", root / m)
            out.append(m)
    return out


def final_pack(root: Path, staging, out, delete_staging: bool = True, shard_bytes: int = SHARD_BYTES) -> dict:
    """Copy only the audio the mix's manifests use from staging into ``out``, plus the manifests.

    Source by source: its shards are streamed, the wanted files repacked locally and uploaded, a
    ``PACKED_<source>.json`` marker written, then (``delete_staging``) its staging folder deleted, so
    storage never holds much more than the curated set and a cut-off pack resumes where it stopped.
    Fails before deleting anything if a manifest's audio is in no staging shard.
    """
    root, st, dst = Path(root), as_store(staging), as_store(out)
    manifests = _manifests(root, FINAL_MANIFESTS)
    if not (root / "train.jsonl").exists():
        raise FileNotFoundError(f"no train.jsonl in {root}: run mix first")
    wanted = set(_audio_of(manifests))
    dirs = _staged_names(st)
    packed = {m: json.loads(dst.read_text(m)) for m in dst.ls("", "PACKED_*.json")}
    written = {f for v in packed.values() for f in v["files"]}
    staged = {f for d in dirs for f in st.read_text(f"{d}/files.txt").split()}
    missing = wanted - staged - written
    if missing:
        raise FileNotFoundError(f"{len(missing)} audio files are in no staging shard, e.g. {sorted(missing)[:3]}")
    # The mix goes up before any staging folder is deleted, so a fresh session can resume the pack.
    for f in [*manifests, root / "mix_report.json", root / "MIX_OK"]:
        if f.exists():
            dst.put(f, f.name, move=False)
    tmp = root / ".curated"
    shutil.rmtree(tmp, ignore_errors=True)
    writer = ShardWriter(tmp, shard_bytes=shard_bytes, start=len(dst.ls("", "audio-*.tar")))
    for d in dirs:
        if f"PACKED_{d}.json" not in packed:
            here, nbytes = [], 0
            for t in st.ls(d, "audio-*.tar"):
                with st.open(f"{d}/{t}") as fh, tarfile.open(fileobj=fh, mode="r|") as tf:
                    for m in tf:
                        if m.name in wanted and m.name not in written and m.isfile():
                            writer.add(m.name, tf.extractfile(m), m.size)
                            written.add(m.name)
                            here.append(m.name)
                            nbytes += m.size
            writer.close()
            dst.put_dir(tmp, "", exclude=("INDEX.json",))
            marker = tmp / f"PACKED_{d}.json"
            marker.write_text(json.dumps({"files": here, "bytes": nbytes}))
            dst.put(marker, marker.name)
            packed[marker.name] = {"files": here, "bytes": nbytes}
        if delete_staging:
            st.remove(d)
        print(f"  packed {d}: {len(written & wanted)} / {len(wanted)} files so far", flush=True)
    index = {"files": len(written & wanted), "shards": dst.ls("", "audio-*.tar"),
             "manifests": sorted(m.name for m in manifests),
             "train_hours": round(M.hours(M.read_jsonl(root / "train.jsonl")), 1),
             "gb": round(sum(v["bytes"] for v in packed.values()) / 2**30, 1)}
    (tmp / "INDEX.json").write_text(json.dumps(index, indent=1))
    dst.put(tmp / "INDEX.json", "INDEX.json")
    for m in [*packed, "MIX_OK"]:  # done: the curated set is complete, the resume markers go
        dst.delete(m)
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"  curated: {index['files']} files in {len(index['shards'])} shards, {index['gb']} GB, "
          f"{index['train_hours']} h in train.jsonl (repeats included)", flush=True)
    return index


def unpack(curated: Path, root: Path) -> dict:
    """On the GPU box: extract the curated shards into ``root`` and check every manifest's audio is there."""
    curated, root = Path(curated), Path(root)
    root.mkdir(parents=True, exist_ok=True)
    for t in sorted(curated.glob("audio-*.tar")):
        with tarfile.open(t, "r|") as tf:
            tf.extractall(root, filter="data")
        print(f"  unpacked {t.name}", flush=True)
    for f in [*curated.glob("*.jsonl"), curated / "mix_report.json"]:
        if f.exists():
            shutil.copy2(f, root / f.name)
    manifests = _manifests(root, FINAL_MANIFESTS)
    missing = [rel for rel in _audio_of(manifests) if not (root / rel).exists()]
    if missing:
        raise FileNotFoundError(f"{len(missing)} audio files missing after unpack, e.g. {missing[:3]}")
    print(f"  ok: {len(manifests)} manifests, every audio file present", flush=True)
    return {"manifests": [m.name for m in manifests]}


# ----------------------------------------------------------------------------
# Common Voice: stream the tarball, keep only what is needed
# ----------------------------------------------------------------------------


class _Counting:
    def __init__(self, fh, label: str, every: int = 5 << 30):
        self.fh, self.label, self.every, self.n, self.next = fh, label, every, 0, every

    def read(self, size=-1):
        b = self.fh.read(size)
        self.n += len(b)
        if self.n >= self.next:
            print(f"  {self.label}: {self.n / 2**30:.0f} GB read", flush=True)
            self.next += self.every
        return b


def _open(src: str):
    if src.startswith(("http://", "https://")):
        req = urllib.request.Request(src, headers={"User-Agent": "yappy-curate"})
        return urllib.request.urlopen(req, timeout=120)
    return open(src, "rb")


def cv_fetch_tsv(src: str, cv_dir: Path) -> str:
    """Pass 1: extract ``en/validated.tsv`` (+ ``clip_durations.tsv``) from the tarball. Returns the
    archive's ``.../en`` prefix (saved to ``prefix.txt``)."""
    cv_dir = Path(cv_dir)
    cv_dir.mkdir(parents=True, exist_ok=True)
    if (cv_dir / "validated.tsv").exists() and (cv_dir / "prefix.txt").exists():
        return (cv_dir / "prefix.txt").read_text().strip()
    want, prefix = {"validated.tsv", "clip_durations.tsv"}, None
    with _open(src) as fh, tarfile.open(fileobj=_Counting(fh, "cv pass 1"), mode="r|*") as tf:
        for m in tf:
            name = Path(m.name)
            if m.isfile() and name.parent.name == "en" and name.name in want:
                with tf.extractfile(m) as f, (cv_dir / name.name).open("wb") as o:
                    shutil.copyfileobj(f, o)
                prefix = str(name.parent)
                want.discard(name.name)
                print(f"  cv: {name.name} found", flush=True)
                if not want:
                    break
    if prefix is None:
        raise FileNotFoundError("no en/validated.tsv in the Common Voice archive")
    (cv_dir / "prefix.txt").write_text(prefix)
    return prefix


def cv_fetch_clips(src: str, cv_dir: Path, clips: set[str]) -> int:
    """Pass 2: extract only ``clips`` (file names) into ``<cv_dir>/clips/``. Already present ones are
    skipped; the stream stops as soon as every clip is on disk."""
    cv_dir = Path(cv_dir)
    out = cv_dir / "clips"
    out.mkdir(parents=True, exist_ok=True)
    todo = {c for c in clips if not (out / c).exists()}
    print(f"  cv pass 2: {len(clips) - len(todo)} of {len(clips)} clips already here", flush=True)
    if not todo:
        return 0
    prefix = (cv_dir / "prefix.txt").read_text().strip()
    got = 0
    with _open(src) as fh, tarfile.open(fileobj=_Counting(fh, "cv pass 2"), mode="r|*") as tf:
        for m in tf:
            name = Path(m.name)
            if m.isfile() and name.parent == Path(prefix) / "clips" and name.name in todo:
                part = out / f"{name.name}.part"  # renamed only when complete: a cut-off copy is redone
                with tf.extractfile(m) as f, part.open("wb") as o:
                    shutil.copyfileobj(f, o)
                part.replace(out / name.name)
                todo.discard(name.name)
                got += 1
                if not todo:
                    break
    print(f"  cv pass 2: {got} clips extracted, {len(todo)} not in the archive", flush=True)
    return got


# ----------------------------------------------------------------------------
# The curation pipeline: one resumable step per source
# ----------------------------------------------------------------------------

DEFAULT_CONFIG = {
    "root": "data/trainset",             # local working disk
    "staging": "data/staging",           # a folder, or rclone:<remote>:<path> (e.g. an R2 bucket)
    "curated": "data/curated",
    "cv_source": "",                     # a Common Voice tarball URL or path; "" = fetch via the MDC API
    "mdc_dataset": "cmu5jplf300nwmh07iqvk9leo",  # Mozilla Data Collective: CV Scripted Speech 27.0 - English
    "cv_dir": "data/cv",
    "cv_budgets": {"nigerian": None, "spanish": None, "arabic": None, "eastern_european": None,
                   "other_l2:south_asian": 200, "other_l2:african": None, "other_l2:east_asian": None,
                   "other_l2:european": 60, "native": 100},
    "voxpopuli_en_hours": 40,                    # the base model has seen VoxPopuli: replay only (the mix keeps 30)
    "ami_hours": 0,                      # 0 = all of AMI's train meetings (~80 h)
    "librispeech_subsets": ["train-clean-100"],
    "n_tts": 15000,
    "n_splice": {"commonvoice": 6000, "voxpopuli_en": 4000, "voxpopuli": 1000},
    "balanced": 40,
    "commands_frac": None,               # None = mix.COMMANDS_FRAC
    "device": "cuda",
    "workers": 8,
    "allow_missing": [],                 # sources final may pack without (e.g. ["commonvoice"]); normally none
    "extras": ["nigerian_english", "speechocean", "svarah", "nptel", "earnings22", "myanmar_english",
               "mexico_learners", "indolearner", "bahana"],  # yappy.trainset.extras; each optional
    "permitted": [],                     # extras whose terms need the owner's permission (extras.Extra.permission)
    # Training hours per source, for data the base model has already seen (it is replay, not new signal).
    "source_hours": {"voxpopuli_en": 30, "ami": 15},
    "tts_python": "",                    # Kokoro's interpreter; "" = <repo>/.venv-tts if setup made one
}
REPO = Path(__file__).resolve().parents[3]
STEPS = ("commands", "librispeech", "ami", "voxpopuli", "voxpopuli_en", "commonvoice", "extras", "mix", "final")
SPLICED = ("voxpopuli", "voxpopuli_en", "commonvoice")  # sources whose clips carry trailing-command splices
SOURCES = ("commands", "librispeech_pc", "ami", "voxpopuli", "voxpopuli_en", "commonvoice")  # staged by the steps


class _GpuLock:
    """One GPU job at a time across parallel steps (two NeMo models + Kokoro would not fit a T4)."""

    def __init__(self, root: Path):
        self.path = Path(root) / ".gpu.lock"

    def __enter__(self):
        import fcntl

        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.fh = self.path.open("w")
        fcntl.flock(self.fh, fcntl.LOCK_EX)
        return self

    def __exit__(self, *a):
        import fcntl

        fcntl.flock(self.fh, fcntl.LOCK_UN)
        self.fh.close()


def _repunct(root: Path, manifests: list[str]) -> None:
    import subprocess
    import sys

    here = [m for m in manifests if (root / m).exists()]
    if here:
        with _GpuLock(root):
            subprocess.run([sys.executable, "-m", "yappy.trainset.repunct", "--root", str(root), "--manifests", *here],
                           check=True)


def _tts_python(cfg: dict) -> str | None:
    """Kokoro supports Python <= 3.12; setup_gpu.sh puts it in its own .venv-tts on newer Pythons (Colab)."""
    p = cfg.get("tts_python") or str(REPO / ".venv-tts" / "bin" / "python")
    return p if Path(p).exists() else None


def _kokoro(root: Path, cfg: dict, cli: list[str], in_process) -> None:
    import subprocess

    py = _tts_python(cfg)
    with _GpuLock(root):
        if py:
            subprocess.run([py, "-m", "yappy.trainset", *cli, "--root", str(root), "--engine", "kokoro",
                            "--device", cfg["device"]], check=True, cwd=REPO)
        else:
            in_process()


def _bank(root: Path, cfg: dict) -> None:
    from yappy.trainset import command_clips as commands

    bank = root / "commands_kokoro_bank.jsonl"
    if not bank.exists() or any(not (root / r["audio_filepath"]).exists() for r in M.read_jsonl(bank)):
        _kokoro(root, cfg, ["commands-bank"],
                lambda: commands.render_bank(root, "kokoro", commands.KokoroVoices(cfg["device"])))


def _splice(root: Path, cfg: dict, source: str, tag: str) -> None:
    from yappy.trainset import command_clips as commands

    n = cfg["n_splice"].get(source, 0)
    src = root / f"{source}_train.jsonl"
    if n and src.exists():
        _bank(root, cfg)
        try:
            commands.splice(root, n, [src], workers=cfg["workers"], engine="kokoro", tag=tag)
        except ValueError as e:  # no commercial-clean accented rows in this source: nothing to splice
            print(f"  splice {source}: {e}", flush=True)


def run_step(step: str, cfg: dict) -> None:
    from yappy.trainset import sources

    root, staging = Path(cfg["root"]), as_store(cfg["staging"])
    root.mkdir(parents=True, exist_ok=True)
    restore_manifests(staging, root)
    name = {"librispeech": "librispeech_pc"}.get(step, step)
    if step not in ("mix", "final", "extras") and is_staged(staging, name):
        print(f"== {step}: already staged, skipped", flush=True)
        return
    print(f"== {step} ({time.strftime('%H:%M:%S')})", flush=True)
    if step == "commands":  # TTS clips are staged now; the bank stays local for splices (re-rendered if lost)
        from yappy.trainset import command_clips as commands

        _kokoro(root, cfg, ["commands", "--n-tts", str(cfg["n_tts"]), "--n-splice", "0"],
                lambda: commands.build(root, cfg["n_tts"], 0, engine="kokoro",
                                       synth=commands.KokoroVoices(cfg["device"])))
        stage(root, name, staging, ["commands_kokoro.jsonl"])
    elif step == "librispeech":
        sources.build_librispeech_pc(root, tuple(cfg["librispeech_subsets"]), "dev-clean")
        stage(root, name, staging, ["librispeech_pc_*.jsonl"])
    elif step == "ami":
        sources.build_ami(root, cfg["ami_hours"])
        _repunct(root, ["ami_train.jsonl", "ami_dev.jsonl"])
        stage(root, name, staging, ["ami_*.jsonl"])
    elif step == "voxpopuli":
        sources.build_voxpopuli(root)
        _repunct(root, ["voxpopuli_train.jsonl", "voxpopuli_dev.jsonl"])
        _splice(root, cfg, "voxpopuli", "vpa")
        stage(root, name, staging, ["voxpopuli_train.jsonl", "voxpopuli_dev.jsonl", "voxpopuli_eval.jsonl",
                                    "commands_kokoro_splice_vpa.jsonl"])
    elif step == "voxpopuli_en":
        sources.build_voxpopuli_full(root, cfg["voxpopuli_en_hours"], workers=cfg["workers"])
        _splice(root, cfg, "voxpopuli_en", "vp")
        stage(root, name, staging, ["voxpopuli_en_*.jsonl", "commands_kokoro_splice_vp.jsonl"])
    elif step == "commonvoice":
        _commonvoice(root, staging, cfg)
    elif step == "extras":
        _extras(root, staging, cfg)
    elif step == "mix":
        from yappy.trainset import mix

        rep = mix.build(root, {"other_l2": mix.ALL, "conversational": mix.ALL}, commercial_only=True,
                        balanced=cfg["balanced"] or None, commands_frac=mix.COMMANDS_FRAC if cfg["commands_frac"] is None else cfg["commands_frac"] or None,
                        source_hours=cfg.get("source_hours") or None)
        errors, warnings, summary = mix.check_report(rep)
        print(summary)
        for w in warnings:
            print(f"  warning: {w}")
        for e in errors:
            print(f"  ERROR: {e}")
        if errors:
            (root / "MIX_OK").unlink(missing_ok=True)
            raise SystemExit("mix report NOT OK: fix the errors above before the final pack")
        (root / "MIX_OK").write_text(json.dumps({"warnings": warnings}))
    elif step == "final":  # deletes staging: only after a mix that passed, with every source staged
        curated = as_store(cfg["curated"])
        packed = {m.removeprefix("PACKED_").removesuffix(".json") for m in curated.ls("", "PACKED_*.json")}
        if curated.exists("INDEX.json") and not packed:
            print("  final: the curated set is already complete (INDEX.json)", flush=True)
            return
        if packed and not (root / "MIX_OK").exists():  # a pack cut off in an earlier session: its mix
            for m in curated.ls("", "*.jsonl") + ["mix_report.json", "MIX_OK"]:
                if curated.exists(m):
                    curated.get(m, root / m)
        missing = [s for s in SOURCES
                   if not is_staged(staging, s) and s not in packed and s not in cfg["allow_missing"]]
        if missing:
            raise SystemExit(f"not packing: {', '.join(missing)} not staged (run those steps, or list them in "
                             f"allow_missing to pack without them)")
        if not (root / "MIX_OK").exists():
            raise SystemExit("not packing: run the mix step first (its report must pass)")
        final_pack(root, staging, curated)
        staging.remove("_cv")
    else:
        raise ValueError(f"unknown step {step}; steps: {', '.join(STEPS)}")


MDC_API = "https://mozilladatacollective.com/api"


def mdc_download_url(dataset_id: str, key: str) -> str:
    """A fresh pre-signed download link for a Mozilla Data Collective dataset (needs an API key; the
    dataset's terms must have been accepted once on its MDC page)."""
    import urllib.error

    req = urllib.request.Request(f"{MDC_API}/datasets/{dataset_id}/download", method="POST",
                                 headers={"Authorization": f"Bearer {key}", "User-Agent": "yappy-curate"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.load(r)["downloadUrl"]
    except urllib.error.HTTPError as e:
        hint = {401: "the API key is invalid, expired or revoked",
                403: f"accept the dataset's terms first: https://mozilladatacollective.com/datasets/{dataset_id}",
                404: f"no dataset {dataset_id}"}.get(e.code, e.reason)
        raise SystemExit(f"Mozilla Data Collective refused the download ({e.code}): {hint}") from None


def _cv_src(cfg: dict) -> str:
    import os

    if cfg["cv_source"]:
        return cfg["cv_source"]
    key = os.environ.get("MDC_API_KEY", "")
    if not key:
        raise SystemExit("no Common Voice source: set MDC_API_KEY (Colab Secrets) or cv_source")
    return mdc_download_url(cfg["mdc_dataset"], key)


def _retry(fn, what: str, tries: int = 3):
    """Re-run a Common Voice pass with a fresh link if the long stream drops."""
    for i in range(tries):
        try:
            return fn()
        except (OSError, EOFError, tarfile.ReadError) as e:
            if i == tries - 1:
                raise
            print(f"  {what} interrupted ({type(e).__name__}: {e}); retrying with a fresh link", flush=True)
            time.sleep(30)


def _extras(root: Path, staging, cfg: dict) -> None:
    """Each extra dataset on its own: built, repunctuated if needed, staged. One failing (a gated set
    whose terms aren't accepted, a link that is down) is reported and the rest still run."""
    from yappy.trainset import extras as X

    failed = []
    for name in cfg.get("extras", []):
        if is_staged(staging, name):
            print(f"  {name}: already staged, skipped", flush=True)
            continue
        if X.EXTRAS[name].permission and name not in cfg.get("permitted", []):
            print(f"  {name}: skipped, its terms need the owner's permission ({X.EXTRAS[name].permission}); "
                  f'add it to cfg["permitted"] once you have it', flush=True)
            continue
        try:
            X.build(root, name, cfg["workers"])
            if X.EXTRAS[name].needs_repunct:
                _repunct(root, [f"{name}_train.jsonl", f"{name}_dev.jsonl"])
            stage(root, name, staging, [f"{name}_*.jsonl"])
        except (Exception, SystemExit) as e:  # noqa: BLE001
            failed.append(name)
            print(f"  {name} FAILED: {type(e).__name__}: {str(e)[:300]}", flush=True)
    if failed:
        raise SystemExit(f"extras failed: {', '.join(failed)} (the rest are staged; re-run to retry these)")


def _commonvoice(root: Path, staging, cfg: dict) -> None:
    from yappy.trainset import sources

    cv_dir = Path(cfg["cv_dir"])
    cv_dir.mkdir(parents=True, exist_ok=True)
    for f in ("validated.tsv", "clip_durations.tsv", "prefix.txt"):  # pass 1 survives a disconnect
        if not (cv_dir / f).exists() and staging.exists(f"_cv/{f}"):
            staging.get(f"_cv/{f}", cv_dir / f)
    if not ((cv_dir / "validated.tsv").exists() and (cv_dir / "prefix.txt").exists()):
        _retry(lambda: cv_fetch_tsv(_cv_src(cfg), cv_dir), "cv pass 1")
    for f in ("validated.tsv", "clip_durations.tsv", "prefix.txt"):
        if (cv_dir / f).exists() and not staging.exists(f"_cv/{f}"):
            staging.put(cv_dir / f, f"_cv/{f}", move=False)
    rows, durations = sources.read_cv(cv_dir)
    picked = sources.cv_pick(rows, cv_dir, durations, cfg["cv_budgets"])
    clips = {Path(r["src"]).name for rs in picked.values() for r in rs}
    if any(not (cv_dir / "clips" / c).exists() for c in clips):
        _retry(lambda: cv_fetch_clips(_cv_src(cfg), cv_dir, clips), "cv pass 2")
    sources.build_commonvoice(root, cv_dir, cfg["workers"], budgets=cfg["cv_budgets"])
    shutil.rmtree(cv_dir / "clips", ignore_errors=True)  # mp3s are converted: free the disk
    _splice(root, cfg, "commonvoice", "cv")
    stage(root, "commonvoice", staging, ["commonvoice_*.jsonl", "commands_kokoro_splice_cv.jsonl"])


def run_parallel(steps: list[str], cfg: dict, config: Path) -> None:
    """Each step in its own process, output prefixed ``[step]``; fails after all have finished if any
    failed (the others' work is staged and kept). mix and final need everything, so they can't join."""
    import subprocess
    import sys
    import threading

    late = [s for s in steps if s in ("mix", "final")]
    if late:
        raise SystemExit(f"{', '.join(late)} must run after the sources, not in parallel with them")
    root, staging = Path(cfg["root"]), as_store(cfg["staging"])
    root.mkdir(parents=True, exist_ok=True)
    if any(s in SPLICED and not is_staged(staging, s) and cfg["n_splice"].get(s) for s in steps):
        restore_manifests(staging, root)
        _bank(root, cfg)  # once, before the splicing steps would race to render it
    procs = {s: subprocess.Popen([sys.executable, "-m", "yappy.trainset.curate", "run", "--config", str(config), s],
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd=REPO)
             for s in steps}

    def relay(step, p):
        for line in p.stdout:
            print(f"[{step}] {line}", end="", flush=True)

    threads = [threading.Thread(target=relay, args=(s, p)) for s, p in procs.items()]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    failed = [s for s, p in procs.items() if p.wait()]
    if failed:
        raise SystemExit(f"failed: {', '.join(failed)} (the rest is staged; re-run to retry just these)")
    print(f"== all done: {', '.join(steps)} ({time.strftime('%H:%M:%S')})", flush=True)


def main() -> None:
    ap = argparse.ArgumentParser(prog="python -m yappy.trainset.curate")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("unpack", help="GPU box: curated shards -> data root")
    s.add_argument("--curated", type=Path, required=True)
    s.add_argument("--root", type=Path, default=Path("data/trainset"))
    s = sub.add_parser("run", help="run pipeline steps (each skips itself once staged)")
    s.add_argument("steps", nargs="+", choices=STEPS)
    s.add_argument("--config", type=Path, required=True, help="JSON overriding DEFAULT_CONFIG")
    s.add_argument("--parallel", action="store_true",
                   help="run the source steps side by side (downloads, CPU, GPU and uploads overlap)")
    a = ap.parse_args()
    if a.cmd == "run":
        cfg = DEFAULT_CONFIG | json.loads(a.config.read_text())
        if a.parallel and len(a.steps) > 1:
            run_parallel(a.steps, cfg, a.config)
            return
        for step in a.steps:
            run_step(step, cfg)
        return
    unpack(a.curated, a.root)


if __name__ == "__main__":
    main()
