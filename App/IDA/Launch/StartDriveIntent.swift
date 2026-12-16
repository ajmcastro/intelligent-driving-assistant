import AppIntents
import Observation

/// Carries a request from the "Start drive" shortcut to the screens. HomeView opens the drive
/// screen when `openDrive` turns true, then clears it.
@MainActor
@Observable
final class LaunchRouter {
    static let shared = LaunchRouter()
    var openDrive = false
}

/// "Start IDA drive": opens IDA ready to drive, for a Shortcuts automation such as "When my iPhone
/// connects to the car's Bluetooth" set to run without asking, so a drive needs no touch (M5).
/// On the iPhone it opens the recorder with automatic start on; on the iPad, the drive display.
///
/// iOS notes: an `AppIntent` is an action the system can run (Shortcuts, Siri, Spotlight).
/// `supportedModes = .foreground` brings the app to the front before `perform()` runs. The
/// `AppShortcutsProvider` makes it appear in Shortcuts without the user building anything.
struct StartDriveIntent: AppIntent {
    static let title: LocalizedStringResource = "Start drive"
    static let description = IntentDescription(
        "Opens IDA ready to drive: the recorder with automatic start on (iPhone) or the drive display (iPad).")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchRouter.shared.openDrive = true
        return .result()
    }
}

struct IDAShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDriveIntent(),
                    phrases: ["Start \(.applicationName) drive", "Drive with \(.applicationName)"],
                    shortTitle: "Start drive", systemImageName: "car.side")
    }
}
