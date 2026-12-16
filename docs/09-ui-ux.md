# 9. UI, UX and 3D

Goal: **the best-looking and easiest driving display possible**, using 3D where it makes the scene
more realistic and quicker to understand. Beauty never costs safety: everything is readable in under
a second, and the display needs no touch while driving.

## 9.1 Principles

1. **Glance, don't read.** One look (< 1 s) must answer: *is anything dangerous, and where?*
   Icons, colour and position first; at most 2–3 words of text.
2. **Calm by default, loud only when it matters.** Normal driving looks quiet and elegant. The
   display only changes strongly for Warning and Critical alerts.
3. **Space tells direction.** A hazard on the right lights up the right side of the screen and the
   voice/tone comes from the right speaker where the audio route allows it.
4. **One colour meaning everywhere.** Same colour = same severity on iPhone, iPad, 3D scene, map and
   alerts.
5. **Zero touch while moving.** Starts and switches views automatically; settings are only reachable
   when parked.
6. **Day and night.** Automatic dark/bright themes from ambient light and time of day; night theme
   avoids bright areas that dazzle the driver.
7. **Honest.** Low-confidence detections look different (fainter, dashed), so the display never
   pretends to be surer than it is.

## 9.2 Colour and severity

| Level | Colour (dark theme) | Use |
|---|---|---|
| Neutral | soft white / grey | ordinary objects, road, HUD |
| Info | cool blue | signs, speed limit, lanes |
| Ok / own path | teal-green | ego path corridor when clear |
| Caution | amber | object closing in, pedestrian near the road |
| Warning | orange | short headway, cut-in, likely crossing |
| Critical | red + pulse | brake now, child entering road |

Exact values are design tokens in `DriveUI` (checked for contrast in both themes).

## 9.3 The three views

### A. AR view — the real camera image, enhanced
Live video with graphics placed *in* the scene in correct perspective, not flat boxes:
- **3D boxes standing on the road** under each vehicle, with distance and closing speed.
- **Ego path ribbon** painted on the road ahead, coloured by risk, bending with the steering.
- **Lane lines** re-drawn over the real ones; crosswalks highlighted.
- **Distance marks** on the road (10 / 20 / 40 m), fading with speed.
- **Pedestrians**: soft outline plus a predicted-path arrow when likely to cross; children marked.
- **Signs**: small floating tag next to the real sign, then docked into the HUD.

### B. 3D scene view — a "digital twin" of the road
A clean, stylised 3D rendering of the surroundings, seen from slightly behind and above the car
(like modern car dashboards):
- Your car (Mazda-like stylised model, per car profile) on a 3D road with lanes.
- Other road users as stylised 3D models (car, van, truck, bus, tram, motorbike, bicycle, scooter,
  adult, child, animal) at their estimated positions, smoothly animated.
- Predicted paths as translucent ribbons; time-to-collision rings on the road.
- Camera moves smoothly: wider and higher at speed, closer in town, zooms toward a hazard on Critical.
- Soft lighting and shadows; time of day changes the scene lighting.
This view is often *easier* than video: it removes clutter and shows only what matters.

### C. Map view
- MapKit with realistic 3D elevation and buildings, heading-up, current speed limit, trail of the
  drive, alert locations marked.
- Small on iPhone, large on iPad.

## 9.4 Layouts

**iPhone (landscape on the mount)**
```
┌─────────────────────────────────────────────────────────┐
│ [50]  62 km/h  ▲NE                          ● 12:41  🌡  │  ← HUD strip (glass material)
│                                                         │
│              AR view (full screen)        ┌───────────┐ │
│                                           │ 3D scene  │ │  ← mini 3D view, can swap with AR
│                                           │  (mini)   │ │
│  ░ edge glow on hazard side ░             └───────────┘ │
│        [ ⚠  Peão à frente  ·  18 m ]                    │  ← alert pill
└─────────────────────────────────────────────────────────┘
```

Recorder rules (from the first run on a real iPhone, where a landscape screen is only ~440 pt high):
panels are independent layers pinned to the edges, never one tall stack; the right edge is reserved for
sound, record and options, always on screen; the phone shows one small panel (3D view or map); while
recording, the aiming guides are hidden and only status that needs attention is shown.

**iPad Pro 11" (M5 milestone)**
```
┌─────────────────────────────────────────────────────────────┐
│ HUD: speed limit · speed · heading · time · car status (OBD) │
├──────────────────────────────────────┬──────────────────────┤
│                                      │   AR video           │
│        3D scene view (main)          ├──────────────────────┤
│                                      │   3D map             │
├──────────────────────────────────────┴──────────────────────┤
│ alert rail: current + recent alerts                          │
└─────────────────────────────────────────────────────────────┘
```

Parked screens (recorder, sessions, calibration, settings, trip summary) use normal iOS navigation
and can be richer: e.g. calibration shows a 3D model of the car with the phone position on the
windshield; trip summary shows the route on a 3D map with alert markers. The trip summary opens
when a recording stops and from each drive in Sessions: figures (distance, time, average and top
speed), alert counts by level, and the key moments (Warning and above, and hard braking ≥ 0.3 g),
those less than 4 s apart taken as one; tapping one flies the map to it, its play button opens the
replay 5 s before it.

## 9.5 Alerts

- **Edge glow** on the side of the hazard, in its severity colour; pulses only when Critical.
- **Alert pill** at the bottom: icon + 2–3 words + distance (pt-PT, e.g. "Criança · 12 m"). Text
  colour per level and theme for ≥ 4.5 : 1 contrast (`DriveTheme.textOn`); distance only, no
  seconds-to-collision.
- **In-scene highlight**: the object itself glows in AR and 3D views.
- **Sound**: Info and Caution silent; Warning two tones then a 1–3 word pt-PT phrase naming what to
  look at (`HazardKind.speech`: "Peão", "Ciclista", "Sinal vermelho"; speeding is tones only);
  Critical three faster, higher tones and the voice ("Trave!"), cutting off any speech in progress.
  Other audio is ducked meanwhile. Stereo panning by side where supported (not yet).
- **Mute** silences everything except Critical, for the current drive only. The recorder warns when
  the media volume is below 30 % (an app can't set it). The iPad never sounds.
- **Automatic start**: the recorder's Auto button; a chip says what it waits for (mount, charger,
  driving off) and counts down when parked. The trip summary opens when it stops.
- **Day/night**: the phone switches theme from the camera's exposure; the iPad follows the phone.
- **Smooth in, firm out**: alerts animate in fast (< 100 ms) and leave gently, never flicker.

## 9.6 Visual language

- Current Apple design language (Liquid Glass materials) for panels over video, so the road shows
  through.
- SF Pro (rounded numerals for speed), SF Symbols for icons; custom symbols for Portuguese signs
  rendered as real sign artwork.
- Motion: spring animations, values interpolated so numbers and objects never jump.
- Haptics are not used (phone is on the mount).

## 9.7 Technology

| Need | Technology |
|---|---|
| 2D UI, HUD, panels | SwiftUI |
| 3D scene view, AR overlay layer, 3D calibration | **RealityKit** (`RealityView`, non-AR camera mode) |
| AR overlay projection | Virtual camera matched to the real camera's intrinsics and tilt, so 3D objects line up with the video |
| Fallback / fine 2D overlays | SwiftUI `Canvas`, Metal if profiling demands |
| 3D map | MapKit (SwiftUI `Map` with realistic elevation) |
| 3D models | USDZ, stylised low-poly, made in Reality Composer Pro / Blender (free models are fine for personal use) |
| Animations | SwiftUI springs; RealityKit entity animation with interpolation between track updates |

SceneKit is not used (Apple has moved 3D on iOS to RealityKit).

## 9.8 Performance budget

The UI must never slow perception down:
- UI target 60 fps. As the device warms (`SceneQuality`, M6), the 3D scene goes to **reduced** at
  "fair": the simple built car instead of the bought model (the heaviest mesh), path arrows only on
  road users being alerted on, and at most 8 objects (every alerted one and the lead first, then the
  nearest). On the phone the small 3D and map panels pause at "serious" (the full-screen 3D view stays,
  reduced); the iPad follows its own heat and keeps the 3D scene, reduced. The scene has no
  shadow-casting lights, and SwiftUI's `RealityView` has no frame-rate setting, so those two levers
  from the first plan don't apply.
- Measured together with perception in M1, M2 and M6 (the saving on the phone is still to measure).

## 9.9 Design process

1. **Design system first (M0)**: colours, type, spacing, materials, components as SwiftUI code with
   Xcode Previews, so every screen is consistent.
2. **Every screen is designed against real recorded drives** in Replay mode, in the Simulator and on
   the device, in day and night footage.
3. **Review loop per milestone**: screenshots and short screen recordings for your feedback before
   the milestone closes.
4. Optional: quick mock-ups as images before building a big screen, when a layout choice is unclear.
