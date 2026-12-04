"""Training-set CLI: one source builder or pipeline step at a time (``curate`` runs them all).

On a Linux box with disk to spare:
    python -m yappy.trainset afrispeech     --root data/trainset
    python -m yappy.trainset commonvoice    --root data/trainset --cv-dir /data/cv-corpus-en
    python -m yappy.trainset l2arctic       --root data/trainset --l2-dir /data/l2arctic   # TAMU or Kaggle mirror
    python -m yappy.trainset voxpopuli      --root data/trainset
    python -m yappy.trainset librispeech-pc --root data/trainset
    python -m yappy.trainset saa            --root data/trainset --saa-dir /data/speech-accent-archive
    python -m yappy.trainset ami            --root data/trainset [--train-hours 60]   # AMI ihm, CC BY 4.0
Command clips, Kokoro-82M (Apache-2.0, commercial-clean; runs anywhere, `uv sync --extra tts`): TTS
clips + the trailing-command bank, then bank commands spliced onto real CC0 / CC BY accented speech:
    python -m yappy.trainset commands --root data/trainset [--device cuda]
    python -m yappy.trainset commands-splice --root data/trainset --n 3000 --splice-from data/trainset/*_train.jsonl
Lab only, macOS voices (non-commercial; needs `say`, so on a Mac, then rsync audio/commands +
commands_train.jsonl + commands_bank.jsonl to the box and splice there with --engine say):
    uv run python -m yappy.trainset commands --engine say --root data/trainset
    uv run python -m yappy.trainset commands-bank --engine say --root data/trainset   # bank only
Then (any source may be missing; --strict fails if a target accent group is empty):
    python -m yappy.trainset mix --root data/trainset [--commands-frac 0.06] [--hours arabic=30] [--strict]
For a release whose weights may be used commercially (yappy-0.1-beta): CC0 / CC BY / CC BY-SA speech
and Apache-2.0 synthetic speech (Kokoro commands) only
    python -m yappy.trainset mix --root data/trainset --commercial-only
    python -m yappy.trainset check-report --root data/trainset   # exits 1 on a licence, leak or missing dev set

Smoke data for a dry run without the curated set (public, ~650 MB): LibriSpeech-PC dev-other as
train, dev-clean as dev, plus commands_train.jsonl if it was copied into the root:
    python -m yappy.trainset smoke-data --root data/smoke
"""

from __future__ import annotations

import argparse
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser(prog="python -m yappy.trainset")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def p(name, **kw):
        s = sub.add_parser(name, **kw)
        s.add_argument("--root", type=Path, default=Path("data/trainset"))
        return s

    s = p("afrispeech")
    s.add_argument("--workers", type=int, default=8)
    s.add_argument("--splits", nargs="+", default=["train", "dev", "test"])
    s.add_argument("--domains", nargs="+", default=["general", "clinical"])
    s.add_argument("--keep-archives", action="store_true")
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
    s.add_argument("--hours", nargs="*", default=[],
                   help="group=hours overrides, e.g. arabic=30, or group=all for the whole pool once")
    s.add_argument("--replay-frac", type=float, default=0.18)
    s.add_argument("--seed", type=int, default=0)
    s.add_argument("--strict", action="store_true", help="fail if a target accent group has no data")
    s.add_argument("--commands-frac", type=float, default=None,
                   help="command clips as a share of the final mix (default mix.COMMANDS_FRAC; 0 = repeat each clip twice)")
    s.add_argument("--source-hours", nargs="*", default=[], metavar="SOURCE=HOURS",
                   help="cap a source's training hours, e.g. voxpopuli_en=30 ami=15 (data the base model has seen)")
    s.add_argument("--balanced", type=float, default=None, metavar="HOURS",
                   help="the same hours for every target accent (nigerian, spanish, arabic, eastern_european), "
                        "repeats capped at 2x")
    s.add_argument("--commercial-only", action="store_true",
                   help="CC0 / CC BY 4.0 speech and Apache-2.0 synthetic speech only (keeps Kokoro command clips; "
                        "refuses AfriSpeech-200, L2-ARCTIC, Speech Accent Archive and macOS-TTS command clips); "
                        "licences are recorded in mix_report.json")
    p("check-report")
    p("smoke-data")
    a = ap.parse_args()
    a.root.mkdir(parents=True, exist_ok=True)

    from yappy.trainset import sources

    if a.cmd == "afrispeech":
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
        from yappy.trainset import command_clips as commands

        if a.n_splice and not a.splice_from:
            print("no --splice-from manifests: building TTS clips only", flush=True)
        commands.build(a.root, a.n_tts, a.n_splice if a.splice_from else 0, a.splice_from, engine=a.engine,
                       synth=commands.KokoroVoices(a.device) if a.engine == "kokoro" else None)
    elif a.cmd == "commands-bank":
        from yappy.trainset import command_clips as commands

        commands.render_bank(a.root, a.engine,
                             commands.KokoroVoices(a.device) if a.engine == "kokoro" else None)
    elif a.cmd == "commands-splice":
        from yappy.trainset import command_clips as commands

        src = [m for m in a.splice_from if not m.name.startswith("commands_")]
        commands.splice(a.root, a.n, src, workers=a.workers, engine=a.engine)
    elif a.cmd == "mix":
        from yappy.trainset import mix

        hours = {k: mix.ALL if v == "all" else float(v) for k, v in (h.split("=") for h in a.hours)}
        frac = mix.COMMANDS_FRAC if a.commands_frac is None else (a.commands_frac or None)
        mix.build(a.root, hours, a.replay_frac, seed=a.seed, strict=a.strict, commands_frac=frac,
                  commercial_only=a.commercial_only, balanced=a.balanced,
                  source_hours={k: float(v) for k, v in (h.split("=") for h in a.source_hours)})
    elif a.cmd == "check-report":
        import json
        import sys

        from yappy.trainset import mix

        errors, warnings, summary = mix.check_report(json.loads((a.root / "mix_report.json").read_text()))
        print(summary)
        for w in warnings:
            print(f"  warning: {w}")
        for e in errors:
            print(f"  ERROR: {e}")
        print("mix report: " + ("NOT OK" if errors else "ok"))
        sys.exit(1 if errors else 0)
    elif a.cmd == "smoke-data":
        from yappy.trainset import mix

        sources.build_librispeech_pc(a.root, ("dev-other",), "dev-clean")
        # No accent data in the smoke set: keep all ~4.5 h of native audio rather than 18% of the commands.
        mix.build(a.root, replay_frac=0.18, min_replay_hours=10.0)


if __name__ == "__main__":
    main()
