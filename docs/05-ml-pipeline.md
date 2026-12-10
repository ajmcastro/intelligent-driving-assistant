# 5. ML pipeline

All ML work lives in `ml/` (Python, `uv`) and runs on the M4 Max (PyTorch MPS backend, 64 GB RAM).
The output of this pipeline is a set of Core ML `.mlpackage` files plus a manifest the app reads.

## 5.1 Class taxonomy

**Road users (detector)**
`car`, `van`, `truck`, `bus`, `tram`, `motorcycle`, `bicycle`, `e_scooter`, `pedestrian`, `rider`,
`animal_small` (dog, cat), `animal_large` (horse, cow, sheep, boar, deer).

**Attributes (second stage, on crops / tracks)**
- Pedestrian: `child` / `adult`, `vulnerable`, crossing intent probability, body orientation.
- Vehicle: turn signal (left/right/hazard), brake lights, rear vs front view.

**Traffic control**
- `traffic_light` + state (red, amber, green, arrow variants, off).
- `sign_*`: Portuguese RST classes, grouped: speed limits (each value), end of limit, stop, give way,
  no entry, no overtaking, priority road, crosswalk, school/children, town entry/exit, roundabout,
  danger signs, mandatory direction signs. Rare classes merged into `sign_other` at first.

**Road markings (segmentation)**
lane line solid, lane line dashed, zebra crossing, stop line, arrows, road edge.

## 5.2 Datasets

Personal, non-commercial use, so research-only licences are acceptable. Licences are still recorded
per dataset in `ml/datasets.yaml`.

| Dataset | Use |
|---|---|
| COCO | Pretrained starting point (person, vehicles, animals, traffic lights, stop sign) |
| BDD100K | Driving-view detection, lanes, drivable area, day/night/weather variety |
| Cityscapes | European urban scenes, segmentation |
| Mapillary Traffic Sign Dataset | Worldwide signs, many European classes |
| GTSRB / GTSDB | German signs (very similar to Portuguese ones) |
| CULane | Lane lines |
| JAAD, PIE | Pedestrian crossing intent and behaviour |
| **Own Portuguese recordings (M0+)** | Fine-tuning and, most importantly, **testing** |

### Labelling own data
1. Extract frames from anonymised sessions (every N frames + all frames around alerts/events).
2. Auto-label with large "teacher" models run offline on the Mac (e.g. a large YOLO/RT-DETR,
   Grounding DINO for open-vocabulary classes, SAM for masks).
3. Correct in CVAT or Label Studio (Docker, local).
4. Version datasets by content hash; splits by **drive**, never by frame (frames from the same drive
   are near-duplicates and would leak into the test set).

## 5.3 Training on the Mac

- PyTorch with `device="mps"`; Ultralytics supports it for YOLO training.
- Realistic on 64 GB: fine-tuning YOLO11 n/s/m at 640 px, sign classifiers, lane models, small
  temporal models. Full training of large models from scratch is out of reach without a cloud GPU,
  and not needed.
- Configs in `ml/configs/*.yaml`; every run stores config, dataset hash, metrics and exported model.

## 5.4 Export to Core ML

```
PyTorch model → coremltools.convert(...) → .mlpackage (FP16)
             → optional 8-bit palettisation (coremltools.optimize)
             → validate: Python output vs Core ML output on the same images (macOS can run Core ML)
             → models/manifest.json (name, version, input size, classes, thresholds)
```

- Input 640×384 (16:9-friendly) or 640×640 letterboxed; decided by benchmark in M1.
- Detection models include NMS in the Core ML model where possible so Vision returns final boxes.
- Neural Engine usage and per-layer timing checked with Xcode's Core ML performance report on the
  iPhone.

## 5.5 Model list by milestone

| Milestone | Model | Starting point |
|---|---|---|
| M0 | Plate detector (blurring) | Pretrained open plate detector, fine-tuned on Portuguese plates later |
| M1 | Road-user detector v1 | YOLO11s COCO, class subset |
| M2 | Depth | Depth Anything V2 Small (Apple Core ML release) |
| M3 | Road-user detector v2 + signs | Fine-tuned on BDD100K + Mapillary + own data |
| M3 | Sign classifier, traffic-light state, traffic-light arrow | Small CNN on crops |
| M3 | Road markings | YOLO11-seg or UFLDv2 |
| M4 | Child/adult, crossing intent | Gradient boosting / small temporal model on track features |
| M4 | Turn signal / brake light | Temporal classifier on rear-lamp crops |

## 5.6 Evaluation

- **Perception**: mAP and per-class recall on a Portuguese test set, split by condition (day, night,
  rain, town, motorway).
- **Distance**: error vs measured ground truth at 10/20/30/40 m.
- **Alerts** (what matters most): on labelled event clips, recall and warning lead time; false alerts
  per hour on normal drives.
- **On device**: latency per stage, FPS, Neural Engine use, thermal state over a 30-minute run.
- One command (`uv run ida-eval --model-version X`) writes a report per model version.
