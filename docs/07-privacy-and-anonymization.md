# 7. Privacy and anonymization

Recordings of public roads contain faces and number plates of other people. Raw recordings stay on
the owner's phone and Mac and are never uploaded or shared; anything reused (datasets, training
crops, material to show others) is blurred first.

## 7.1 What is and isn't stored

| Data | Stored? | Blurred? |
|---|---|---|
| Live view on iPhone / iPad | Not stored | No (only shown) |
| Recorded sessions (video) | Yes, on the phone and the owner's Mac only | Raw; a blurred copy is made with `ida-anonymize` before any reuse |
| Frames and crops for datasets | Yes | Yes: from anonymised sessions, or plates blurred in each crop (`ida-brakelamp --blur-plates`) |
| Review clips (`ida-label`) | Yes, `data/review`, git-ignored | No: raw, served only on `127.0.0.1`, never published |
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
   • writes a new session folder (default data/anonymized/) with the blurred video and
     meta.json "anonymization": {"status": "anonymized", …} + detector versions;
     the input session is never modified
```

Later (M6) the same anonymizer can run on the iPhone while it is charging, so raw video never needs
to leave the phone.

## 7.3 Quality control

- Checked on 200 frames of a real drive (12 Dec 2026): faces pass; plates were missed in 4 of 130
  vehicle frames (a city bus, a white van, a scooter). Listed in the device test backlog.
- Planned: fine-tune the plate model on Portuguese plates (white with the blue EU band and yellow
  side band) from our own frames.

## 7.4 Rules for the code

- Only sessions whose `meta.anonymization.status` is `anonymized` (or `not_applicable`, for
  synthetic drives) can be used by dataset builders (`load_for_dataset` in `ida_ml.session`).
- No recordings, frames or logs are ever uploaded to external services.
- `data/` is git-ignored.
