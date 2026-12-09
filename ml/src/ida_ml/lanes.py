"""Convert TwinLiteNet (drivable area + lane line segmentation, MIT) to Core ML for the app.

TwinLiteNet is a 0.4 M-parameter ESPNet-style network trained on BDD100K. It takes a 640x360 RGB
image scaled to [0, 1] and returns two 2-class logit maps at full resolution: drivable area and
lane lines. The export wraps it so Core ML returns the class-1 probability of each, as
``drivable`` and ``lanes`` ([1, 360, 640], float16), and takes a plain image input so Vision can
scale the camera frame for us.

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


def export(weights: Path, out_dir: Path) -> Path:
    import coremltools as ct
    import numpy as np
    import torch

    wrapper = build_wrapper(load_model(weights))
    example = torch.rand(1, 3, HEIGHT, WIDTH)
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
    mlmodel.input_description["image"] = f"Road image, {WIDTH}x{HEIGHT} RGB"
    mlmodel.output_description["drivable"] = "P(drivable area) per pixel, [1, 360, 640]"
    mlmodel.output_description["lanes"] = "P(lane line) per pixel, [1, 360, 640]"
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / "twinlitenet.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    mlmodel.save(str(target))
    (out_dir / "twinlitenet.source.txt").write_text(
        "source: https://github.com/chequanghuy/TwinLiteNet (pretrained/best.pth)\n"
        f"license: MIT\ninput: {WIDTH}x{HEIGHT} RGB /255\noutputs: drivable, lanes (class-1 probability)\n"
    )
    return target


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--weights", type=Path, default=DEFAULT_WEIGHTS)
    parser.add_argument("--out", type=Path, default=REPO_ROOT / "models" / "lanes")
    parser.add_argument("--no-app", action="store_true", help="don't copy the model into App/IDA/Models")
    args = parser.parse_args()
    if not args.weights.exists():
        raise SystemExit(f"{args.weights} not found; clone https://github.com/chequanghuy/TwinLiteNet first")
    path = export(args.weights, args.out)
    print(f"Core ML lane segmenter written to {path}")
    if not args.no_app:
        APP_MODEL.parent.mkdir(parents=True, exist_ok=True)
        if APP_MODEL.exists():
            shutil.rmtree(APP_MODEL)
        shutil.copytree(path, APP_MODEL)
        print(f"Copied to {APP_MODEL}")


if __name__ == "__main__":
    main()
