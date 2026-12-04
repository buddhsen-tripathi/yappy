#!/usr/bin/env python3
"""Fine-tune nvidia/parakeet-tdt-0.6b-v3 on the Yappy accent + command mix (train/phase2.sh runs it).

Runs on an NVIDIA GPU box (an A100 or a B300), NOT on the Mac.

    # 1. smoke (~10 min): 2k clips, 60 steps, validates before and after, exports the best .nemo
    python train/finetune_parakeet.py --data data/trainset --smoke

    # 2. the yappy-0.1-beta release run (B300; data built with `yappy.trainset mix --commercial-only`)
    python train/finetune_parakeet.py --data data/trainset --preset yappy-0.1-beta --epochs 3

    # any other full run: a hardware preset, defaults below
    python train/finetune_parakeet.py --data data/trainset --preset b300 --epochs 3 --run my_run

What it does
  * starts from the released checkpoint (native TDT loss: the model's own RNNT/TDT loss and decoder)
  * bf16 mixed precision
  * BatchNorm frozen (FastConformer conv modules): eval mode every step + no grads, so small, accent-skewed
    batches can't drift the running statistics the rest of the network was trained against
  * AdamW, lr 5e-5 (2.5e-5 for yappy-0.1-beta), cosine decay to 1e-6 after a linear warm-up
  * dynamic duration batches (lhotse) or classic fixed-size batches (--loader classic)
  * NeMo exp_manager: TensorBoard, top-3 checkpoints by val_wer, auto-resume
  * validation = a list of dev sets: dev.jsonl (all groups; its WER is ``val_wer``, which picks the best
    checkpoint) + every dev_<group>.jsonl the mix wrote (nigerian, spanish, arabic, eastern_european,
    native, conversational (AMI dev meetings), commands), each logged as ``dev_<group>_val_wer``, plus
    ``val_wer_accented_macro`` (mean of the four target accents). A per-group table is printed at every
    validation, so accent gains can be weighed against conversational native WER and commands.
  * checkpoint averaging ("soup"): the mean of the top-K val_wer checkpoints for each K in --soup
    (yappy-0.1-beta: top-3 and top-5); the best of those and the single best checkpoint is exported
  * validates before training (baseline); after training it reloads the BEST val_wer checkpoint (not
    the last step), re-validates it and exports that as <run>_best.nemo + best.json

Outputs: <out>/<run>/.../checkpoints/*.ckpt, <run>_best.nemo, best.json (best + baseline WER per group)
and val_history.json (per-group WER at every validation, rewritten as the run goes). Convert the .nemo with
train/export_mlx.py and train/export_coreml.sh, then re-run yappy-bench on the Mac.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
from pathlib import Path

BASE = "nvidia/parakeet-tdt-0.6b-v3"
VAL_GROUPS = ("nigerian", "spanish", "arabic", "eastern_european", "native", "conversational", "commands")
ACCENTED = ("nigerian", "spanish", "arabic", "eastern_european")

# Seconds of audio per batch (lhotse) / clips per batch (classic). bf16, 0.6B params, clips <= 20 s.
PRESETS = {
    "smoke": {"batch_duration": 240, "batch_size": 8, "num_workers": 4, "devices": 1},
    "a100": {"batch_duration": 900, "batch_size": 32, "num_workers": 8, "devices": -1},
    "b300": {"batch_duration": 2400, "batch_size": 96, "num_workers": 16, "devices": -1},
    # The open release: b300 hardware, a gentler lr (stay close to the base model on native and
    # conversational speech), BatchNorm frozen (always), top-3 and top-5 checkpoint averages tried.
    "yappy-0.1-beta": {"batch_duration": 2400, "batch_size": 96, "num_workers": 16, "devices": -1,
                       "lr": 2.5e-5, "soup": [3, 5], "run": "yappy-0.1-beta"},
}
# Used when neither the command line nor the preset sets them.
DEFAULTS = {"lr": 5e-5, "soup": [5], "run": "yappy-0.1-beta"}


def parse_args() -> argparse.Namespace:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data", type=Path, required=True, help="folder with train.jsonl and dev.jsonl (yappy.trainset mix)")
    ap.add_argument("--init", default=BASE, help="HF model name or a local .nemo to start from")
    ap.add_argument("--out", type=Path, default=Path("runs"))
    ap.add_argument("--run", default=None, help="run / export name (default: yappy-0.1-beta)")
    ap.add_argument("--preset", choices=PRESETS, default="a100")
    ap.add_argument("--smoke", action="store_true", help="tiny dry run: 2k clips, 60 steps, preset 'smoke'")
    ap.add_argument("--loader", choices=["lhotse", "classic"], default="lhotse")
    ap.add_argument("--lr", type=float, default=None, help="peak lr (default 5e-5; 2.5e-5 in yappy-0.1-beta)")
    ap.add_argument("--min-lr", type=float, default=1e-6)
    ap.add_argument("--weight-decay", type=float, default=1e-3)
    ap.add_argument("--warmup-frac", type=float, default=0.05)
    ap.add_argument("--epochs", type=float, default=3.0, help="passes over train.jsonl (sets max steps)")
    ap.add_argument("--max-steps", type=int, default=0, help="overrides --epochs")
    ap.add_argument("--val-every", type=int, default=0, help="validate/checkpoint every N steps (default: ~10/run)")
    ap.add_argument("--batch-duration", type=float, default=0)
    ap.add_argument("--batch-size", type=int, default=0)
    ap.add_argument("--grad-accum", type=int, default=1)
    ap.add_argument("--max-duration", type=float, default=20.0)
    ap.add_argument("--freeze-encoder-layers", type=int, default=0,
                    help="also freeze the first N conformer layers (0 = train the whole model)")
    ap.add_argument("--no-spec-augment", action="store_true")
    ap.add_argument("--wandb", default="", help="W&B project name (optional)")
    ap.add_argument("--seed", type=int, default=1234)
    ap.add_argument("--soup", type=int, nargs="+", default=None,
                    help="also try the weight average of the top-K val_wer checkpoints, for each K given "
                         "(e.g. 3 5); one is exported only if it validates better than the single best "
                         "checkpoint (0 or 1 = off; default 5, yappy-0.1-beta: 3 5)")
    return resolve(ap.parse_args())


def resolve(a: argparse.Namespace) -> argparse.Namespace:
    """Fill unset options: command line, then the preset, then DEFAULTS."""
    if a.smoke:
        a.preset = "smoke"
    for k, v in {**DEFAULTS, **PRESETS[a.preset]}.items():
        if not getattr(a, k, None):
            setattr(a, k, v)
    a.soup = sorted({k for k in a.soup if k > 1})
    if a.smoke:
        a.run += "_smoke"
    return a


def read_manifest(path: Path) -> list[dict]:
    return [json.loads(l) for l in path.read_text().splitlines() if l.strip()]


def write_subset(src: Path, dst: Path, n: int, seed: int) -> Path:
    rows = read_manifest(src)
    random.Random(seed).shuffle(rows)
    # Keep paths valid: they are relative to the source manifest's folder.
    base = src.parent.resolve()
    with dst.open("w") as fh:
        for r in rows[:n]:
            p = Path(r["audio_filepath"])
            fh.write(json.dumps({**r, "audio_filepath": str(p if p.is_absolute() else base / p)}) + "\n")
    return dst


def check_manifests(*paths: Path) -> None:
    from yappy.trainset.manifest import assert_no_edacc  # the same EdAcc rule the manifest writers apply

    for p in paths:
        rows = read_manifest(p)
        assert_no_edacc(rows)
        for r in rows[:200]:
            for k in ("audio_filepath", "text", "duration"):
                assert k in r, f"{p}: row without {k}"
            ap = Path(r["audio_filepath"])
            ap = ap if ap.is_absolute() else p.parent / ap
            assert ap.exists(), f"{p}: missing audio {ap}"
        print(f"{p}: {len(rows)} rows, {sum(r['duration'] for r in rows) / 3600:.1f} h", flush=True)


def dev_manifests(data: Path, smoke_dir: Path | None, seed: int) -> list[Path]:
    """dev.jsonl first (its WER is ``val_wer``), then each per-group dev set that exists."""
    paths = [data / "dev.jsonl"] + [data / f"dev_{g}.jsonl" for g in VAL_GROUPS if (data / f"dev_{g}.jsonl").exists()]
    if smoke_dir is None:
        return paths
    # Same file names, so NeMo names the metrics the same way as in the full run.
    return [write_subset(p, smoke_dir / p.name, 200 if p.name == "dev.jsonl" else 40, seed) for p in paths]


def ds_config(a, manifest: Path | list[Path], train: bool) -> dict:
    cfg = {
        "manifest_filepath": [str(m) for m in manifest] if isinstance(manifest, list) else str(manifest),
        "sample_rate": 16000,
        "shuffle": train,
        "num_workers": a.num_workers,
        "pin_memory": True,
        "max_duration": a.max_duration if train else 40.0,
        "min_duration": 0.3,
        "trim_silence": False,
        "use_start_end_token": False,
        "is_tarred": False,
    }
    if a.loader == "lhotse":
        cfg |= {"use_lhotse": True, "batch_duration": a.batch_duration if train else a.batch_duration / 2,
                "use_bucketing": train, "num_buckets": 30, "bucket_buffer_size": 20000,
                "shuffle_buffer_size": 10000, "quadratic_duration": 30 if train else None,
                "seed": a.seed}
        if not train:
            cfg["batch_size"] = max(4, a.batch_size // 2)
    else:
        cfg |= {"batch_size": a.batch_size if train else max(4, a.batch_size // 2)}
    return {k: v for k, v in cfg.items() if v is not None}


def main() -> None:
    a = parse_args()

    import lightning.pytorch as pl
    import torch
    from omegaconf import OmegaConf, open_dict

    import nemo.collections.asr as nemo_asr
    from nemo.utils.exp_manager import exp_manager

    pl.seed_everything(a.seed)
    torch.set_float32_matmul_precision("high")

    train_m = a.data / "train.jsonl"
    smoke_dir = None
    if a.smoke:
        smoke_dir = a.out / a.run / "smoke_data"
        smoke_dir.mkdir(parents=True, exist_ok=True)
        train_m = write_subset(train_m, smoke_dir / "train.jsonl", 2000, a.seed)
    dev_ms = dev_manifests(a.data, smoke_dir, a.seed)
    check_manifests(train_m, *dev_ms)
    print(f"validation sets: {[m.stem for m in dev_ms]} (val_wer = {dev_ms[0].stem})", flush=True)

    train_hours = sum(r["duration"] for r in read_manifest(train_m)) / 3600
    steps_per_epoch = max(1, math.ceil(train_hours * 3600 / (a.batch_duration * max(1, torch.cuda.device_count())
                                                             * a.grad_accum)))
    max_steps = 60 if a.smoke else (a.max_steps or int(steps_per_epoch * a.epochs))
    val_every = 30 if a.smoke else (a.val_every or max(200, max_steps // 10))
    warmup = max(10, int(max_steps * a.warmup_frac))
    print(f"train {train_hours:.1f} h, ~{steps_per_epoch} steps/epoch, max_steps {max_steps}, "
          f"validate every {val_every}, warm-up {warmup}", flush=True)

    ngpu = torch.cuda.device_count()
    trainer = pl.Trainer(
        accelerator="gpu",
        devices=a.devices if not a.smoke else 1,
        strategy="ddp" if (a.devices == -1 and ngpu > 1) and not a.smoke else "auto",
        precision="bf16-mixed",
        max_steps=max_steps,
        max_epochs=-1,
        # lhotse dataloaders are iterable: count "epochs" in steps and validate on a step schedule.
        limit_train_batches=val_every if a.loader == "lhotse" else 1.0,
        val_check_interval=val_every if a.loader == "classic" else 1.0,
        check_val_every_n_epoch=None if a.loader == "classic" else 1,
        use_distributed_sampler=a.loader == "classic",
        accumulate_grad_batches=a.grad_accum,
        gradient_clip_val=1.0,
        log_every_n_steps=10,
        num_sanity_val_steps=2 if a.smoke else 0,
        limit_val_batches=10 if a.smoke else 1.0,
        logger=False,  # exp_manager owns logging and checkpointing
        enable_checkpointing=False,
        benchmark=False,
    )

    if a.init.endswith(".nemo"):
        model = nemo_asr.models.ASRModel.restore_from(a.init, map_location="cpu")
    else:
        model = nemo_asr.models.ASRModel.from_pretrained(a.init, map_location="cpu")
    model.set_trainer(trainer)

    train_cfg, dev_cfg = ds_config(a, train_m, True), ds_config(a, dev_ms, False)
    with open_dict(model.cfg):
        model.cfg.train_ds = OmegaConf.create(train_cfg)
        model.cfg.validation_ds = OmegaConf.create(dev_cfg)
        model.cfg.test_ds = None
        if a.no_spec_augment:
            model.cfg.spec_augment = None
        model.cfg.optim = OmegaConf.create({
            "name": "adamw", "lr": a.lr, "betas": [0.9, 0.98], "weight_decay": a.weight_decay,
            "sched": {"name": "CosineAnnealing", "warmup_steps": warmup, "min_lr": a.min_lr,
                      "max_steps": max_steps},
        })
    if a.no_spec_augment:
        model.spec_augmentation = None
    model.setup_training_data(model.cfg.train_ds)
    model.setup_multiple_validation_data(model.cfg.validation_ds)

    frozen = freeze(model, a.freeze_encoder_layers)
    model.setup_optimization(model.cfg.optim)
    trainable = sum(p.numel() for p in model.parameters() if p.requires_grad)
    total = sum(p.numel() for p in model.parameters())
    print(f"trainable {trainable / 1e6:.1f}M / {total / 1e6:.1f}M params; frozen: {frozen}", flush=True)

    log_dir = exp_manager(trainer, OmegaConf.create({
        "exp_dir": str(a.out), "name": a.run,
        "create_tensorboard_logger": True,
        "create_wandb_logger": bool(a.wandb),
        "wandb_logger_kwargs": {"project": a.wandb, "name": a.run} if a.wandb else None,
        "create_checkpoint_callback": True,
        "checkpoint_callback_params": {
            "monitor": "val_wer", "mode": "min", "save_top_k": max([3, *a.soup]), "save_last": True,
            "always_save_nemo": True, "save_best_model": True, "filename": f"{a.run}--{{val_wer:.4f}}-{{step}}",
        },
        "resume_if_exists": not a.smoke, "resume_ignore_no_checkpoint": True,
    }))
    per_group = PerGroupWER(Path(log_dir) / "val_history.json")
    trainer.callbacks += [FreezeBatchNorm(), per_group]

    print("baseline validation (before any update):", flush=True)
    trainer.validate(model)
    baseline = per_group.history[-1]
    trainer.fit(model)

    # Export the BEST checkpoint by val_wer, never the last step.
    best_path, best_wer, best_step = load_best(trainer, model)
    print(f"validating the best checkpoint ({best_path}):", flush=True)
    trainer.validate(model)
    final_groups = per_group.history[-1]
    final = float(final_groups["val_wer"])
    if abs(final - best_wer) > 0.005:
        print(f"WARNING: re-validated val_wer {final:.4f} != checkpoint's {best_wer:.4f}; check the reload",
              flush=True)

    # Checkpoint averaging ("soup"): free at inference time; kept only if it validates better.
    selected, soups = "best_checkpoint", []
    ranked = top_checkpoints(trainer, max(a.soup)) if a.soup else []
    best_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()} if len(ranked) > 1 else None
    winner = None
    for k in a.soup:
        paths = ranked[:k]
        if len(paths) < k:
            print(f"only {len(paths)} checkpoints on disk: skipping the top-{k} average", flush=True)
            continue
        model.load_state_dict(average_checkpoints(paths), strict=True)
        print(f"validating the average of the top {k} checkpoints:", flush=True)
        trainer.validate(model)
        groups = per_group.history[-1]
        soups.append({"k": k, "checkpoints": paths, "val_wer": float(groups["val_wer"]), "groups": groups})
    if soups:
        winner = pick_soup(soups, final)
        if winner is not None:
            selected, final_groups, final = f"soup_top{winner['k']}", winner["groups"], winner["val_wer"]
            model.load_state_dict(average_checkpoints(winner["checkpoints"]), strict=True)
        else:
            model.load_state_dict(best_state, strict=True)
        print(f"soups {[(s['k'], round(s['val_wer'], 4)) for s in soups]} vs best checkpoint {best_wer:.4f}: "
              f"exporting {selected}", flush=True)
    soup = winner

    nemo_path = Path(log_dir) / f"{a.run}_best.nemo"
    if trainer.is_global_zero:
        model.save_to(str(nemo_path))
        (Path(log_dir) / "best.json").write_text(json.dumps({
            "nemo": str(nemo_path), "checkpoint": best_path, "step": best_step,
            "val_wer": final, "val_wer_at_checkpoint": best_wer, "selected": selected, "soup": soup, "soups": soups,
            "lr": a.lr, "preset": a.preset,
            "best": final_groups, "baseline": baseline,
        }, indent=1))
        (Path(log_dir) / "val_history.json").write_text(json.dumps(per_group.history, indent=1))
        print(f"saved {nemo_path} (best val_wer {final:.4f} at step {best_step})", flush=True)
        print(format_groups({"baseline": baseline, "best": final_groups}), flush=True)
        if a.smoke:
            smoke_checks(model, dev_ms[0], nemo_path)
    trainer.strategy.barrier()


def pick_soup(soups: list[dict], best_wer: float) -> dict | None:
    """The averaged model to export: lowest val_wer, and only if it beats the single best checkpoint."""
    top = min(soups, key=lambda s: (s["val_wer"], s["k"]), default=None)
    return top if top is not None and top["val_wer"] < best_wer else None


def load_best(trainer, model) -> tuple[str, float, int | None]:
    """Load the top val_wer checkpoint's weights into ``model``; returns (path, val_wer, step)."""
    import re

    import torch
    from lightning.pytorch.callbacks import ModelCheckpoint

    cb = next((c for c in trainer.callbacks if isinstance(c, ModelCheckpoint) and c.monitor == "val_wer"), None)
    if cb is None or not cb.best_model_path or cb.best_model_score is None:
        raise RuntimeError("no best val_wer checkpoint was saved; did validation run during fit?")
    ckpt = torch.load(cb.best_model_path, map_location="cpu", weights_only=False)
    model.load_state_dict(ckpt["state_dict"], strict=True)
    step = ckpt.get("global_step")
    if step is None and (m := re.search(r"step=(\d+)", cb.best_model_path)):
        step = int(m.group(1))
    return cb.best_model_path, float(cb.best_model_score), step


def top_checkpoints(trainer, k: int) -> list[str]:
    """Paths of the k best val_wer checkpoints, best first."""
    from lightning.pytorch.callbacks import ModelCheckpoint

    import re

    cb = next((c for c in trainer.callbacks if isinstance(c, ModelCheckpoint) and c.monitor == "val_wer"), None)
    if cb is None:
        return []
    # best_k_models is not trustworthy after fit with NeMo 2.7 + lightning 2.4: it can be empty, or
    # restored from the best checkpoint's own callback state (tier1_v1: the soup missed the two later
    # top-5 files). The top-k files on disk are the truth; rank them by the val_wer in their names
    # ("-last" duplicates another checkpoint), preferring the exact score when the callback has one.
    score: dict[str, float] = {}
    if cb.dirpath:
        for p in Path(cb.dirpath).glob("*.ckpt"):
            m = re.search(r"val_wer=([0-9.]+)-step=\d+\.ckpt$", p.name)
            if m and not p.name.endswith("-last.ckpt"):
                score[str(p.resolve())] = float(m.group(1))
    for p, s in cb.best_k_models.items():
        if Path(p).exists() and not str(p).endswith("-last.ckpt"):
            score[str(Path(p).resolve())] = float(s)
    return [p for p, _ in sorted(score.items(), key=lambda kv: (kv[1], kv[0]))[:k]]


def average_checkpoints(paths: list[str]) -> dict:
    """Element-wise mean of the floating-point weights (in float64, cast back); other buffers from the first."""
    import torch

    acc, dtypes = None, {}
    for p in paths:
        sd = torch.load(p, map_location="cpu", weights_only=False)
        sd = sd.get("state_dict", sd)
        if acc is None:
            dtypes = {k: v.dtype for k, v in sd.items()}
            acc = {k: v.double() if v.is_floating_point() else v.clone() for k, v in sd.items()}
        else:
            if sd.keys() != acc.keys():
                raise ValueError(f"{p}: state_dict keys differ from {paths[0]}")
            for k, v in sd.items():
                if v.is_floating_point():
                    acc[k] += v.double()
        del sd
    return {k: (v / len(paths)).to(dtypes[k]) if v.is_floating_point() else v for k, v in acc.items()}


def freeze(model, n_layers: int) -> list[str]:
    import torch

    out = []
    bns = [m for m in model.modules() if isinstance(m, torch.nn.modules.batchnorm._BatchNorm)]
    for m in bns:
        for p in m.parameters():
            p.requires_grad_(False)
    out.append(f"{len(bns)} BatchNorm")
    if n_layers:
        for layer in model.encoder.layers[:n_layers]:
            for p in layer.parameters():
                p.requires_grad_(False)
        for p in model.encoder.pre_encode.parameters():
            p.requires_grad_(False)
        out.append(f"pre-encode + first {n_layers} conformer layers")
    return out


def _bn_eval(module) -> None:
    import torch

    for m in module.modules():
        if isinstance(m, torch.nn.modules.batchnorm._BatchNorm):
            m.eval()


try:
    import lightning.pytorch as _pl

    class FreezeBatchNorm(_pl.Callback):
        """Keep BatchNorm in eval mode (fixed running stats); Lightning flips modules back to train each epoch."""

        def on_train_epoch_start(self, trainer, pl_module):
            _bn_eval(pl_module)

        def on_train_batch_start(self, trainer, pl_module, batch, batch_idx):
            _bn_eval(pl_module)
    class PerGroupWER(_pl.Callback):
        """After each validation: per-group WER table + ``val_wer_accented_macro`` to the logger.

        Runs in on_validation_end, after NeMo has logged every dataloader's metrics
        (``dev_<group>_val_wer``); it only reads and reports, so checkpoint selection stays on val_wer.
        With ``path``, the history is rewritten after every validation, so ``train/curves.py`` can read
        the curves while the run is still going.
        """

        def __init__(self, path: Path | None = None):
            self.history: list[dict] = []
            self.path = path

        def on_validation_end(self, trainer, pl_module):
            if trainer.sanity_checking:
                return
            row = {"step": int(trainer.global_step), **group_wers(trainer.callback_metrics)}
            self.history.append(row)
            if trainer.is_global_zero:
                if trainer.logger is not None and "accented_macro" in row:
                    trainer.logger.log_metrics({"val_wer_accented_macro": row["accented_macro"]},
                                               step=trainer.global_step)
                print(format_groups({f"step {row['step']}": row}), flush=True)
                if self.path is not None:
                    tmp = self.path.with_suffix(".tmp")
                    tmp.write_text(json.dumps(self.history, indent=1))
                    tmp.replace(self.path)
except ImportError:  # lets --help work without NeMo installed
    FreezeBatchNorm = PerGroupWER = None  # type: ignore[assignment,misc]


def group_wers(metrics) -> dict:
    """Pull val_wer and dev_<group>_val_wer out of Lightning's metrics (tolerates a /dataloader_idx_N suffix)."""
    out: dict = {}
    for k, v in metrics.items():
        name = k.split("/")[0]
        if not name.endswith("val_wer"):
            continue
        v = float(v)
        if name == "val_wer":
            out["val_wer"] = v
        for g in VAL_GROUPS:
            if name == f"dev_{g}_val_wer":
                out[g] = v
    acc = [out[g] for g in ACCENTED if g in out]
    if acc:
        out["accented_macro"] = sum(acc) / len(acc)
    return out


def format_groups(rows: dict[str, dict]) -> str:
    cols = ["val_wer", *VAL_GROUPS, "accented_macro"]
    cols = [c for c in cols if any(c in r for r in rows.values())]
    lines = ["| | " + " | ".join(cols) + " |", "|---" * (len(cols) + 1) + "|"]
    for name, r in rows.items():
        lines.append(f"| {name} | " + " | ".join(f"{r[c]:.2%}" if c in r else "-" for c in cols) + " |")
    return "\n".join(lines)


def smoke_checks(model, dev_m: Path, nemo_path: Path) -> None:
    """Things the full run depends on: transcription works, BN stats untouched, the .nemo reloads."""
    import torch

    import nemo.collections.asr as nemo_asr

    rows = read_manifest(dev_m)[:5]
    model.eval()
    with torch.inference_mode():
        hyps = model.transcribe([r["audio_filepath"] for r in rows], batch_size=5)
    hyps = [h.text if hasattr(h, "text") else h for h in (hyps[0] if isinstance(hyps, tuple) else hyps)]
    for r, h in zip(rows, hyps):
        print(f"  ref: {r['text']}\n  hyp: {h}", flush=True)
    reloaded = nemo_asr.models.ASRModel.restore_from(str(nemo_path), map_location="cpu")
    assert sum(p.numel() for p in reloaded.parameters()) == sum(p.numel() for p in model.parameters())
    print("smoke OK: trained, validated, checkpointed, transcribed, reloaded. Next: export_mlx.py on the .nemo",
          flush=True)


if __name__ == "__main__":
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
    # torch >= 2.6 loads with weights_only=True by default; NeMo 2.7's checkpoint callback reloads the
    # best .ckpt (which holds omegaconf DictConfig) without opting out, so the run dies at the first
    # checkpoint (seen with torch 2.14). Every checkpoint loaded here is one this run just wrote.
    os.environ.setdefault("TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD", "1")
    main()
