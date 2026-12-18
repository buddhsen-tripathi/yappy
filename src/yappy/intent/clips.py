"""Your own dictations as eval examples: real speech, real apps, real mistakes.

    uv run python -m yappy.intent.clips pull      # copy new clips + notes out of the app, transcribe them
    uv run python -m yappy.intent.clips build     # labels.jsonl -> examples.jsonl, in the eval format
    YAPPY_REPLAY_IN=$PWD/data/owner_clips/examples.jsonl YAPPY_REPLAY_OUT=/tmp/owner.jsonl \\
        swift test --package-path app --filter IntentReplay
    uv run python -m yappy.intent.eval /tmp/owner.jsonl --gold data/owner_clips/examples.jsonl

The app keeps the last 50 clips (Settings > Privacy > Keep the last 50 recordings), each with a note:
the app, what was heard, what was typed. ``pull`` copies them to ``data/owner_clips`` (not in git: it's
your voice) before they roll off. Clips from before notes existed get their app from ``stats.json``.

``labels.jsonl`` says what each clip meant, one line per clip: ``{"clip", "text", "actions", "why"?}``,
with ``"app"`` to override the app profile. Unlabeled clips stay out of the examples.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import shutil
import sys
from pathlib import Path

from yappy.intent.schema import Action, Example, Gold, dump, validate
from yappy.intent.seed import ASSISTANT, align

APP_DIR = Path.home() / "Library/Application Support/Yappy"
DIR = Path(__file__).resolve().parents[3] / "data/owner_clips"
# Profiles for clips saved before notes recorded them (the app's own list is AppProfile.chatApps).
OLD_PROFILES = {"com.conductor.app": "chat", "com.tinyspeck.slackmacgap": "chat", "com.apple.mail": "mail"}


def _rows(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()] if path.exists() else []


def pull() -> None:
    DIR.mkdir(parents=True, exist_ok=True)
    new = []
    for wav in (APP_DIR / "clips").glob("*.wav"):
        if not (DIR / wav.name).exists():
            shutil.copy2(wav, DIR / wav.name)  # keeps the time, which dates clips without notes
            new.append(wav.name)
        note = wav.with_suffix(".json")
        if note.exists() and not (DIR / note.name).exists():
            shutil.copy2(note, DIR / note.name)
    transcripts = DIR / "transcripts.jsonl"
    rows = _rows(transcripts)
    done = {r["clip"] for r in rows}
    todo = sorted((p for p in DIR.glob("*.wav") if p.name not in done), key=os.path.getmtime)
    if todo:
        from yappy import asr
        from yappy.audio import SAMPLE_RATE, load_file
        from yappy.pauses import pauses_before

        model = asr.get("parakeet-coreml:" + str(DIR.parents[1] / "exports/yappy-0.1-beta-coreml"))
        for wav in todo:
            audio = load_file(wav)
            t = model.transcribe(audio)
            rows.append({"clip": wav.name, "seconds": round(len(audio) / SAMPLE_RATE, 1), "text": t.text,
                         "words": [[w.text, round(w.start, 2), round(w.end, 2)] for w in t.words],
                         "pause_ms": [round(p * 1000) for p in pauses_before(t.words, audio)] if t.words else []})
    _attach_apps(rows)
    transcripts.write_text("".join(json.dumps(r) + "\n" for r in rows))
    print(f"{len(new)} new clips, {len(todo)} transcribed, {len(rows)} in {DIR}")


def _attach_apps(rows: list[dict]) -> None:
    """The app each clip was said in: from its note, or by matching length and time in stats.json."""
    stats = json.loads((APP_DIR / "stats.json").read_text()) if (APP_DIR / "stats.json").exists() else []
    used: set[int] = set()
    for r in rows:
        note = DIR / r["clip"].replace(".wav", ".json")
        if note.exists():
            n = json.loads(note.read_text())
            r.update(app=n.get("app"), bundle=n.get("bundleID"), profile=n.get("profile"), at=n.get("at"),
                     typed=n.get("typed"), actions=n.get("actions"), previous=n.get("previous"))
            continue
        if "bundle" in r:
            continue
        saved = dt.datetime.fromtimestamp(os.path.getmtime(DIR / r["clip"]), dt.UTC)
        scored = [(abs(s["audioSeconds"] - r["seconds"])
                   + abs((dt.datetime.fromisoformat(s["at"].replace("Z", "+00:00")) - saved).total_seconds()) / 60, i)
                  for i, s in enumerate(stats) if i not in used]
        if scored and (best := min(scored))[0] < 1:
            s = stats[best[1]]
            used.add(best[1])
            r.update(app=s["app"], bundle=s["bundleID"], at=s["at"], command=s["isCommand"])


def build() -> int:
    transcripts = {r["clip"]: r for r in _rows(DIR / "transcripts.jsonl")}
    examples, problems = [], []
    for label in _rows(DIR / "labels.jsonl"):
        r = transcripts.get(label["clip"])
        if r is None:
            problems.append(f"{label['clip']}: no transcript (run pull)")
            continue
        words = r["text"].split()
        edits = align(words, label["text"])
        if edits is None:
            problems.append(f"{label['clip']}: {label['text']!r} has words that weren't heard in {r['text']!r}")
            continue
        actions = [Action(a["kind"], a.get("arg", "")) for a in label.get("actions", [])]
        kinds = [a.kind for a in actions]
        route = next((k for k in ASSISTANT if k in kinds), "correct" if "fix" in kinds else "command" if kinds else "dictate")
        pauses = r.get("pause_ms") if len(r.get("pause_ms") or []) == len(words) else None
        ex = Example(
            id=r["clip"][:8], family="owner", source="recorded:owner", words=words, why=label.get("why", ""),
            app=label.get("app") or r.get("profile") or OLD_PROFILES.get(r.get("bundle"), "other"),
            bundle=r.get("bundle"), previous=label.get("previous", r.get("previous")), pause_ms=pauses,
            gold=Gold(route, label["text"], edits, actions),
        )
        problems += [f"{ex.id}: {p}" for p in validate(ex)]
        examples.append(ex)
    for p in problems:
        print("skip", p, file=sys.stderr)
    dump(examples, DIR / "examples.jsonl")
    print(f"{len(examples)} examples -> {DIR / 'examples.jsonl'}")
    return 1 if problems else 0


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "pull":
        pull()
    elif cmd == "build":
        sys.exit(build())
    else:
        sys.exit(__doc__)
