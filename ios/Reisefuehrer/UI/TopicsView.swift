import SwiftUI

/// Themenwahl: was automatisch erzählt wird. Darunter, was die App aus deinen Bewertungen gelernt hat.
struct TopicsView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Topic.allCases) { topic in
                        Toggle(isOn: Binding(
                            get: { !trip.profile.disabled.contains(topic.rawValue) },
                            set: { trip.setTopic(topic, enabled: $0) }
                        )) {
                            HStack {
                                Label(topic.label, systemImage: topic.symbol)
                                Spacer()
                                learned(topic)
                            }
                        }
                    }
                } footer: {
                    Text("Abgewählte Themen werden unterwegs nicht automatisch erzählt. Mit Daumen hoch und runter lernt die App, was dir gefällt; das bestimmt, was „Was ist hier?“ zuerst erzählt.")
                }
            }
            .navigationTitle("Themen")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }

    @ViewBuilder private func learned(_ topic: Topic) -> some View {
        let w = trip.profile.weights[topic.rawValue] ?? 0
        if w != 0 {
            Text(w > 0 ? String(repeating: "▲", count: w) : String(repeating: "▼", count: -w))
                .font(.caption2).foregroundStyle(w > 0 ? .green : .orange)
        }
    }
}
