"""Extra held-out eval sets from the training-set manifests (``data/trainset/eval_<group>.jsonl``).

Turns NeMo JSONL rows into the same ``Utterance`` objects the EdAcc loader
returns, balanced across speakers, so ``yappy-bench --eval-manifest`` scores
them like the EdAcc sets. ``l1`` holds the source (afrispeech, l2arctic, ...)
so the report can break results down by source.
"""

from __future__ import annotations

from collections import defaultdict
from pathlib import Path

from yappy.audio import load_file
from yappy.evalsets.edacc import Utterance
from yappy.trainset import manifest as M


def load(manifests: list[Path], per_group: int, max_sec: float = 30.0) -> list[Utterance]:
    rows = []
    for m in manifests:
        for r in M.read_jsonl(m):
            M.assert_no_edacc([r])  # (EdAcc has its own loader; never mixed into these files)
            if r["duration"] <= max_sec:
                rows.append((r, M.resolve(r, m)))
    by_group: dict[str, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    for r, path in rows:
        by_group[r["group"]][r["speaker"]].append((r, path))
    out: list[Utterance] = []
    for group, speakers in sorted(by_group.items()):
        # Round-robin over speakers (each speaker's clips in hash order), so no voice dominates.
        queues = [sorted(v, key=lambda x: M.bucket(x[0]["audio_filepath"])) for _, v in sorted(speakers.items())]
        picked: list = []
        while len(picked) < per_group and any(queues):
            for q in queues:
                if q and len(picked) < per_group:
                    picked.append(q.pop(0))
        for r, path in picked:
            out.append(Utterance(id=str(r["audio_filepath"]), speaker=r["speaker"], l1=r["source"], group=group,
                                 text=r["text"], audio=load_file(path)))
    return out
