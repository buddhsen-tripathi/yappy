"""Tier-1 data CLI.

On the training box (Linux, lots of disk):
    python -m yappy.tier1 afrispeech     --root data/tier1
    python -m yappy.tier1 commonvoice    --root data/tier1 --cv-dir /data/cv-corpus-en
    python -m yappy.tier1 l2arctic       --root data/tier1 --l2-dir /data/l2arctic   # TAMU or Kaggle mirror
    python -m yappy.tier1 voxpopuli      --root data/tier1
    python -m yappy.tier1 librispeech-pc --root data/tier1
    python -m yappy.tier1 saa            --root data/tier1 --saa-dir /data/speech-accent-archive
    python -m yappy.tier1 ami            --root data/tier1 [--train-hours 60]   # AMI ihm, CC BY 4.0
Command clips, Kokoro-82M (Apache-2.0, commercial-clean; runs anywhere, `uv sync --extra tts`): TTS
clips + the trailing-command bank, then bank commands spliced onto real CC0 / CC BY accented speech:
    python -m yappy.tier1 commands --root data/tier1 [--device cuda]
    python -m yappy.tier1 commands-splice --root data/tier1 --n 3000 --splice-from data/tier1/*_train.jsonl
Lab only, macOS voices (non-commercial; needs `say`, so on a Mac, then rsync audio/commands +
commands_train.jsonl + commands_bank.jsonl to the box and splice there with --engine say):
    uv run python -m yappy.tier1 commands --engine say --root data/tier1
    uv run python -m yappy.tier1 commands-bank --engine say --root data/tier1   # bank only
Then (any source may be missing; --strict fails if a target accent group is empty):
    python -m yappy.tier1 mix --root data/tier1 [--commands-frac 0.06] [--hours arabic=30] [--strict]
For a release whose weights may be used commercially (yappy-0.1-beta): CC0 / CC BY 4.0 speech and
Apache-2.0 synthetic speech (Kokoro commands) only
    python -m yappy.tier1 mix --root data/tier1 --commercial-only

Smoke data for the Colab dry run (public, no gated access, ~650 MB): LibriSpeech-PC dev-other as
train, dev-clean as dev, plus commands_train.jsonl if it was copied into the root:
    python -m yappy.tier1 smoke-data --root data/smoke
"""

from __future__ import annotations

import argparse
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser(prog="python -m yappy.tier1")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def p(name, **kw):
        s = sub.add_parser(name, **kw)
        s.add_argument("--root", type=Path, default=Path("data/tier1"))
        return s

    s = p("afrispeech")
    s.add_argument("--workers", type=int, default=8)
    s.add_argument("--splits", nargs="+", default=["train", "dev", "test"])
    s.add_argument("--domains", nargs="+", default=["general", "clinical"])
    s.add_argument("--keep-archives", action="store_true")
    s.add_argument("--mirror", action="store_true",
                   help="read the ungated robello2/afrispeech-{yoruba,igbo,hausa} parquet mirrors (gate pending)")
    s = p("commonvoice")
    s.add_argument("--cv-dir", type=Path, required=True)
    s.add_argument("--tsv", default="validated.tsv")
    s.add_argument("--workers", type=int, default=8)
    s.add_argument("--max-per-speaker", type=int, default=200)
    s = p("l2arctic")
    s.add_argument("--l2-dir", type=Path, required=True)
    s.add_argument("--workers", type=int, default=8)
    s.add_argument("--eval-speakers", nargs="+", default=None, help="held-out speakers (default: YBAA NJS)")
    s = p("voxpopuli")
    s.add_argument("--per-group", type=int, default=0, help="clips per accent group (0 = all)")
    s = p("librispeech-pc")
    s.add_argument("--train-subsets", nargs="+", default=["train-clean-100", "train-clean-360"])
    s.add_argument("--dev-subset", default="dev-clean")
    s = p("saa")
    s.add_argument("--saa-dir", type=Path, required=True)
    s = p("ami")
    s.add_argument("--train-hours", type=float, default=0.0, help="cap AMI train hours (0 = all, ~80 h)")
    s.add_argument("--min-words", type=int, default=2, help="drop shorter segments (after removing fillers)")
    def engine(s):
        s.add_argument("--engine", choices=("kokoro", "say"), default="kokoro",
                       help="kokoro: Kokoro-82M, Apache-2.0 (the release); say: macOS voices, non-commercial (lab)")

    s = p("commands")
    engine(s)
    s.add_argument("--device", default=None, help="Kokoro device (cpu, cuda, mps; default: Kokoro's choice)")
    s.add_argument("--n-tts", type=int, default=2500)
    s.add_argument("--n-splice", type=int, default=1000)
    s.add_argument("--splice-from", type=Path, nargs="*", default=[])
    s = p("commands-bank")
    engine(s)
    s.add_argument("--device", default=None)
    s = p("commands-splice")
    engine(s)
    s.add_argument("--n", type=int, default=3000)
    s.add_argument("--splice-from", type=Path, nargs="+", required=True)
    s.add_argument("--workers", type=int, default=16)
    s = p("mix")
    s.add_argument("--hours", nargs="*", default=[], help="group=hours overrides, e.g. arabic=30")
    s.add_argument("--replay-frac", type=float, default=0.18)
    s.add_argument("--seed", type=int, default=0)
    s.add_argument("--strict", action="store_true", help="fail if a target accent group has no data")
    s.add_argument("--commands-frac", type=float, default=0.06,
                   help="command clips as a share of the final mix (0 = repeat each clip twice)")
    s.add_argument("--commercial-only", action="store_true",
                   help="CC0 / CC BY 4.0 speech and Apache-2.0 synthetic speech only (keeps Kokoro command clips; "
                        "refuses AfriSpeech-200, L2-ARCTIC, Speech Accent Archive and macOS-TTS command clips); "
                        "licences are recorded in mix_report.json")
    p("smoke-data")
    a = ap.parse_args()
    a.root.mkdir(parents=True, exist_ok=True)

    from yappy.tier1 import sources

    if a.cmd == "afrispeech":
        if a.mirror:
            sources.build_afrispeech_mirror(a.root, workers=a.workers)
        else:
            sources.build_afrispeech(a.root, a.workers, tuple(a.splits), tuple(a.domains), a.keep_archives)
    elif a.cmd == "commonvoice":
        sources.build_commonvoice(a.root, a.cv_dir, a.workers, a.tsv, a.max_per_speaker)
    elif a.cmd == "l2arctic":
        sources.build_l2arctic(a.root, a.l2_dir, a.workers,
                               tuple(a.eval_speakers) if a.eval_speakers else sources.L2ARCTIC_EVAL)
    elif a.cmd == "voxpopuli":
        sources.build_voxpopuli(a.root, a.per_group)
    elif a.cmd == "librispeech-pc":
        sources.build_librispeech_pc(a.root, tuple(a.train_subsets), a.dev_subset)
    elif a.cmd == "saa":
        sources.build_saa(a.root, a.saa_dir)
    elif a.cmd == "ami":
        sources.build_ami(a.root, a.train_hours, min_words=a.min_words)
    elif a.cmd == "commands":
        from yappy.tier1 import commands

        if a.n_splice and not a.splice_from:
            print("no --splice-from manifests: building TTS clips only", flush=True)
        commands.build(a.root, a.n_tts, a.n_splice if a.splice_from else 0, a.splice_from, engine=a.engine,
                       synth=commands.KokoroVoices(a.device) if a.engine == "kokoro" else None)
    elif a.cmd == "commands-bank":
        from yappy.tier1 import commands

        commands.render_bank(a.root, a.engine,
                             commands.KokoroVoices(a.device) if a.engine == "kokoro" else None)
    elif a.cmd == "commands-splice":
        from yappy.tier1 import commands

        src = [m for m in a.splice_from if not m.name.startswith("commands_")]
        commands.splice(a.root, a.n, src, workers=a.workers, engine=a.engine)
    elif a.cmd == "mix":
        from yappy.tier1 import mix

        hours = {k: float(v) for k, v in (h.split("=") for h in a.hours)}
        mix.build(a.root, hours, a.replay_frac, seed=a.seed, strict=a.strict, commands_frac=a.commands_frac or None,
                  commercial_only=a.commercial_only)
    elif a.cmd == "smoke-data":
        from yappy.tier1 import mix

        sources.build_librispeech_pc(a.root, ("dev-other",), "dev-clean")
        # No accent data in the smoke set: keep all ~4.5 h of native audio rather than 18% of the commands.
        mix.build(a.root, replay_frac=0.18, min_replay_hours=10.0)


if __name__ == "__main__":
    main()
