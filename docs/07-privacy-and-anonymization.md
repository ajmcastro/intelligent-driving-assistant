# 7. Privacy and anonymization

Recordings of public roads contain faces and number plates of other people. Even for personal use,
recordings are blurred automatically before they are kept or used for training.

## 7.1 What is and isn't stored

| Data | Stored? | Blurred? |
|---|---|---|
| Live view on iPhone / iPad | Not stored | No (only shown) |
| Recorded sessions (video) | Yes | **Yes**, faces and number plates |
| Frames extracted for datasets | Yes | Yes (extracted only from anonymised video) |
| Alert clips for review | Yes | Yes |
| Location / motion / OBD logs | Yes | Not blurred; kept local, never uploaded anywhere |

## 7.2 Flow

```
iPhone records raw session (stays on the iPhone, marked "raw")
        │  export to Mac (Finder / Files)
        ▼
ida-anonymize (macOS)
   • faces: Apple Vision face detection, on the whole frame and on 6 overlapping tiles
     (on the whole 1920x1080 frame it misses faces under ~40 px)
   • heads: the top of every "person" box from the app's object detector, so faces turned
     away, small or motion-blurred are covered too
   • number plates: plate detector (Core ML), whole frame and the same tiles
   • boxes expanded by a margin, strong blur/pixelation
   • temporal hold: a blurred region stays blurred for a few frames after a missed
     detection, so a single missed frame does not leak a face or plate
   • writes video.mov (anonymised) and meta.json "anonymized": true + detector versions
        │
        ▼
Raw video deleted (on the Mac immediately; on the iPhone after confirming the export)
```

Later (M6) the same anonymizer can run on the iPhone while it is charging, so raw video never needs
to leave the phone.

## 7.3 Quality control

- Each anonymised session gets a contact sheet of random frames with faces/plates for quick review.
- Missed detections found in review are added to the plate/face training data.
- Number-plate model fine-tuned on Portuguese plates (white plate with blue EU band and yellow side
  band) using our own frames.

## 7.4 Rules for the code

- Only sessions with `"anonymized": true` can be used by dataset builders (enforced in
  `ida_ml.session`).
- No recordings, frames or logs are ever uploaded to external services.
- `data/` is git-ignored.
