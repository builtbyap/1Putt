import SwiftUI

@main
struct __PuttApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif
    @StateObject private var launchMonitorLink = LaunchMonitorLink()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(launchMonitorLink)
        }
    }
}
