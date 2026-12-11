import SwiftUI

@main
struct ReisefuehrerApp: App {
    /// Eine einzige Fahrt-Steuerung für die ganze App. Eine spätere CarPlay-Szene
    /// greift auf dieselbe Instanz zu (TripController.shared).
    @StateObject private var trip = TripController.shared

    init() {
        // Sperrbildschirm und Dynamic Island laufen mit der Fahrt mit.
        MainActor.assumeIsolated { LiveActivityController.shared.attach(TripController.shared) }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(trip)
        }
    }
}
