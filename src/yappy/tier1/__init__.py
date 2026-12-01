"""Tier-1 fine-tuning data: source builders, the training mix and held-out eval sets.

Everything here writes NeMo JSONL manifests (``audio_filepath``, ``text``,
``duration``, plus ``speaker``, ``source`` and ``group``, which NeMo ignores).

Runs on the training box, not the Mac (the audio is tens of GB). The exception
is ``commands``, which uses macOS ``say`` voices. Nothing here imports MLX, CoreML
or a model.

    python -m yappy.tier1 --help
"""
