"""Compress the app's Core ML models' weights (M6 task 2) and write them to a separate folder.

Palettisation keeps a small table of distinct weight values per tensor (256 for 8 bits) and stores
each weight as an index into it. The network and its inputs and outputs are unchanged, so the app
reads the result the same way (the lane model keeps its Float32 outputs). The file is about half the
size of the FP16 model. On the Neural Engine the table is expanded as the weights are read, so speed
changes little, but less memory is moved, which can save some power and heat. Whether alerts change
is checked with the replay, not assumed::

    uv run --extra export ida-optimize-models                 # → models/optimized/w8
    cd ../Packages/DriveKit
    swift run -c release ida-replay bench ../../App/IDA/Models ../../models/optimized/w8
    # detections with the compressed models, into their own folder, then the report on them:
    W8=../../models/optimized/w8
    swift run -c release ida-replay detect <session> --road $W8 --model $W8/IDAObjectDetector.mlpackage \\
        --no-video --out ../../data/detections-w8/<name>
    swift run -c release ida-replay report ../../data/sessions --detections ../../data/detections-w8 \\
        --models $W8 --note "8-bit palettised"

Nothing here touches App/IDA/Models: copy a folder's models there by hand once the report says
they are as good.
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
APP_MODELS = REPO_ROOT / "App" / "IDA" / "Models"


def folder_bytes(path: Path) -> int:
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file())


def compress(src: Path, dst: Path, nbits: int, mode: str, min_size: int) -> None:
    import coremltools as ct
    import coremltools.optimize.coreml as cto

    model = ct.models.MLModel(str(src), skip_model_load=True)
    spec = model.get_spec()
    # Small tensors (biases, norms) are left as they are: no size to gain, and they matter most.
    op = cto.OpPalettizerConfig(nbits=nbits, mode=mode, weight_threshold=min_size)
    config = cto.OptimizationConfig(global_config=op)
    kind = spec.WhichOneof("Type")
    if kind == "mlProgram":
        out = cto.palettize_weights(model, config)
    elif kind == "pipeline" and spec.pipeline.models[0].WhichOneof("Type") == "mlProgram":
        # The detectors are network → non-maximum suppression: compress the network, keep the rest.
        net = ct.models.MLModel(spec.pipeline.models[0], weights_dir=model.weights_dir, skip_model_load=True)
        small = cto.palettize_weights(net, config)
        spec.pipeline.models[0].CopyFrom(small.get_spec())
        out = ct.models.MLModel(spec, weights_dir=small.weights_dir, skip_model_load=True)
    else:
        raise SystemExit(f"{src.name}: {kind}, not an ML Program; palettisation needs one")
    out.short_description = (model.short_description or "") + f" ({nbits}-bit palettised, {mode})"
    if dst.exists():
        shutil.rmtree(dst)
    out.save(str(dst))


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("models", nargs="*", type=Path, help="mlpackages (default: all in App/IDA/Models)")
    parser.add_argument("--nbits", type=int, choices=[4, 6, 8], default=8)
    parser.add_argument("--mode", choices=["kmeans", "uniform"], default="kmeans")
    parser.add_argument(
        "--min-size", type=int, default=2048, help="leave tensors with fewer weights as they are"
    )
    parser.add_argument("--out", type=Path, help="default models/optimized/w<nbits>")
    args = parser.parse_args()
    models = args.models or sorted(APP_MODELS.glob("*.mlpackage"))
    if not models:
        raise SystemExit(f"No models in {APP_MODELS}")
    out = args.out or REPO_ROOT / "models" / "optimized" / f"w{args.nbits}"
    out.mkdir(parents=True, exist_ok=True)
    print(f"{'model':<22}{'before':>10}{'after':>10}")
    for src in models:
        dst = out / src.name
        compress(src, dst, args.nbits, args.mode, args.min_size)
        before, after = folder_bytes(src) / 1e6, folder_bytes(dst) / 1e6
        print(f"{src.stem:<22}{before:>8.1f}MB{after:>8.1f}MB")
    print(f"Written to {out}")


if __name__ == "__main__":
    main()
