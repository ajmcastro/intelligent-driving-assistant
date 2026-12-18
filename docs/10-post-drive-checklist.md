# Long-drive checklist

What to do before and after the 1-hour winter drive that closes M6, and what counts as a pass. The
pass conditions are M6's "Done when" in the [roadmap](04-roadmap.md). The same steps work for any long
drive (the summer drive in the [device backlog](04-roadmap.md#device-test-backlog), for example).

## Before the drive

### Both devices

- [ ] Install the current build on the iPhone and the iPad from Xcode. The home screen shows the commit:
  it should match `git log -1` (no `+`, so nothing uncommitted went in). Builds made with a free Apple
  account stop opening after 7 days: if the app won't open on the day, install it again.
- [ ] After installing, press **Stop** in Xcode, unplug, and open IDA **from the home screen**. Run from Xcode, the
  app can freeze for 6–9 s at the first recording (18 Dec). Then make a 20 s test recording on the iPhone.
- [ ] Wi-Fi and Bluetooth on, on both. They needn't be joined to a network: the iPad finds the iPhone
  over peer-to-peer Wi-Fi, with no router.
- [ ] The first time IDA opens, iOS asks to find devices on the local network: **Allow** on both. If it
  was refused: Settings › Privacy & Security › Local Network › IDA.

### iPhone: records and analyses

- [ ] In its mount on the windshield, landscape, with the top edge to the **left** (USB-C on the right),
  and **on the charger** for the whole drive: the drive tests charging and recording at the same time.
- [ ] Low Power Mode off; volume up, so the alert voice is heard over the road.
- [ ] Enough free space: the 41-min drive on 12 Dec took 3.1 GB, so allow about 5 GB an hour (10 GB for a
  2-hour trip). The recorder shows the free space.
- [ ] Pick the right car on the home screen (the mount angle carries over from the last drive in that car).
- [ ] **Auto off.** M6 needs one recording of at least an hour, and Auto stops a recording by itself after
  3 min standing still, 15 s after the charger is cut while stopped, or 10 s off the mount: a long queue
  or a fuel stop would split the drive.
  - Where: tap **Record a drive** on the home screen. In the recorder, the column of round buttons on the
    right edge has, from the top: the speaker (alert sounds), then **Auto** (a round button with an "A"
    in a circular arrow). Its small dot is **green when Auto is on, grey when off**; tap it to switch.
    While Auto is on, the status panel at the bottom left starts with a line "Auto · …".
  - The setting is kept between launches, so check the dot each time.
  - Open IDA by hand, not with the "Start drive" shortcut or a Bluetooth automation: those turn Auto on
    for that drive whatever the button says.
  - Test Auto on a different drive (an M5 check in the device backlog).
- [ ] Tap the big red record button before moving off. Then **don't touch the phone until you park**, not
  even to swap the camera and 3D panels (that check belongs on another drive; a stall here fails M6).

### iPad: shows the drive

- [ ] Open IDA and tap **Show the iPhone's drive** on the home screen. (The switch below it, **Open it when
  IDA starts**, skips this tap next time.) The display says "Open IDA on the iPhone…" until it finds the
  phone; then the picture comes by itself, as the iPhone offers the drive as soon as IDA is open on it.
- [ ] Place it where it **doesn't block the view of the road** (low on the dashboard or in a vent holder),
  facing you. It stays awake by itself while showing the drive; on a charger if there's a second one.
- [ ] The corner shows the delay in ms: the M5 check is under 250 ms. Read it only when stopped.
- [ ] Reconnect check (M5), parked: switch away from IDA on the iPad and back, or turn its Wi-Fi off and
  on; the picture should return within 5 s.

Having the iPad connected makes the iPhone encode video for it, so a little more heat: that is how IDA
will be used, so it is the right set-up for the test.

### At the end

- [ ] Park, then stop the recording by hand (the red button). The trip summary that follows is an M5 check:
  does it match the drive?
- [ ] Jot down: about when the phone felt hot, whether the alert voice was loud enough, the iPad delay
  you saw, and the time of any alert you didn't understand or moment you expected one.

## Copy it to the Mac

With the phone connected by cable: **Finder → iPhone → Files → IDA**. Drag both of these into the repo:

- `Sessions/<drive>` → `data/sessions/`
- `Diagnostics` → `data/diagnostics/<date>/` (git-ignored like the rest of `data/`)

The raw drive shows faces and plates, so it stays on the Mac (see
[Privacy](07-privacy-and-anonymization.md)).

## Checks

Run from `Packages/DriveKit`. `<drive>` is the session folder name, for example `2026-12-22T10-05-00_cx5`.

### 1. Did the pipeline keep going? (M6 "Done when", first point)

```bash
swift run -c release ida-replay check ../../data/sessions/<drive>
```

Pass:

- **No `perf log stops for N s` warning.** The perf log is written once a second while the detector
  runs, so a hole means the app or the pipeline stopped (a camera freeze shows up the same way).
- **No `Detection below 75 % of its target` warning.** The target already allows for heat: 20 a second
  when cool, 15 when "serious". Running at 15 while hot is the plan, not a failure.
- **No `Memory grew` or `Only N MB left` warning.** Memory may rise in the first 20 min, then must grow less
  than 50 MB to minute 60 (first to last row from 20 min on). In the Simulator soak (17 Dec) it rose for
  about 20 min and settled around 600 MB. "left MB" is the room under iOS's limit for the app.
- **The drive lasted at least 60 min** (Duration line), in one session.
- **Video and `frames.jsonl` have the same frame count**, with few camera drops (7 in 41 min on 12 Dec).
  An hour of video is past 4 GB: it must also play to the end in QuickTime.
- **Thermal**: note when it reached "serious" (10–16 min on the December drives) and whether it ever
  reached "critical". "Critical" isn't a failure, but write it down.

Then open `data/diagnostics/<date>/events.jsonl`, or **Device › Diagnostics** in the app. Pass: no
`stall` entry and no `memory` entry during the drive. A crash or hang shows up there the day after, as a
MetricKit report.

### 2. What did the drive show?

```bash
swift run ida-replay summary ../../data/sessions/<drive>
```

Distance, speeds, the alerts it gave and hard braking. Check it against what you remember of the drive.
An alert you didn't understand, or a moment you expected one and got none, is worth a note with the
time.

### 3. Replay it with the models

```bash
swift run -c release ida-replay detect ../../data/sessions/<drive> --road --no-video
swift run ida-replay risk ../../data/sessions/<drive> --detections ../../data/detections/<drive> --road ../../data/detections/<drive>
```

`detect` takes about as long as the drive. It writes `data/detections/<drive>` and compares the result
with what the phone saw live: the two should mostly agree.

### 4. Label and report (optional, for the evaluation set)

To add the drive to the evaluation, label its moments, then run the report at every frame and at the
hot rates (M6 "Done when", second and third points):

```bash
cd ../../ml
uv run --extra video ida-label build <drive> --set <name>
uv run ida-label serve <name>        # answer on http://127.0.0.1:8765, then:
uv run ida-label write <name>
uv run ida-label tag <drive> --tags rain   # conditions the sensors can't tell, if any
cd ../Packages/DriveKit
swift run -c release ida-replay report ../../data/sessions --note "1-hour winter drive"
```

Pass: the "Phone, hot" column holds every alert check that the other columns pass, and false alerts per
30 min don't rise against the previous report.

## Afterwards

Tick the M6 item in the roadmap's device backlog, with the numbers: duration, when it reached
"serious", memory at the start and the end, stalls (none, or when and how long), the frame count.
