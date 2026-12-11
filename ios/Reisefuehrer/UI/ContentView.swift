import SwiftUI

/// Wurzel: beim ersten Start die Einführung. Danach der Fahrmodus, solange eine Fahrt läuft,
/// sonst der Alltagsmodus mit den Reitern Aktuell, Gehört und Einstellungen.
struct ContentView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.scenePhase) private var scenePhase
    /// „Beifahrer?“ im Fahrmodus: für diese Fahrt den Alltagsmodus zeigen.
    @State private var passenger = false

    var body: some View {
        Group {
            if !trip.hasSeenOnboarding {
                OnboardingView()
            } else if trip.mode != .idle && !passenger {
                DriveModeView(onPassenger: { passenger = true })
                    .transition(.opacity)
            } else {
                MainTabView(showDriveMode: { passenger = false })
                    .transition(.opacity)
            }
        }
        .tint(Theme.accent)
        .animation(.easeInOut(duration: 0.3), value: trip.mode)
        .animation(.easeInOut(duration: 0.3), value: passenger)
        .onChange(of: trip.mode) { _, mode in
            if mode == .idle { passenger = false }
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active, trip.mode == .idle { Task { await trip.loadInitial() } }
        }
        .task {
            await trip.loadInitial()
            // Für automatische Tests im Simulator: -autostartDrive YES
            if UserDefaults.standard.bool(forKey: "autostartDrive"), trip.mode == .idle { trip.startDriving() }
        }
    }
}

/// Alltagsmodus: drei Reiter, jeder mit einer Aufgabe.
struct MainTabView: View {
    @EnvironmentObject var trip: TripController
    var showDriveMode: () -> Void

    enum Tab: Hashable { case now, heard, settings }
    @State private var tab: Tab = .now

    var body: some View {
        TabView(selection: $tab) {
            HomeView(showDriveMode: showDriveMode,
                     openHeard: { tab = .heard },
                     openSettings: { tab = .settings })
                .tabItem { Label("Aktuell", systemImage: "car.fill") }
                .tag(Tab.now)
            HeardView()
                .tabItem { Label("Gehört", systemImage: "book.fill") }
                .tag(Tab.heard)
            SettingsView()
                .tabItem { Label("Einstellungen", systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
    }
}
