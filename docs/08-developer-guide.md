# 8. Developer guide (Swift/iOS for a Python ML engineer)

## 8.1 One-time setup

1. Install the latest **Xcode** from the Mac App Store, open it once, and let it install the iOS
   platform and simulators.
2. Xcode → Settings → Accounts → add your paid Apple Developer account (see
   [Apple Developer account](02-tech-stack.md#25-apple-developer-account)). Then copy
   `App/Config/Signing.local.xcconfig.example` to `App/Config/Signing.local.xcconfig` and fill in
   your Team ID and a bundle prefix. That file is git-ignored, so nothing personal is committed.
3. On the iPhone and iPad: connect by cable once, trust the Mac, then enable
   **Settings → Privacy & Security → Developer Mode** and restart.
4. Install `uv` for the Python side (`brew install uv`).
5. Build, test and run commands are in the root `README.md` and `CLAUDE.md`.

The Xcode project is hand-written (no XcodeGen). Swift files added under `App/IDA/` are picked up
automatically; new `DriveKit` modules must also be added to the app target in Xcode
(General → Frameworks, Libraries).

## 8.2 Running the app

| Where | Camera | Neural Engine | Sensors | Used for |
|---|---|---|---|---|
| iPhone 18 Pro Max | Yes | Yes | Real | Recording, real performance, driving |
| iPad Pro (M5) | Yes (not used) | Yes | Real | Display role from M5 |
| iOS Simulator (iPhone / iPad) | **No** | No (CPU only) | Simulated (location via GPX) | UI work in Replay mode |
| Mac (`ida-replay`) | — | Yes (Mac has one) | Replayed | Pipeline development, evaluation |

## 8.3 Swift for Python developers

| Python | Swift | Note |
|---|---|---|
| `uv` / `pyproject.toml` | Swift Package Manager / `Package.swift` | `swift build`, `swift test` |
| module / package | module = target in `Package.swift` | `import Perception` |
| `@dataclass(frozen=True)` | `struct` | Value type, copied on assignment; the default choice |
| class with shared state | `class` | Reference type; used less |
| `typing.Protocol` / ABC | `protocol` | e.g. `FrameSource` implemented by live camera and replay |
| `Optional[T]` | `T?` | Must be unwrapped: `if let x { ... }`, `guard let x else { return }` |
| exceptions | `throws` / `try` / `do { } catch { }` | Errors are explicit in signatures |
| `async def` / `await` | `async` / `await` | Same idea |
| asyncio task owning state | `actor` | Only one caller at a time inside; no locks |
| `Enum` | `enum` with associated values | e.g. `case speedLimit(Int)` |
| numpy array | `MLMultiArray`, `CVPixelBuffer`, `simd` vectors | Images stay as pixel buffers for speed |
| pytest | Swift Testing (`@Test`, `#expect`) | `swift test` or ⌘U in Xcode |
| type hints (optional) | static types (required) | Compiler catches a lot before running |

### iOS concepts that will appear
- **App lifecycle & permissions**: camera, location and motion need user permission prompts, with
  explanation texts in `Info.plist`.
- **SwiftUI**: UI is a function of state, like React. Views are structs; state changes redraw views.
- **Main thread**: UI updates must happen on the main thread (`@MainActor`); heavy work never runs
  there.
- **Signing**: Xcode signs the app with your Apple ID so it can run on your devices.

## 8.4 Working with Claude Code in this repo

- Ask for one milestone at a time ("Start M0"). Each milestone ends with a review and a demo.
- Swift code comes with short explanations of the iOS/Swift concepts it introduces.
- ML code in `ml/` follows normal Python practice (uv, ruff, pytest).
- Building on a real iPhone needs the device connected and unlocked; Claude can build and run the
  Simulator, but on-device steps (permissions, mounting, driving) are yours.
