import SwiftUI

@main
struct MotionTrackerDanceApp: App {
    init() {
        TemporaryFileStore.cleanupStaleFiles()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
