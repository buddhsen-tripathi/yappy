"""Writes "Yappy, open <app>" clips in macOS's English voices to data/appnames_synth/ (16 kHz mono).

Synthetic accents are a rough stand-in for real speakers, good for before-and-after comparisons.
Scored by `YAPPY_APPNAMES=1 swift test --package-path app --filter AppNameTests`; the expected apps
must be installed on the Mac that runs it.
"""

import json
import subprocess
from pathlib import Path

# Spoken name -> the installed app's name.
APPS = {
    "Obsidian": "Obsidian", "Conductor": "Conductor", "Cursor": "Cursor", "Raycast": "Raycast",
    "Discord": "Discord", "Slack": "Slack", "Safari": "Safari", "Chrome": "Google Chrome",
    "Visual Studio Code": "Visual Studio Code", "WhatsApp": "WhatsApp", "Xcode": "Xcode",
    "Blender": "Blender", "Docker": "Docker", "Keynote": "Keynote", "Notes": "Notes", "Preview": "Preview",
    "Calendar": "Calendar", "Reminders": "Reminders", "System Settings": "System Settings",
    "QuickTime Player": "QuickTime Player", "Wispr Flow": "Wispr Flow", "Dia": "Dia", "Steam": "Steam",
    "GarageBand": "GarageBand", "Freeform": "Freeform", "Photo Booth": "Photo Booth", "TextEdit": "TextEdit",
    "Claude": "Claude", "Rectangle": "Rectangle", "Zoom": "zoom.us",
}
# India x3, UK, Australia, Ireland, South Africa, US.
VOICES = ["Rishi", "Aman", "Tara", "Daniel", "Karen", "Moira", "Tessa", "Samantha"]


def main() -> None:
    out = Path(__file__).resolve().parent.parent / "data" / "appnames_synth"
    out.mkdir(parents=True, exist_ok=True)
    rows = []
    for voice in VOICES:
        for spoken, app in APPS.items():
            name = f"{voice.lower()}_{spoken.lower().replace(' ', '_')}.wav"
            subprocess.run(["say", "-v", voice, "-o", str(out / name), "--file-format=WAVE",
                            "--data-format=LEI16@16000", f"Yappy, open {spoken}."], check=True)
            rows.append({"clip": name, "voice": voice, "spoken": spoken, "app": app})
    (out / "index.json").write_text(json.dumps(rows, indent=1))
    print(f"{len(rows)} clips in {out}")


if __name__ == "__main__":
    main()
