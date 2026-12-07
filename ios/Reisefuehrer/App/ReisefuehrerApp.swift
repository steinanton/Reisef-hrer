import SwiftUI

@main
struct ReisefuehrerApp: App {
    /// Eine einzige Fahrt-Steuerung für die ganze App. Eine spätere CarPlay-Szene
    /// greift auf dieselbe Instanz zu (TripController.shared).
    @StateObject private var trip = TripController.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(trip)
        }
    }
}
