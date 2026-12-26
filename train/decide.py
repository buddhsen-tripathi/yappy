#!/usr/bin/env python3
"""Train the decision model: what a request asks for, which control on screen it means, and what to do with it.

    uv run python train/decide.py --data data/decisions data/decisions-v2 --out runs/decide

One small encoder reads the request and every control's name separately. The closest control wins, unless
"nothing here" scores higher, so controls can be encoded while the user is still talking. The request also
gives the kind of request, what to do with the control, which words are the value, and where a second step
starts. A request with several steps is split there, and each part is read again by itself. The app uses the
kind of request, the control and what to do with it. The data's format is in ``train/README.md``.
"""

from __future__ import annotations

import argparse
import json
import random
import re
import time
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path

import torch
import torch.nn.functional as F
from torch import nn
from transformers import AutoModel, AutoTokenizer

ACTIONS = ["openApp", "openWebsite", "openLatestDownload", "playPause", "nextTrack", "previousTrack", "volumeUp",
           "volumeDown", "mute", "windowLeft", "windowRight", "windowFull", "windowCenter", "timer", "email",
           "setVolume", "brightnessUp", "brightnessDown", "darkModeOn", "darkModeOff", "lockScreen", "screenshot",
           "openFolder", "openSettings", "webSearch", "quitApp", "minimizeWindow", "showDesktop", "scrollUp",
           "scrollDown", "reminder"]
ROUTES = ["show", "do", "text", "answer", "lookup", "cancel", *ACTIONS]
OPS = ["press", "turnOn", "turnOff", "choose", "set", "increase", "decrease", "type"]
TAGS = ["other", "value", "target", "when"]
SKIP = -100
MIDDLE = 6  # the encoder layer that word labels also read


@dataclass
class Unit:
    """One thing to learn from: a whole request, or one step of a longer one."""

    screen: str
    text: str
    route: int
    heard: str | None = None
    want: list[int] | None = None  # None: there's no control to learn here
    op: int = SKIP
    spans: dict[str, str | None] = field(default_factory=dict)
    later_steps: list[str] = field(default_factory=list)


def units(e: dict) -> list[Unit]:
    name = e["action"] if e["route"] == "action" else "lookup" if e["lookup"] else e["route"]
    whole = Unit(e["screen_id"], e["text"], ROUTES.index(name), e["heard"],
                 spans={"target": e.get("target"), "when": e.get("when")})
    if e["route"] not in ("show", "do"):
        return [whole]
    if "steps" not in e:  # the first dataset: a control, and nothing said about how to use it
        whole.want = e["want"]
        return [whole]
    steps = [Unit(e["screen_id"], s["said"], whole.route, None, None if s["later"] else s["want"],
                  OPS.index(s["op"]) if s["op"] else SKIP, {"value": s["value"]}) for s in e["steps"]]
    if len(steps) == 1:
        steps[0].text, steps[0].heard = e["text"], e["heard"]
        return steps
    whole.later_steps = [s["said"] for s in e["steps"][1:]]
    return [whole, *steps]


def control_text(item: dict) -> str:
    return " > ".join([*item["path"], item["name"]]).replace("…", "")


def unpunctuated(text: str) -> str:
    return re.sub(r"[.,?!;:]+(?=\s|$)", "", text)


class Decider(nn.Module):
    def __init__(self, base: str):
        super().__init__()
        self.encoder = AutoModel.from_pretrained(base, attn_implementation="sdpa", dtype=torch.float32)
        width = self.encoder.config.hidden_size
        self.route = nn.Linear(width, len(ROUTES))
        self.op = nn.Linear(width, len(OPS))
        # Words are told apart in the middle of the encoder; by the end each one carries the whole sentence.
        self.words = nn.Sequential(nn.Linear(2 * width, width), nn.GELU())
        self.tag = nn.Linear(width, len(TAGS))
        self.starts = nn.Linear(width, 2)  # whether a new step starts at this word
        self.none = nn.Linear(width, 1)
        self.scale = nn.Parameter(torch.tensor(3.0))

    def encode(self, batch):
        layers = self.encoder(input_ids=batch["input_ids"], attention_mask=batch["attention_mask"],
                              output_hidden_states=True).hidden_states
        mask = batch["attention_mask"].unsqueeze(-1)
        return (layers[-1] * mask).sum(1) / mask.sum(1), torch.cat([layers[MIDDLE], layers[-1]], dim=-1)

    def forward(self, asks, controls):
        a, both = self.encode(asks)
        hidden = self.words(both)
        c, _ = self.encode(controls)
        scores = self.scale.exp() * F.normalize(a, dim=-1) @ F.normalize(c, dim=-1).T
        return {"route": self.route(a), "op": self.op(a), "tag": self.tag(hidden), "starts": self.starts(hidden),
                "match": torch.cat([scores, self.none(a)], dim=1)}


class Text:
    """Tokenizes, and marks the words that carry a value, a target, a time or the start of a step."""

    def __init__(self, base: str, device: str):
        self.tokenizer, self.device = AutoTokenizer.from_pretrained(base), device

    def __call__(self, texts, **more):
        return self.tokenizer(texts, padding=True, pad_to_multiple_of=8, truncation=True, max_length=64,
                              return_tensors="pt", **more).to(self.device)

    def labelled(self, group: list[Unit], texts: list[str]):
        batch = self(texts, return_offsets_mapping=True)
        offsets = batch.pop("offset_mapping").tolist()
        tags = torch.full(batch["input_ids"].shape, SKIP)
        starts = torch.full(batch["input_ids"].shape, SKIP)
        for row, (u, text) in enumerate(zip(group, texts)):
            low = text.lower()
            spans = {k: low.rfind(unpunctuated(v).lower()) if v else -2 for k, v in u.spans.items()}
            marks = [low.find(unpunctuated(s).lower()) for s in u.later_steps]
            words = [(k, a, b) for k, (a, b) in enumerate(offsets[row]) if b > a]
            # A mistake in what was heard can hide the words; a longer request's values are learned step by step.
            if -1 not in spans.values() and not u.later_steps:
                for k, a, _ in words:
                    tags[row, k] = next((TAGS.index(n) for n, at in spans.items()
                                         if at >= 0 and at <= a < at + len(unpunctuated(u.spans[n]))), 0)
            if -1 not in marks:
                for k, a, _ in words:
                    starts[row, k] = int(a in marks)
        return batch, tags.to(self.device), starts.to(self.device)


def load(folder: Path):
    screens = {s["screen_id"]: s for s in map(json.loads, open(folder / "screens.jsonl"))}
    return screens, [json.loads(line) for line in open(folder / "examples.jsonl")]


def shown(items: list[dict], wanted: set[int], limit: int = 128) -> list[dict]:
    """Every wanted control and a random choice of the others, so a big screen fits in memory."""
    others = [i for i in items if i["id"] not in wanted]
    keep = wanted | {i["id"] for i in random.sample(others, min(len(others), max(0, limit - len(wanted))))}
    return [i for i in items if i["id"] in keep]


@torch.no_grad()
def score(model, text, screens, examples):
    model.eval()
    by, hit = defaultdict(list), defaultdict(list)
    for e in examples:
        for u in units(e):
            by[u.screen].append(u)
    for sid, group in by.items():
        items = screens[sid]["items"]
        texts = [unpunctuated(u.heard or u.text) for u in group]
        batch, tags, starts = text.labelled(group, texts)
        out = {k: v.cpu() for k, v in model(batch, text([control_text(i) for i in items])).items()}
        tags, starts = tags.cpu(), starts.cpu()
        for k, u in enumerate(group):
            hit["route"].append(int(out["route"][k].argmax()) == u.route)
            if u.want is not None:
                m = int(out["match"][k].argmax())
                hit["match" if u.want else "none"].append(items[m]["id"] in u.want if u.want and m < len(items)
                                                          else not u.want and m == len(items))
            if u.op != SKIP:
                hit["op"].append(int(out["op"][k].argmax()) == u.op)
            seen = tags[k] != SKIP
            if any(u.spans.values()) and seen.any():
                hit["words"].append(bool((out["tag"][k].argmax(-1)[seen] == tags[k][seen]).all()))
            seen = starts[k] != SKIP
            if seen.any():
                hit["split" if u.later_steps else "whole"].append(
                    bool((out["starts"][k].argmax(-1)[seen] == starts[k][seen]).all()))
    return {k: round(sum(v) / len(v), 3) for k, v in sorted(hit.items())}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--base", default="BAAI/bge-small-en-v1.5")
    p.add_argument("--data", type=Path, nargs="+", required=True, help="folders with screens.jsonl and examples.jsonl")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--epochs", type=int, default=5)
    p.add_argument("--batch", type=int, default=16)
    p.add_argument("--lr", type=float, default=5e-5)
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args()

    random.seed(args.seed)
    torch.manual_seed(args.seed)
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    if device == "mps":
        torch.mps.set_per_process_memory_fraction(0.35)
    text = Text(args.base, device)
    screens, train, val = {}, [], []
    for folder in args.data:
        more, examples = load(folder)
        screens |= more
        train += [u for e in examples if e["split"] == "train" for u in units(e)]
        val.append([e for e in examples if e["split"] == "val"])
    model = Decider(args.base).to(device)

    heads = [q for n, q in model.named_parameters() if not n.startswith("encoder")]
    opt = torch.optim.AdamW([{"params": model.encoder.parameters(), "lr": args.lr}, {"params": heads, "lr": 1e-3}],
                            weight_decay=0.01)

    rare = torch.tensor([1.0, 4.0, 4.0, 4.0], device=device)  # most words are none of these

    def batches():
        by = defaultdict(list)
        for u in train:
            by[u.screen].append(u)
        made = []
        for sid, group in by.items():
            random.shuffle(group)
            made += [(sid, group[i:i + args.batch]) for i in range(0, len(group), args.batch)]
        random.shuffle(made)
        return made

    steps = args.epochs * len(batches())
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1, (s + 1) / 60) * max(0.05, 1 - s / steps))
    print(f"{len(train)} units, {len(screens)} screens, {steps} steps", flush=True)
    args.out.mkdir(parents=True, exist_ok=True)
    best, start, done = -1.0, time.time(), 0
    for epoch in range(args.epochs):
        model.train()
        total = 0.0
        todo = batches()
        for sid, group in todo:
            items = shown(screens[sid]["items"], {i for u in group for i in u.want or []})
            asks = [u.heard if u.heard and random.random() < 0.5 else u.text for u in group]
            asks = [unpunctuated(a) if random.random() < 0.6 else a for a in asks]
            batch, tags, starts = text.labelled(group, asks)
            out = model(batch, text([control_text(i) for i in items]))
            loss = F.cross_entropy(out["route"], torch.tensor([u.route for u in group], device=device))
            ops = torch.tensor([u.op for u in group])
            if (ops != SKIP).any():
                loss = loss + 0.5 * F.cross_entropy(out["op"], ops.to(device), ignore_index=SKIP)
            if (tags != SKIP).any():
                loss = loss + F.cross_entropy(out["tag"].flatten(0, 1), tags.flatten(), ignore_index=SKIP, weight=rare)
            if (starts != SKIP).any():
                loss = loss + F.cross_entropy(out["starts"].flatten(0, 1), starts.flatten(), ignore_index=SKIP,
                                              weight=rare[:2])
            rows = [k for k, u in enumerate(group) if u.want is not None]
            if rows:
                want = torch.zeros(len(rows), len(items) + 1, dtype=torch.bool)
                at = {item["id"]: c for c, item in enumerate(items)}
                for r, k in enumerate(rows):
                    want[r, [at[i] for i in group[k].want] or [-1]] = True
                logp = F.log_softmax(out["match"][rows], dim=1).masked_fill(~want.to(device), -1e4)
                loss = loss - torch.logsumexp(logp, dim=1).mean()
            opt.zero_grad()
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            total += loss.item()
            done += 1
            if done % 50 == 0:
                if device == "mps":
                    torch.mps.empty_cache()
                print(f"  step {done} {time.time() - start:.0f}s", flush=True)
        got = [score(model, text, screens, v) for v in val]
        print(f"epoch {epoch + 1} loss {total / len(todo):.3f} {time.time() - start:.0f}s", *got, sep="\n  ", flush=True)
        mean = sum(g["route"] + 2 * g["match"] + g["none"] + g.get("op", 0) + g.get("words", 0) for g in got)
        if mean > best:
            best = mean
            torch.save({"base": args.base, "state": {k: v.detach().cpu() for k, v in model.state_dict().items()}},
                       args.out / "best.pt")
    print("done", flush=True)


if __name__ == "__main__":
    main()
