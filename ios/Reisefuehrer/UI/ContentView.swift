import SwiftUI

/// Wurzel: beim ersten Start die Einführung, danach die Startseite.
struct ContentView: View {
    @EnvironmentObject var trip: TripController

    var body: some View {
        Group {
            if trip.hasSeenOnboarding {
                HomeView()
            } else {
                OnboardingView()
            }
        }
        .tint(Theme.accent)
    }
}
