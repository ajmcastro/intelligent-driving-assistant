"""Small image classifiers for crops (traffic-light state, sign type): data loading, training on the
Mac GPU (MPS) and Core ML export. Shared by ``lights.py`` and ``signs.py``.

Crops live in ``<root>/<split>/<class>/*.png``. The exported model takes an RGB image and returns a
class label plus probabilities, so the app reads it through Vision as a classification request.
"""

from __future__ import annotations

import json
import random
import shutil
from collections import Counter
from dataclasses import dataclass
from pathlib import Path


@dataclass
class TrainConfig:
    classes: list[str]
    size: int
    epochs: int = 20
    batch: int = 256
    lr: float = 3e-3
    width: int = 32  # channels of the first block; doubles twice
    hflip: bool = False  # only when the class doesn't depend on left/right
    description: str = ""
    license: str = ""


def make_net(n_classes: int, width: int = 32):
    import torch.nn as nn

    def block(i, o):
        conv = nn.Conv2d(i, o, 3, padding=1, bias=False)
        return nn.Sequential(conv, nn.BatchNorm2d(o), nn.ReLU(inplace=True))

    w = width
    return nn.Sequential(
        block(3, w), block(w, w), nn.MaxPool2d(2),
        block(w, 2 * w), block(2 * w, 2 * w), nn.MaxPool2d(2),
        block(2 * w, 4 * w), block(4 * w, 4 * w), nn.MaxPool2d(2),
        nn.AdaptiveAvgPool2d(1), nn.Flatten(), nn.Dropout(0.2), nn.Linear(4 * w, n_classes),
    )  # fmt: skip


def load_split(root: Path, split: str, classes: list[str], size: int):
    import numpy as np
    from PIL import Image

    xs, ys = [], []
    for k, cls in enumerate(classes):
        for p in sorted((root / split / cls).glob("*.png")):
            img = Image.open(p).convert("RGB")
            if img.size != (size, size):
                img = img.resize((size, size))
            xs.append(np.asarray(img, dtype=np.uint8))
            ys.append(k)
    if not xs:
        raise SystemExit(f"No crops in {root / split}")
    return np.stack(xs), np.array(ys)


def train_and_export(root: Path, cfg: TrainConfig, target: Path, copy_to: Path | None = None) -> dict:
    import coremltools as ct
    import numpy as np
    import torch
    import torch.nn.functional as fn

    device = "mps" if torch.backends.mps.is_available() else "cpu"
    xtr, ytr = load_split(root, "train", cfg.classes, cfg.size)
    xva, yva = load_split(root, "val", cfg.classes, cfg.size)
    print("train", sorted(Counter(ytr.tolist()).items()), "\nval", sorted(Counter(yva.tolist()).items()))

    def to_t(x):
        return torch.from_numpy(x).permute(0, 3, 1, 2).float() / 255

    xtr_t, ytr_t = to_t(xtr), torch.from_numpy(ytr)
    xva_t, yva_t = to_t(xva).to(device), torch.from_numpy(yva)
    # Balance the loss over classes (rare ones: yellow lights, unusual signs).
    weight = torch.tensor(1 / np.bincount(ytr, minlength=len(cfg.classes)).clip(1), dtype=torch.float32)
    weight = (weight / weight.sum() * len(cfg.classes)).sqrt().to(device)

    net = make_net(len(cfg.classes), cfg.width).to(device)
    opt = torch.optim.AdamW(net.parameters(), lr=cfg.lr, weight_decay=5e-4)
    steps = cfg.epochs * ((len(xtr_t) + cfg.batch - 1) // cfg.batch)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=cfg.lr, total_steps=steps)
    s = cfg.size
    acc: dict[str, float] = {}
    for epoch in range(cfg.epochs):
        net.train()
        perm = torch.randperm(len(xtr_t))
        for b in range(0, len(perm), cfg.batch):
            idx = perm[b : b + cfg.batch]
            x, y = xtr_t[idx].to(device), ytr_t[idx].to(device)
            # Augment: shift/scale jitter, brightness and contrast. Never hue: colour carries the label.
            scale = random.uniform(0.85, 1.15)
            x = fn.interpolate(x, size=max(8, round(s * scale)), mode="bilinear", align_corners=False)
            x = fn.pad(x, [s] * 4)[..., s : 2 * s, s : 2 * s] if scale < 1 else x[..., :s, :s]
            dx, dy = random.randint(-s // 10, s // 10), random.randint(-s // 10, s // 10)
            x = torch.roll(x, shifts=(dy, dx), dims=(2, 3))
            gain = torch.empty(len(x), 1, 1, 1, device=device).uniform_(0.5, 1.5)
            mean = x.mean(dim=(1, 2, 3), keepdim=True)
            contrast = torch.empty(len(x), 1, 1, 1, device=device).uniform_(0.6, 1.4)
            x = ((x - mean) * contrast + mean * gain).clamp(0, 1)
            if cfg.hflip and random.random() < 0.5:
                x = x.flip(3)
            loss = fn.cross_entropy(net(x), y, weight=weight, label_smoothing=0.05)
            opt.zero_grad()
            loss.backward()
            opt.step()
            sched.step()
        net.eval()
        with torch.no_grad():
            pred = torch.cat([net(xva_t[b : b + 1024]).argmax(1).cpu() for b in range(0, len(xva_t), 1024)])
        present = [(k, c) for k, c in enumerate(cfg.classes) if (yva_t == k).any()]
        acc = {c: float((pred[yva_t == k] == k).float().mean()) for k, c in present}
        overall = float((pred == yva_t).float().mean())
        worst = sorted(acc.items(), key=lambda kv: kv[1])[:3]
        print(
            f"epoch {epoch + 1}/{cfg.epochs} loss {loss.item():.3f} acc {overall:.3f} worst {worst}",
            flush=True,
        )

    net = net.cpu().eval()
    traced = torch.jit.trace(net, torch.rand(1, 3, s, s))
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.ImageType(name="image", shape=(1, 3, s, s), scale=1 / 255, color_layout=ct.colorlayout.RGB)
        ],
        classifier_config=ct.ClassifierConfig(cfg.classes),
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
    )
    mlmodel.short_description = cfg.description
    mlmodel.license = cfg.license
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        shutil.rmtree(target)
    mlmodel.save(str(target))
    metrics = {"val_accuracy": overall, "per_class": acc, "epochs": cfg.epochs, "classes": cfg.classes}
    target.with_suffix(".metrics.json").write_text(json.dumps(metrics, indent=2))
    print(f"Core ML classifier written to {target}")
    if copy_to:
        copy_to.parent.mkdir(parents=True, exist_ok=True)
        if copy_to.exists():
            shutil.rmtree(copy_to)
        shutil.copytree(target, copy_to)
        print(f"Copied to {copy_to}")
    return metrics
