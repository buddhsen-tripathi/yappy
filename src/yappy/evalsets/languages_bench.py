"""Which other languages a model still transcribes: WER on FLEURS test, per language.

Each language is decoded the way the app runs it when the user adds that language next to
English: the English-only filter, with that language's letters allowed (``yappy.languages``).

    uv run python -m yappy.evalsets.languages_bench --model exports/yappy-0.1-beta-coreml --limit 60
    uv run python -m yappy.evalsets.languages_bench --model parakeet-tdt-0.6b-v3-coreml --limit 60

Audio is fetched one language at a time from the FLEURS parquet conversion on Hugging Face
(CC BY 4.0) and deleted after. One model per run: this Mac has 16 GB.
"""

from __future__ import annotations

import argparse
import io
import json
import shutil
import time
from pathlib import Path

import numpy as np

from yappy.languages import BY_CODE, LANGUAGES

FLEURS = "datasets/google/fleurs@refs%2Fconvert%2Fparquet/{config}/test/*.parquet"
OUT = Path("results/languages")


def _normalize(text: str) -> str:
    from transformers.models.whisper.english_normalizer import BasicTextNormalizer

    return " ".join(BasicTextNormalizer()(text).split())


def _clips(config: str, limit: int) -> list[tuple[str, np.ndarray]]:
    """The first ``limit`` clips of FLEURS ``config`` test: (reference, 16 kHz mono audio)."""
    import pyarrow.parquet as pq
    import soundfile as sf
    from huggingface_hub import HfFileSystem

    from yappy.audio import to_mono_16k

    fs = HfFileSystem()
    out: list[tuple[str, np.ndarray]] = []
    for path in sorted(fs.glob(FLEURS.format(config=config))):
        with fs.open(path) as fh:
            pf = pq.ParquetFile(fh)
            for rg in range(pf.metadata.num_row_groups):
                for r in pf.read_row_group(rg, columns=["transcription", "audio"]).to_pylist():
                    audio, sr = sf.read(io.BytesIO(r["audio"]["bytes"]), dtype="float32")
                    out.append((r["transcription"], to_mono_16k(audio, sr)))
                    if len(out) >= limit:
                        return out
    return out


def _model(spec: str):
    from yappy import asr

    if Path(spec).exists():
        return asr.ParakeetCoreML(Path(spec).name, root=Path(spec))
    return asr.get(spec)


def run(model_spec: str, codes: list[str], limit: int) -> dict:
    import jiwer

    model = _model(model_spec)
    name = Path(model_spec).name
    OUT.mkdir(parents=True, exist_ok=True)
    out_path = OUT / f"{name}.json"
    report = json.loads(out_path.read_text()) if out_path.exists() else {"model": name, "limit": limit, "languages": {}}
    for code in codes:
        if code in report["languages"]:
            continue
        lang = BY_CODE[code]
        t0 = time.time()
        clips = _clips(lang.fleurs, limit)
        refs, hyps, rows = [], [], []
        for ref, audio in clips:
            hyp = model.transcribe(audio, english_only=True, allowed=lang.allowed).text
            refs.append(_normalize(ref))
            hyps.append(_normalize(hyp))
            rows.append({"ref": ref, "hyp": hyp})
        keep = [(r, h) for r, h in zip(refs, hyps) if r]
        wer = jiwer.wer([r for r, _ in keep], [h for _, h in keep])
        report["languages"][code] = {"name": lang.name, "clips": len(keep), "wer": round(wer, 4), "rows": rows}
        out_path.write_text(json.dumps(report, ensure_ascii=False, indent=1))
        print(f"{lang.name:12} {wer * 100:5.1f}%  ({len(keep)} clips, {time.time() - t0:.0f} s)", flush=True)
    cache = Path.home() / ".cache/huggingface/hub/datasets--google--fleurs"
    shutil.rmtree(cache, ignore_errors=True)
    return report


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--model", required=True, help="an export folder, or a name from yappy.asr")
    ap.add_argument("--langs", default=",".join(lang.code for lang in LANGUAGES))
    ap.add_argument("--limit", type=int, default=60)
    a = ap.parse_args()
    run(a.model, a.langs.split(","), a.limit)


if __name__ == "__main__":
    main()
