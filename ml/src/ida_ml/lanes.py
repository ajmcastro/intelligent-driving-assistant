"""Convert TwinLiteNet (drivable area + lane line segmentation, MIT) to Core ML for the app.

TwinLiteNet is a 0.4 M-parameter ESPNet-style network trained on BDD100K. It takes a 640x360 RGB
image scaled to [0, 1] and returns two 2-class logit maps at full resolution: drivable area and
lane lines. The export wraps it so Core ML returns the class-1 probability of each, as
``drivable`` and ``lanes`` (float32), and takes a plain image input so Vision can scale the camera
frame for us.

By default the model sees only the bottom 272 rows of the 640x360 image (``--keep-rows``), at the
same scale: about a third less work (4.4 vs 6.7 ms on an M4 Neural Engine). Where the lanes are, its
masks differ from the whole-frame model's less than a 1-pixel shift of the picture changes them.
Keeping only 224 rows lost lines whose far end sits near the crop's top edge (the phone sees lanes
from 42 % of the height down); shrinking the whole image (512x288 and smaller) loses many lane
pixels: the network is sensitive to scale. ``ida.full_height`` in the metadata tells the app where
the rows belong.

Weights: ``pretrained/best.pth`` from https://github.com/chequanghuy/TwinLiteNet (MIT). Clone it
first::

    git clone https://github.com/chequanghuy/TwinLiteNet data/third_party/TwinLiteNet
    uv run --extra export ida-export-lanes

Writes ``models/lanes/twinlitenet.mlpackage`` and copies it to
``App/IDA/Models/IDALaneSegmenter.mlpackage`` (both git-ignored).
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
APP_MODEL = REPO_ROOT / "App" / "IDA" / "Models" / "IDALaneSegmenter.mlpackage"
DEFAULT_WEIGHTS = REPO_ROOT / "data" / "third_party" / "TwinLiteNet" / "pretrained" / "best.pth"
WIDTH, HEIGHT = 640, 360
KEEP_ROWS = 272  # rows 88-360: drops the top quarter (sky); lane lines start near row 150


def load_model(weights: Path):
    import torch

    from ida_ml.third_party.twinlitenet import TwinLiteNet

    state = torch.load(weights, map_location="cpu", weights_only=True)
    # Saved from torch.nn.DataParallel: keys start with "module.".
    state = {k.removeprefix("module."): v for k, v in state.items()}
    model = TwinLiteNet()
    model.load_state_dict(state)
    return model.eval()


def build_wrapper(model):
    import torch

    class Probabilities(torch.nn.Module):
        def __init__(self, net):
            super().__init__()
            self.net = net

        def forward(self, x):
            drivable, lanes = self.net(x)
            return torch.softmax(drivable, dim=1)[:, 1], torch.softmax(lanes, dim=1)[:, 1]

    return Probabilities(model).eval()


def export(
    weights: Path,
    out_dir: Path,
    width: int = WIDTH,
    height: int = HEIGHT,
    name: str = "twinlitenet",
    keep_rows: int | None = KEEP_ROWS,
) -> Path:
    """Export for a ``width`` x ``height`` image, of which the model sees the bottom ``keep_rows``."""
    import coremltools as ct
    import numpy as np
    import torch

    wrapper = build_wrapper(load_model(weights))
    rows = min(keep_rows or height, height)
    if width % 8 or rows % 8:
        raise SystemExit("width and rows must be multiples of 8 (the network downsamples by 8)")
    example = torch.rand(1, 3, rows, width)
    traced = torch.jit.trace(wrapper, example)
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.ImageType(name="image", shape=example.shape, scale=1 / 255.0, color_layout=ct.colorlayout.RGB)
        ],
        outputs=[
            ct.TensorType(name="drivable", dtype=np.float32),
            ct.TensorType(name="lanes", dtype=np.float32),
        ],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
    )
    mlmodel.short_description = "TwinLiteNet: drivable area and lane line probabilities (BDD100K)"
    mlmodel.author = "Che Quang Huy et al. (MIT); converted by ida-export-lanes"
    mlmodel.license = "MIT"
    crop = f": bottom of the frame scaled to {width}x{height}" if rows < height else ""
    mlmodel.input_description["image"] = f"Road image, {width}x{rows} RGB{crop}"
    mlmodel.output_description["drivable"] = f"P(drivable area) per pixel, [1, {rows}, {width}]"
    mlmodel.output_description["lanes"] = f"P(lane line) per pixel, [1, {rows}, {width}]"
    if rows < height:
        mlmodel.user_defined_metadata["ida.full_height"] = str(height)
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / f"{name}.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    mlmodel.save(str(target))
    (out_dir / f"{name}.source.txt").write_text(
        "source: https://github.com/chequanghuy/TwinLiteNet (pretrained/best.pth)\n"
        f"license: MIT\ninput: {width}x{rows} RGB /255 (bottom rows of {width}x{height})\n"
        "outputs: drivable, lanes (class-1 probability)\n"
    )
    return target


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--weights", type=Path, default=DEFAULT_WEIGHTS)
    parser.add_argument("--out", type=Path, default=REPO_ROOT / "models" / "lanes")
    parser.add_argument("--no-app", action="store_true", help="don't copy the model into App/IDA/Models")
    parser.add_argument("--size", default=f"{WIDTH}x{HEIGHT}", help="frame scaled to WxH, multiples of 8")
    parser.add_argument(
        "--keep-rows",
        type=int,
        default=KEEP_ROWS,
        help=f"bottom rows the model sees (default {KEEP_ROWS}; full height = whole frame)",
    )
    parser.add_argument("--name", default="twinlitenet")
    args = parser.parse_args()
    width, height = (int(v) for v in args.size.split("x"))
    if not args.weights.exists():
        raise SystemExit(f"{args.weights} not found; clone https://github.com/chequanghuy/TwinLiteNet first")
    path = export(args.weights, args.out, width, height, args.name, args.keep_rows)
    print(f"Core ML lane segmenter written to {path}")
    if not args.no_app:
        APP_MODEL.parent.mkdir(parents=True, exist_ok=True)
        if APP_MODEL.exists():
            shutil.rmtree(APP_MODEL)
        shutil.copytree(path, APP_MODEL)
        print(f"Copied to {APP_MODEL}")


if __name__ == "__main__":
    main()
