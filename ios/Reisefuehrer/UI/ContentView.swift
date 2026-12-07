import SwiftUI
import CoreLocation

struct ContentView: View {
    @EnvironmentObject var trip: TripController

    var body: some View {
        NavigationStack {
            List {
                Section { controls }
                if let item = trip.player.current { Section("Läuft gerade") { nowPlaying(item) } }
                if let err = trip.errorText {
                    Section { Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section("Geschichten in der Nähe (\(trip.triggers.count))") {
                    ForEach(trip.upcoming.prefix(40), id: \.trigger.id) { entry in
                        storyRow(entry.trigger, distance: entry.distance)
                    }
                }
            }
            .navigationTitle("Reiseführer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Gehört-Liste leeren", systemImage: "arrow.counterclockwise") { trip.resetPlayed() }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon).font(.title2).foregroundStyle(trip.mode == .idle ? Color.secondary : Color.green)
                VStack(alignment: .leading) {
                    Text(trip.statusText).font(.headline)
                    Text(permissionText).font(.caption).foregroundStyle(.secondary)
                    if let p = trip.pipelineText {
                        Label(p, systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                if trip.mode == .idle {
                    Button { trip.startDriving() } label: {
                        Label("Fahrt starten", systemImage: "car.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Button { Task { await trip.startSimulation() } } label: {
                        Label("Testfahrt A8", systemImage: "play.circle").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                } else {
                    Button(role: .destructive) { trip.stop() } label: {
                        Label("Beenden", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch trip.mode {
        case .idle: "car"
        case .driving: "location.fill"
        case .simulating: "film"
        }
    }

    private var permissionText: String {
        switch trip.location.authorization {
        case .authorizedAlways: "Standort: immer erlaubt"
        case .authorizedWhenInUse: "Standort: beim Verwenden erlaubt (reicht mit Hintergrund-Anzeige)"
        case .denied, .restricted: "Standort nicht erlaubt – bitte in den Einstellungen freigeben"
        default: "Standort noch nicht freigegeben"
        }
    }

    private func nowPlaying(_ item: StoryPlayer.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.trigger.title).font(.headline)
            Text(item.trigger.placeName).font(.subheadline).foregroundStyle(.secondary)
            ProgressView(value: trip.player.progress)
            HStack {
                Button { trip.player.togglePause() } label: {
                    Image(systemName: trip.player.isPaused ? "play.fill" : "pause.fill")
                }.buttonStyle(.bordered)
                Button { trip.player.skip() } label: { Label("Weiter", systemImage: "forward.fill") }
                    .buttonStyle(.bordered)
                Spacer()
                if !trip.player.queue.isEmpty {
                    Text("+\(trip.player.queue.count) wartend").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func storyRow(_ t: StoryTrigger, distance: Double) -> some View {
        Button { Task { await trip.play(t) } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).foregroundStyle(.primary)
                    Text(t.placeName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if trip.playedStoryIds.contains(t.storyId) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if distance.isFinite {
                    Text(distance < 1000 ? "\(Int(distance)) m" : String(format: "%.1f km", distance / 1000))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}
