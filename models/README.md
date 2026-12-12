# models/

Exported Core ML models. The contents are git-ignored; each model is rebuilt by a script.

| Path | Made by | Source and licence |
|---|---|---|
| `detector/yolo11s-coco.mlpackage` | `cd ml && uv run --extra export ida-export-detector` | Ultralytics YOLO11s (COCO), **AGPL-3.0**; exported with NMS, 640×384, fp16. Also copied to `App/IDA/Models/IDAObjectDetector.mlpackage` (git-ignored), which the app bundles; rebuild the app after exporting |
| `plates/plate-detector-s.mlpackage` | `cd ml && uv run --extra export ida-export-plates --size s` | YOLOv11 plate detector from Hugging Face `morsetechlab/yolov11-license-plate-detection`, **AGPL-3.0** (fine for personal use; check before any distribution) |
| `lights/light-state.mlpackage` | `cd ml && uv run --extra export ida-train-lights crops`, then `atlas`, `train` (`report` tests it) | Trained on BDD100K (non-commercial) + ATLAS (CC BY-NC-SA 4.0). Also copied to `App/IDA/Models/IDALightState.mlpackage` |
| `lights/light-arrow.mlpackage` | `cd ml && uv run --extra export ida-train-arrows crops`, then `train` (`report` tests it) | Trained on ATLAS (CC BY-NC-SA 4.0). Also copied to `App/IDA/Models/IDALightArrow.mlpackage` |

`ida-anonymize` looks for `plates/plate-detector-s.mlpackage` by default (`--plates <path>` to change,
`--no-plates` to blur faces only). Each export writes `<model-name>.source.txt` next to the model with where the
weights came from.

## Car models (`cars/`)

Bought 3D models of the user's cars (GreatCatalog; licensed to the user, never committed or shared).
`tools/blender/export_car.py` turns each into `App/IDA/CarModels/car-<id>.usdz` (also git-ignored),
which `Scene3D.CarModel` loads in place of the built car. Install Blender (`brew install --cask blender`),
then from the repo root:

```bash
/Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup --disable-autoexec -P tools/blender/export_car.py -- cx5 --out App/IDA/CarModels
```

| Car | Source used | Notes |
|---|---|---|
| `cx5` | `cars/cx5/Scene.blend` | 1.05 M triangles, decimated to 600 k |
| `cx60` | `cars/cx60/export/FBX hi poly.fbx` | the OBJ has no real materials; 2.2 M triangles, decimated to ~790 k |
| `kodiaq` | `cars/kodiaq/Scene.blend` | Škoda Kodiaq RS 2025, same vendor and material names as the CX-5; 470 k triangles with its subdivision modifiers left off (5.7 M with them); wheels hang off empties, so parents are cleared before they are removed; a black panel (`backings`) sits behind the lower grille, since the hollow model showed the ground through it |

The script groups meshes into roles (paint, glass, tyre, ...) by material or object name, and the app
gives each role its own material, so paint colours live in `StylisedCar.paint(for:)`. The `opening` role is
plain unshaded black, for holes such as the panel behind a grille. Add `--preview
<file.png>` to render front and rear checks. The MX-5 and the Pajero have no model and use the built car
(`CarShape.offroader` is the Pajero's square body, from photos in `cars/pajero/`).
