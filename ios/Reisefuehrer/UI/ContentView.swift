import SwiftUI
import CoreLocation

struct ContentView: View {
    @EnvironmentObject var trip: TripController
    @State private var showTopics = false
    @State private var showChat = false

    var body: some View {
        NavigationStack {
            List {
                Section { controls }
                if let item = trip.player.current {
                    Section("Läuft gerade") { nowPlaying(item.trigger) }
                } else if let last = trip.lastStory {
                    Section("Zuletzt gehört") { lastHeard(last) }
                }
                if let err = trip.errorText {
                    Section { Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section("Geschichten in der Nähe (\(trip.wantedTriggers.count))") {
                    ForEach(trip.upcoming.prefix(40), id: \.trigger.id) { entry in
                        storyRow(entry.trigger, distance: entry.distance)
                    }
                }
            }
            .navigationTitle("Reiseführer")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showTopics = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Themen")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Gehört-Liste leeren", systemImage: "arrow.counterclockwise") { trip.resetPlayed() }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .overlay(alignment: .top) {
                if let t = trip.toast {
                    Text(t).font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .padding(.top, 4)
                }
            }
            .animation(.easeInOut, value: trip.toast)
            .sheet(isPresented: $showTopics) { TopicsView().environmentObject(trip) }
            .sheet(isPresented: $showChat) { ChatView().environmentObject(trip).presentationDetents([.medium, .large]) }
        }
    }

    // MARK: - Steuerung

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

    /// Große Knöpfe unten: im Auto gut erreichbar.
    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button { Task { await trip.whatIsHere() } } label: {
                Label("Was ist hier?", systemImage: "mappin.and.ellipse")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            Button { showChat = true } label: {
                Label("Frage", systemImage: "mic.fill")
                    .font(.headline).frame(minWidth: 90, minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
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

    // MARK: - Geschichte

    private func nowPlaying(_ t: StoryTrigger) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t.title).font(.headline)
            Text(t.placeName).font(.subheadline).foregroundStyle(.secondary)
            ProgressView(value: trip.player.progress)
            HStack {
                Button { trip.player.togglePause() } label: {
                    Image(systemName: trip.player.isPaused ? "play.fill" : "pause.fill")
                }.buttonStyle(.bordered)
                Button { trip.player.skip() } label: { Label("Weiter", systemImage: "forward.fill") }
                    .buttonStyle(.bordered)
                Spacer()
                voteButtons(t)
            }
            if !trip.player.queue.isEmpty {
                Text("+\(trip.player.queue.count) wartend").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lastHeard(_ t: StoryTrigger) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title)
                Text(t.placeName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            voteButtons(t)
        }
    }

    private func voteButtons(_ t: StoryTrigger) -> some View {
        let v = trip.myVote(for: t)
        return HStack(spacing: 6) {
            Button { trip.vote(-1, for: t) } label: {
                Image(systemName: v < 0 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            }.buttonStyle(.bordered).accessibilityLabel("Gefällt mir nicht")
            Button { trip.vote(1, for: t) } label: {
                Image(systemName: v > 0 ? "hand.thumbsup.fill" : "hand.thumbsup")
            }.buttonStyle(.bordered).accessibilityLabel("Gefällt mir")
        }
    }

    private func storyRow(_ t: StoryTrigger, distance: Double) -> some View {
        let wanted = trip.profile.allows(t)
        return Button { Task { await trip.play(t) } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).foregroundStyle(wanted ? .primary : .secondary)
                    Text(([t.placeName] + t.tags.compactMap { Topic(rawValue: $0)?.label }).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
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
