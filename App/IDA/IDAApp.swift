import DriveUI
import SwiftUI

@main
struct IDAApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(model)
                .environment(\.driveTheme, .night)
                .preferredColorScheme(.dark)
                .tint(DriveTheme.night.accent)
                .task {
                    DiagnosticsLog.shared.start()
                    PhoneLink.shared.start()
                    await model.onLaunch()
                }
        }
    }
}
