import SwiftUI

/// Reiter „Einstellungen“: Häufigkeit, Themen, Musik, und was sonst im Drei-Punkte-Menü steckte.
struct SettingsView: View {
    @EnvironmentObject var trip: TripController
    @AppStorage("pauseMusic") private var pauseMusic = true
    @State private var confirmReset = false
    @State private var confirmClear = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Wie oft?").font(Theme.title(20))
                            Spacer()
                            Text(trip.frequency.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                        Slider(value: Binding(get: { Double(trip.frequency.rawValue) },
                                              set: { trip.frequency = Frequency(rawValue: Int($0.rounded())) ?? .balanced }),
                               in: 0...Double(Frequency.allCases.count - 1), step: 1) {
                            Text("Häufigkeit")
                        } minimumValueLabel: {
                            Image(systemName: "text.bubble.fill").accessibilityLabel("Ständig")
                        } maximumValueLabel: {
                            Image(systemName: "star.fill").accessibilityLabel("Nur Wichtiges")
                        }
                        Text(trip.frequency.explanation).font(.footnote).foregroundStyle(.secondary)
                    }
                    .card(padding: 14)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Auf bekannten Strecken").font(Theme.title(20))
                        Picker("Auf bekannten Strecken", selection: $trip.knownRouteMode) {
                            ForEach(KnownRouteMode.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Text(trip.knownRouteMode.explanation + " Bekannt ist eine Strecke ab deiner dritten Fahrt.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .card(padding: 14)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Musik während einer Geschichte").font(Theme.title(20))
                        Picker("Musik", selection: $pauseMusic) {
                            Text("Leiser").tag(false)
                            Text("Pausieren").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Text(pauseMusic ? "Die Musik hält an, solange ich erzähle, und läuft danach weiter."
                                        : "Die Musik läuft deutlich leiser weiter, solange ich erzähle.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .card(padding: 14)
                    Text("Themen").font(Theme.title(20)).padding(.top, 4)
                    Text("Tippe an, was dich interessiert. Abgewählte Themen erzähle ich unterwegs nicht von selbst.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Topic.allCases) { tile($0) }
                    }
                    HStack {
                        Button("Alle an") { Topic.allCases.forEach { trip.setTopic($0, enabled: true) } }
                        Spacer()
                        Button("Alle aus") { Topic.allCases.forEach { trip.setTopic($0, enabled: false) } }
                    }
                    .font(.subheadline.weight(.medium))
                    Label("Mit Daumen hoch und runter lerne ich mit. Die Pfeile zeigen, was ich gelernt habe; das bestimmt, was „Was ist hier?“ zuerst erzählt.",
                          systemImage: "hand.thumbsup")
                        .font(.footnote).foregroundStyle(.secondary)
                        .card(padding: 12)
                    Text("Weiteres").font(Theme.title(20)).padding(.top, 4)
                    VStack(spacing: 0) {
                        row("Gehörte Geschichten zurücksetzen", "arrow.counterclockwise") { confirmReset = true }
                        Divider().padding(.leading, 44)
                        row("Tagebuch löschen", "book.closed") { confirmClear = true }
                        Divider().padding(.leading, 44)
                        row("Einführung noch einmal zeigen", "sparkles") { trip.hasSeenOnboarding = false }
                    }
                    .card(padding: 4)
                    Text("Für Tests").font(Theme.title(20)).padding(.top, 4)
                    VStack(spacing: 0) {
                        row("Testfahrt A8 starten", "play.circle") { Task { await trip.startSimulation() } }
                        Divider().padding(.leading, 44)
                        NavigationLink { StoryListView().environmentObject(trip) } label: {
                            rowLabel("Alle Geschichten im Umkreis (\(trip.triggers.count))", "books.vertical", chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .card(padding: 4)
                }
                .padding()
            }
            .background(Theme.paper)
            .navigationTitle("Einstellungen")
            .confirmationDialog("Gehörte Geschichten zurücksetzen?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Zurücksetzen", role: .destructive) { trip.resetPlayed() }
            } message: {
                Text("Alle Geschichten werden unterwegs wieder erzählt. Dein Tagebuch unter „Gehört“ bleibt.")
            }
            .confirmationDialog("Tagebuch löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Tagebuch löschen", role: .destructive) { trip.clearHistory() }
            } message: {
                Text("Die Liste unter „Gehört“ wird geleert. Was schon erzählt wurde, bleibt als gehört markiert.")
            }
        }
    }

    private func row(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(title, symbol) }.buttonStyle(.plain)
    }

    private func rowLabel(_ title: String, _ symbol: String, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer()
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func tile(_ topic: Topic) -> some View {
        let on = !trip.profile.disabled.contains(topic.rawValue)
        let color = Theme.color(for: topic)
        let w = trip.profile.weights[topic.rawValue] ?? 0
        return Button {
            withAnimation(.snappy) { trip.setTopic(topic, enabled: !on) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: topic.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(on ? .white : color)
                        .frame(width: 40, height: 40)
                        .background(on ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.12)),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(on ? color : Color.secondary.opacity(0.5))
                }
                Text(topic.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                if w != 0 {
                    Text(w > 0 ? String(repeating: "▲", count: w) : String(repeating: "▼", count: -w))
                        .font(.caption2).foregroundStyle(w > 0 ? .green : .orange)
                } else {
                    Text(" ").font(.caption2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(on ? color.opacity(0.6) : .clear, lineWidth: 2))
            .opacity(on ? 1 : 0.7)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(topic.label)
        .accessibilityValue(on ? "an" : "aus")
    }
}
