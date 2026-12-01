"""Synthetic command test set, made with macOS `say` voices.

Non-English voices (Spanish, Arabic, Russian, ...) reading English give a rough
stand-in for accented speech. This is a regression test for the command router
and wake word. It is NOT a measure of real accented performance: there is no
Nigerian voice, and TTS is far cleaner than a real microphone.

Each case has the expected actions. Negative cases are plain sentences that
contain command-like words and must stay text.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

OUT = Path("data/commands_synth")

# "|" marks where the speaker pauses (inserted as 400 ms of silence).
CASES: list[dict] = [
    # trailing commands
    {"say": "Thanks so much, see you tomorrow | press enter", "actions": [["press_key", "enter"]]},
    {"say": "I will send the invoice tonight | press enter", "actions": [["press_key", "enter"]]},
    {"say": "press enter", "actions": [["press_key", "enter"]]},
    {"say": "That is the first point | new line", "actions": [["new_line", ""]]},
    {"say": "Best regards | new paragraph", "actions": [["new_paragraph", ""]]},
    {"say": "scratch that", "actions": [["delete_last", ""]]},
    {"say": "press tab", "actions": [["press_key", "tab"]]},
    # wake-word commands
    {"say": "Yappy | search this", "actions": [["search", "this"]]},
    {"say": "Yappy search the contract from Lagos", "actions": [["search", "the contract from Lagos"]]},
    {"say": "Yappy | answer", "actions": [["ask", ""]]},
    {"say": "Yappy what did Maria say about the deadline", "actions": [["ask", "what did Maria say about the deadline"]]},
    {"say": "Yappy make it more formal", "actions": [["rewrite", "make it more formal"]]},
    {"say": "Yappy translate this to Spanish", "actions": [["rewrite", "translate this to Spanish"]]},
    {"say": "Yappy undo", "actions": [["undo", ""]]},
    # negatives: must stay plain text
    {"say": "The new line of phones launches on Monday", "actions": []},
    {"say": "Happy birthday Sam, have a great day", "actions": []},
    {"say": "To submit the form you just press enter", "actions": []},
    {"say": "I was so happy to search for the answer myself", "actions": []},
    {"say": "Please delete that file from the shared folder before Friday", "actions": []},
]

VOICES = {
    "native_us": "Samantha",
    "native_gb": "Daniel",
    "spanish_es": "Mónica",
    "spanish_mx": "Paulina",
    "arabic": "Majed",
    "russian": "Milena",
    "romanian": "Ioana",
    "bulgarian": "Daria",
    "lithuanian": "Ona",
    "ukrainian": "Lesya",
    "indian": "Rishi",
}


def build(out: Path = OUT) -> Path:
    out.mkdir(parents=True, exist_ok=True)
    manifest = out / "manifest.jsonl"
    with manifest.open("w") as fh:
        for vi, (accent, voice) in enumerate(VOICES.items()):
            for ci, case in enumerate(CASES):
                text = case["say"].replace("|", "[[slnc 400]]")
                path = out / f"{accent}_{ci:02d}.wav"
                if not path.exists():
                    subprocess.run(["say", "-v", voice, "--data-format=LEI16@16000", "-o", str(path), text], check=True)
                fh.write(json.dumps({"path": str(path), "accent": accent, "voice": voice,
                                     "say": case["say"].replace(" | ", ", ").replace("|", ""),
                                     "actions": case["actions"]}) + "\n")
    return manifest


def load(out: Path = OUT) -> list[dict]:
    manifest = out / "manifest.jsonl"
    if not manifest.exists():
        build(out)
    return [json.loads(line) for line in manifest.read_text().splitlines()]


if __name__ == "__main__":
    print(build())
