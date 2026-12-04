# 1. Analysis

## 1.1 What the project must do

### Part 1 — Camera-based assistant (iPhone on the windshield)

**Perceive**
- Road users: cars, vans, trucks, buses, trams, motorcycles, bicycles, e-scooters, pedestrians, animals.
- Pedestrian attributes: child vs adult, and whether the person is likely to cross.
- Vertical signs: Portuguese road signs, with the current speed limit kept on screen.
- Horizontal markings: lane lines (solid/dashed), zebra crossings (*passadeiras*), stop lines, arrows.
- Traffic lights and their state.
- Ego vehicle: GPS position, speed, heading, acceleration and braking (from the motion sensors).

**Reason**
- Track every object over time and estimate its distance and relative speed.
- Predict danger: obstacle ahead / need to brake, pedestrian (especially a child) entering the road,
  vehicle cutting in or changing lane, car ahead braking, speeding, approaching a red light or stop
  sign without slowing, lane departure.

**Show**
- Live video with boxes, labels, distances and lane overlay.
- Prioritised alerts: visual and spoken, few and clear.
- Speed, heading, location and current speed limit.

### Part 2 — Car data (OBDLink MX+)
- Read the car's speed, RPM, throttle, engine load, gear and, where the car exposes it, brake and steering.
- Use it to improve the Part 1 features (exact speed, driver reaction, following distance) and add
  trip logs, fault codes and economical-driving feedback.

## 1.2 Feasibility of each requirement

| Requirement | Feasible? | Notes |
|---|---|---|
| Detect cars, trucks, buses, bikes, motorbikes, people | Yes, high quality | Pretrained models already do this well in real time on the Neural Engine. |
| Animals | Yes for common ones | Dogs, cats, horses, cows, sheep are in COCO. Wild animals (boar, deer) need extra data. |
| Child vs adult | Partly | Estimated from real-world height (camera geometry) and body proportions (pose). Works best within ~30 m. |
| Elderly person | **No, not reliably** | No visual cue is reliable at driving distances. Shown instead as "vulnerable pedestrian" (child, slow walker, walking aid when detectable). |
| Pedestrian likely to cross | Yes, as a probability | Position relative to kerb/crossing, body orientation, walking direction and speed, crosswalk nearby. |
| Vehicle changing direction / cut-in | Yes | From lateral motion of the tracked vehicle relative to lanes; turn signals as an extra cue (M4). |
| Obstacle ahead → brake | Yes | Time-to-collision from image scale change, plus distance estimate. This is the core safety feature. |
| Portuguese vertical signs | Yes, needs fine-tuning | Public European datasets plus our own labelled Portuguese recordings. |
| Horizontal markings | Yes for lanes and crosswalks | Worn paint, rain and night reduce quality. |
| Location, heading, speed | Yes | GPS speed lags ~1 s and drops in tunnels; OBD speed fixes this in Part 2. |
| iPad as display | Yes | Direct Wi-Fi link from iPhone to iPad, no router or internet needed. |

## 1.3 Key technical constraints

### LiDAR cannot be used for driving distances
The iPhone LiDAR reaches about 5 m, is designed for indoor scenes, and its infrared signal is
weakened and reflected by the windshield glass. Distance is therefore estimated from the camera:

1. **Road geometry** — with the camera height and tilt known, the bottom of an object's box on the
   road maps to a distance.
2. **Known sizes** — a car is ~1.8 m wide, so its width in pixels gives a distance.
3. **Monocular depth model** — Depth Anything V2 gives a dense relative depth map, scaled using 1 and 2.
4. **Time-to-collision from scale** — how fast an object grows in the image gives time to impact
   *without* knowing distance. This is the most robust signal for braking alerts.

These are fused per object with a Kalman filter. LiDAR may still be logged in M0 for curiosity, but
nothing depends on it.

### ARKit is not used
ARKit world tracking is built for a phone moving in a static room. In a moving car it loses tracking,
and it takes over the camera. Camera control goes through AVFoundation instead.

### Simulator limits
The iOS Simulator has no camera, no Neural Engine and no real motion sensors. Development therefore
relies on **recorded drives replayed** through the same pipeline: on the simulator, on the Mac, and in
automated tests. This is why M0 is a recorder.

### 4. Heat
An iPhone behind glass in the sun, charging, running the camera and the Neural Engine continuously,
will heat up. iOS then slows the processor, and at the limit stops the camera or shows a
temperature warning. Mitigations:
- A mount that leaves the back of the phone in open air, ideally near the air-con vent.
- Shade from direct sun where possible.
- Adaptive frame rate and model scheduling driven by `ProcessInfo.thermalState`.
- Efficient models (FP16 or 8-bit weights, small input sizes) and running heavy models less often.
- Measured from M0 onwards and tracked as a metric.

### Latency budget
From light hitting the camera to an alert on screen: **under 150 ms** on the iPhone, **under 250 ms**
on the iPad. At 50 km/h a car moves ~14 m per second, so 150 ms ≈ 2 m.

## 1.4 Portugal-specific points

- **Right-hand traffic**; roundabouts (*rotundas*) are very common, so cut-in and merge logic must
  handle traffic coming from the left inside roundabouts.
- **Road signs** follow the *Regulamento de Sinalização do Trânsito* (Vienna Convention style, close
  to Spanish and German signs). Public European datasets transfer well but need Portuguese data.
- **Default speed limits** (light vehicles): 50 km/h in towns, 90 km/h outside towns, 100 km/h on
  *vias reservadas a automóveis e motociclos*, 120 km/h on motorways. Used as fallback when no sign
  has been seen.
- **Zebra crossings** are frequent and pedestrians have priority, so "pedestrian at or near a
  crossing" is a high-value alert.
- **Trams** in Lisbon and Porto, and many **e-scooters** (*trotinetes*), so both are classes.
- **Phone use while driving** is restricted by the *Código da Estrada*. The app must need no touch
  while moving: it starts itself when the car moves and all alerts are visual + spoken. Check current
  rules on device mounting position before driving with it.
- **Privacy**: recording public roads captures faces and number plates. Recordings are blurred
  automatically (see [Privacy](07-privacy-and-anonymization.md)).

## 1.5 Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Overheating in summer | Pipeline stops mid-drive | Mount choice, thermal-aware scheduling, measure from M0 |
| False alerts | Driver ignores the app | Strict thresholds, tracking over several frames before alerting, evaluation on recorded event clips |
| Missed alerts give false confidence | Safety | Advisory-only messaging; never suggest it replaces attention |
| Distance errors (hills, potholes, tilt changes) | Wrong TTC/headway | Use scale-based TTC as main signal; update tilt from motion sensors |
| Night, rain, glare | Lower detection quality | Record and evaluate these conditions explicitly; report quality per condition |
| Learning curve of Swift/iOS | Slower progress | Swift-heavy work done with detailed explanations; ML stays in Python where possible |
| OBD access on new Mazdas | Fewer car signals | Standard OBD PIDs are mandatory in the EU; manufacturer signals are a bonus, tested per car |
| iPhone 18 Pro Max specifics unknown | Camera format choices | Query and log available formats on the device in M0 |

## 1.6 Out of scope

- Any control of the car (braking, steering).
- App Store distribution.
- CarPlay: Apple only allows fixed templates for CarPlay apps, which cannot show live annotated video.
- Driver monitoring with the front camera (possible later idea, not planned).
