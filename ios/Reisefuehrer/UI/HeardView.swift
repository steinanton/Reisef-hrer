import SwiftUI

/// Reiter „Gehört“: das Reisetagebuch. Nur Geschichten, die du wirklich gehört hast,
/// nach Tagen gruppiert, mit Ort, Uhrzeit und deinem Daumen.
struct HeardView: View {
    @EnvironmentObject var trip: TripController
    @State private var selected: StoryTrigger?

    var body: some View {
        NavigationStack {
            Group {
                if trip.history.isEmpty {
                    ContentUnavailableView("Noch nichts gehört", systemImage: "book",
                                           description: Text("Hier sammeln sich die Geschichten, die du unterwegs hörst, mit Ort und Uhrzeit."))
                } else {
                    List {
                        ForEach(trip.history.groupedByDay(), id: \.title) { group in
                            Section {
                                ForEach(group.entries) { e in
                                    Button { selected = e.trigger } label: { row(e) }
                                        .buttonStyle(.plain)
                                        .listRowBackground(Theme.card)
                                }
                            } header: {
                                Text("\(group.title) · \(group.entries.count) \(group.entries.count == 1 ? "Geschichte" : "Geschichten")")
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.paper)
            .navigationTitle("Gehört")
            .sheet(item: $selected) { StoryDetailView(trigger: $0).environmentObject(trip) }
        }
    }

    private func row(_ e: HeardEntry) -> some View {
        let t = e.trigger
        let vote = trip.myVote(for: t)
        let playing = trip.player.current?.trigger.storyId == t.storyId
        return HStack(spacing: 12) {
            StoryBadge(trigger: t, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.body.weight(.medium)).lineLimit(2)
                Text("\(t.placeName) · \(e.at.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if playing {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.accent)
            } else if vote != 0 {
                Image(systemName: vote > 0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                    .foregroundStyle(vote > 0 ? .green : .orange)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}
