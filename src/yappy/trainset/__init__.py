"""Stage 1 of the model pipeline: build the fine-tuning set and its held-out eval sets.

    sources.py, extras.py   source builders: each writes ``<source>_{train,dev,eval}.jsonl`` + 16 kHz FLAC,
                            choosing rows (accent, licence, hours per speaker) before fetching audio
    repunct.py              base-model casing and punctuation projected onto raw transcripts (GPU)
    command_clips.py        Kokoro-82M command clips, the trailing-command bank, splices onto real speech
    mix.py                  the training mix, dev and eval sets, licence and leak checks (mix_report.json)
    curate.py               the resumable pipeline that runs all of the above on Colab, stages each source
                            in object storage (R2) and packs the curated set the GPU box downloads
    manifest.py, punct.py   shared manifest, audio and text helpers

Everything here writes NeMo JSONL manifests (``audio_filepath``, ``text``, ``duration``, plus
``speaker``, ``source`` and ``group``, which NeMo ignores). Nothing here imports MLX, CoreML or a
model except ``repunct``. Stages 2-4 (train, export, benchmark) are in ``train/`` and ``yappy.bench``.

    python -m yappy.trainset --help          # one builder or step at a time
    python -m yappy.trainset.curate --help   # the whole stage, resumable
"""
