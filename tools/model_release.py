#!/usr/bin/env python3
"""Pin a CoreML model bundle for the app's download, and publish it.

    uv run python tools/model_release.py exports/yappy-0.1-beta-coreml
    uv run python tools/model_release.py exports/yappy-0.1-beta-coreml --upload r2models:yappy-models

Writes app/Sources/Yappy/Engine/ModelRelease+Current.swift: every file of the bundle with its size and
SHA-256, and the URL it is served from (https://models.heyyappy.com/<bundle name>/<path>). The app
refuses any downloaded file that doesn't match. --upload copies the bundle to that path with rclone
and checks it arrived intact.
"""

from __future__ import annotations

import argparse
import hashlib
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "app" / "Sources" / "Yappy" / "Engine" / "ModelRelease+Current.swift"
BASE = "https://models.heyyappy.com"


def files(bundle: Path) -> list[tuple[str, int, str]]:
    out = []
    for p in sorted(bundle.rglob("*")):
        if p.is_file() and p.name != ".DS_Store":
            h = hashlib.sha256()
            with p.open("rb") as f:
                for chunk in iter(lambda: f.read(4 << 20), b""):
                    h.update(chunk)
            out.append((p.relative_to(bundle).as_posix(), p.stat().st_size, h.hexdigest()))
    return out


def swift(name: str, entries: list[tuple[str, int, str]]) -> str:
    rows = "\n".join(f'            .init(path: "{p}", bytes: {n}, sha256: "{h}"),' for p, n, h in entries)
    return f"""// Written by tools/model_release.py from exports/{name}. Do not edit by hand.
import Foundation

extension ModelRelease {{
    static let current = ModelRelease(
        name: "{name}",
        baseURL: URL(string: "{BASE}/{name}/")!,
        files: [
{rows}
        ]
    )
}}
"""


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("bundle", type=Path)
    ap.add_argument("--upload", help="rclone remote:bucket to publish to, e.g. r2models:yappy-models")
    a = ap.parse_args()
    bundle = a.bundle.resolve()
    entries = files(bundle)
    OUT.write_text(swift(bundle.name, entries))
    print(f"{OUT.relative_to(ROOT)}: {len(entries)} files, {sum(n for _, n, _ in entries) / 2**20:.0f} MB")
    if a.upload:
        dest = f"{a.upload}/{bundle.name}"
        subprocess.run(["rclone", "copy", str(bundle), dest, "--exclude", ".DS_Store", "--s3-chunk-size", "64M",
                        "--transfers", "4", "-P"], check=True)
        subprocess.run(["rclone", "check", str(bundle), dest, "--exclude", ".DS_Store"], check=True)
        print(f"published: {BASE}/{bundle.name}/")


if __name__ == "__main__":
    main()
