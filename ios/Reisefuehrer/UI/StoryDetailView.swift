import SwiftUI
import MapKit

/// Eine Geschichte im Detail (aus Karte oder Liste), mit „Jetzt erzählen“.
struct StoryDetailView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss
    let trigger: StoryTrigger

    @State private var length: Double?

    private var distance: Double? {
        guard let p = trip.currentPosition else { return nil }
        return Geo.distance(p.lat, p.lon, trigger.lat, trigger.lon)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    StoryHeader(trigger: trigger)
                    facts
                    HStack(spacing: 12) {
                        Button {
                            Task { await trip.listenNow(trigger); dismiss() }
                        } label: {
                            Label("Jetzt erzählen", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        VoteButtons(trigger: trigger, size: 44)
                    }
                    if !trip.profile.allows(trigger) {
                        Label("Wird unterwegs nicht automatisch erzählt (Thema abgewählt oder Daumen runter).",
                              systemImage: "speaker.slash")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    StoryText(trigger: trigger)
                }
                .padding()
            }
            .background(Theme.paper)
            .task(id: trigger.storyId) { length = await trip.duration(for: trigger) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Schließen")
                }
            }
        }
    }

    private var facts: some View {
        HStack(spacing: 0) {
            fact("Entfernung", distance.map(Fmt.distance) ?? "–", "location")
            Divider().frame(height: 34)
            fact("Länge", Fmt.minutes(length) ?? "–", "clock")
            Divider().frame(height: 34)
            fact("Gehört", trip.playedStoryIds.contains(trigger.storyId) ? "Ja" : "Noch nicht", "checkmark.circle")
        }
        .card(padding: 12)
    }

    private func fact(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(Theme.accent)
            Text(value).font(.subheadline.weight(.semibold))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Alle geladenen Geschichten, durchsuchbar.
struct StoryListView: View {
    @EnvironmentObject var trip: TripController
    @State private var search = ""
    @State private var selected: StoryTrigger?

    private var list: [(trigger: StoryTrigger, distance: Double)] {
        let all = trip.upcoming
        guard !search.isEmpty else { return all }
        return all.filter { $0.trigger.title.localizedCaseInsensitiveContains(search)
            || $0.trigger.placeName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List(list, id: \.trigger.id) { e in
            Button { selected = e.trigger } label: { row(e.trigger, e.distance) }
                .buttonStyle(.plain)
                .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .navigationTitle("Alle Geschichten")
        .searchable(text: $search, prompt: "Titel oder Ort")
        .sheet(item: $selected) { StoryDetailView(trigger: $0).environmentObject(trip) }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView(search.isEmpty ? "Noch keine Geschichten" : "Nichts gefunden",
                                       systemImage: "books.vertical")
            }
        }
    }

    private func row(_ t: StoryTrigger, _ d: Double) -> some View {
        HStack(spacing: 12) {
            StoryBadge(trigger: t, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.body.weight(.medium)).lineLimit(2)
                    .foregroundStyle(trip.profile.allows(t) ? .primary : .secondary)
                Text(t.placeName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if trip.playedStoryIds.contains(t.storyId) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Text(Fmt.distance(d)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

/// Große Karte: deine Strecke mit allen Geschichten.
struct StoryMapView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: StoryTrigger?

    var body: some View {
        StoryMap(camera: $camera, selected: $selected)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .bold))
                        .frame(width: 42, height: 42)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .padding()
                .accessibilityLabel("Schließen")
            }
            .overlay(alignment: .bottom) {
                legend.padding()
            }
            .sheet(item: $selected) {
                StoryDetailView(trigger: $0).environmentObject(trip).presentationDetents([.medium, .large])
            }
    }

    private var legend: some View {
        let heard = trip.triggers.filter { trip.playedStoryIds.contains($0.storyId) }.count
        return HStack(spacing: 14) {
            Label("\(trip.triggers.count) Geschichten", systemImage: "book")
            Label("\(heard) gehört", systemImage: "checkmark.circle")
        }
        .font(.footnote.weight(.medium))
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
    }
}
