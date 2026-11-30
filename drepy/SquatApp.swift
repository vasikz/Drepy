import SwiftUI

@main
struct SquatApp: App {
    @StateObject private var ble = BLEManager()
    @StateObject private var cloud = WorkoutCloud()
    @StateObject private var store = SessionStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(ble)
                .environmentObject(store)
                .environmentObject(cloud)
                .preferredColorScheme(.light)
        }
    }
}
