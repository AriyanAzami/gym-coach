import SwiftUI

@main
struct GymCoachApp: App {
    /// Unit tests are hosted by this app; they must not load the web app or touch Health and Calendar.
    private let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            if isHostingTests {
                Color.clear
            } else {
                RootView(app: .shared)
            }
        }
    }
}
