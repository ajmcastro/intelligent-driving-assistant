# 6. OBD integration (Part 2)

## 6.1 The adapter

The **OBDLink MX+** connects to the car's OBD-II port (under the dashboard) and talks to the iPhone
over Bluetooth. It is an Apple-certified (MFi) accessory, so on iOS it is used through the
**ExternalAccessory** framework, not Core Bluetooth.

- The app declares the adapter's accessory protocol string in `Info.plist`
  (`UISupportedExternalAccessoryProtocols`). The expected value is `com.obdlink`; confirm it against
  OBDLink's developer documentation in M7.
- For personal builds installed from Xcode this works directly. (App Store release would need
  OBDLink to approve the app with Apple; not relevant here.)
- Pair the adapter once in iOS Settings → Bluetooth (press the pairing button on the adapter).
- The adapter uses an STN chip: it understands the standard **ELM327 AT commands** plus faster
  **ST commands**.
- It has a low-power sleep mode, so it can stay plugged in.

## 6.2 Communication layers

```
App ── OBDClient (actor)
        │  command queue, timeouts, retries, reconnect
        ▼
     ELM327/STN layer: "ATZ", "ATE0", "ATL0", "ATS0", "ATSP0", "0100", "010D", ...
        ▼
     ExternalAccessory EASession (input/output byte streams)
        ▼
     OBDLink MX+ ── CAN bus ── car ECUs
```

Responses are hex bytes ending with a `>` prompt; each PID has a decoding formula (e.g. speed
`010D` → `A` km/h, RPM `010C` → `(256·A + B) / 4`).

## 6.3 Standard signals (OBD-II mode 01)

Mandatory on EU petrol cars since 2001 and diesel since 2004, so all three Mazdas support a core set.
The exact list per car is discovered with PIDs `0100`, `0120`, `0140`, …

| PID | Signal | Poll rate |
|---|---|---|
| 0D | Vehicle speed | fast (5–10 Hz) |
| 0C | Engine RPM | fast |
| 11 | Throttle position | fast |
| 04 | Calculated engine load | medium |
| 05 | Coolant temperature | slow |
| 0F | Intake air temperature | slow |
| 2F | Fuel level | slow |
| 46 | Ambient air temperature | slow |
| A6 | Odometer (newer cars only) | once |

Mode 03 reads stored fault codes; mode 09 reads the VIN.

## 6.4 Manufacturer signals (mode 22)

Brake pedal, steering angle, gear, turn signals and wheel speeds are not standard. Mazda exposes many
through mode 22 requests on specific ECUs, but:
- They differ by model and year and are not officially documented.
- Newer cars may limit access through a gateway.

Plan: in M7, probe and record what the CX-5 answers; document findings in
`docs/vehicles/cx5-2026.md`. Anything not available is simply not used. The camera-based features
never depend on OBD.

## 6.5 Per-car profiles

| Car | Notes |
|---|---|
| **CX-5 (2026, new generation)** | First target. Newest platform; most unknowns for mode 22 access. |
| **CX-60 (10/2025)** | Large Mazda platform; check whether the hybrid system adds signals (e.g. battery state). |
| **Škoda Kodiaq (2025)** | VW group (MQB Evo): manufacturer signals are VW UDS, not Mazda mode 22; to be explored. |
| **Mitsubishi Pajero (1998)** | Pre-EOBD diesel (EOBD was required on diesels only from 2003): very likely no standard OBD-II port data; no OBD features. |
| **MX-5 ND (2016)** | Older and well-documented by the community; likely the easiest for extra signals. Low seating position changes the camera mount height a lot. |

Each profile stores: camera mount calibration, supported PIDs, mode 22 signal map, polling plan.

## 6.6 What OBD adds to Part 1

- Exact speed with no GPS lag and working in tunnels.
- Throttle and (if available) brake to see whether the driver reacted to a warning.
- Turn signals (if available) to suppress lane-departure alerts when changing lane intentionally.
- Trip statistics and fault codes.

## 6.7 Practical points

- Bluetooth: check that the MX+ connection works alongside CarPlay / the car's Bluetooth in each car.
- Polling too many PIDs lowers the rate of each; keep the fast group small.
- Never send commands that write to the car (no coding, no clearing codes without explicit request).
