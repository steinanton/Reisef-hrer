import SwiftUI

/// Große Ansicht der laufenden (oder zuletzt gehörten) Geschichte, mit Text zum Mitlesen.
struct NowPlayingView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss
    @State private var showChat = false

    private var story: StoryTrigger? { trip.player.current?.trigger ?? trip.lastStory }
    private var isCurrent: Bool { trip.player.current != nil }

    var body: some View {
        NavigationStack {
            Group {
                if let t = story {
                    ScrollView {
                        VStack(spacing: 22) {
                            StoryHeader(trigger: t)
                            if isCurrent { timeline; transport } else { replayButton(t) }
                            HStack(spacing: 14) {
                                VoteButtons(trigger: t, size: 48)
                                Spacer()
                                Button { showChat = true } label: {
                                    Image(systemName: "bubble.left.and.text.bubble.right").font(.headline)
                                }
                                .buttonStyle(.bordered).controlSize(.large)
                                .accessibilityLabel("Nachfragen")
                            }
                            Button { Task { await trip.assistant.tellMore() } } label: {
                                Label(trip.assistant.state == .thinking ? "Ich hole aus …" : "Erzähl mir mehr",
                                      systemImage: "text.badge.plus")
                                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(trip.assistant.state == .thinking)
                            if let m = trip.assistant.messages.last, !m.fromUser {
                                Text(m.text)
                                    .font(.system(.body, design: .serif)).lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .card()
                            }
                            if !trip.player.queue.isEmpty { queue }
                            StoryText(trigger: t)
                        }
                        .padding()
                    }
                } else {
                    ContentUnavailableView("Gerade läuft nichts", systemImage: "headphones",
                                           description: Text("Starte eine Fahrt oder tippe auf „Was ist hier?“."))
                }
            }
            .background(Theme.paper)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(isCurrent ? "Läuft gerade" : "Zuletzt gehört").font(.subheadline.weight(.semibold))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Schließen")
                }
            }
            .sheet(isPresented: $showChat) {
                ChatView().environmentObject(trip).presentationDetents([.medium, .large])
            }
        }
    }

    private var timeline: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(Theme.accent.gradient)
                        .frame(width: max(6, g.size.width * trip.player.progress))
                }
            }
            .frame(height: 6)
            HStack {
                Text(Fmt.time(trip.player.elapsed))
                Spacer()
                Text("−" + Fmt.time(max(0, trip.player.duration - trip.player.elapsed)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack(spacing: 34) {
            Button { trip.player.seek(by: -15) } label: { Image(systemName: "gobackward.15") }
                .accessibilityLabel("15 Sekunden zurück")
            Button { trip.player.togglePause() } label: {
                Image(systemName: trip.player.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 74, height: 74)
                    .background(Theme.accent.gradient, in: Circle())
                    .shadow(color: Theme.accent.opacity(0.35), radius: 10, y: 4)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(trip.player.isPaused ? "Weiter abspielen" : "Pause")
            Button { trip.player.seek(by: 15) } label: { Image(systemName: "goforward.15") }
                .accessibilityLabel("15 Sekunden vor")
            Button { trip.player.skip() } label: { Image(systemName: "forward.end.fill") }
                .accessibilityLabel("Nächste Geschichte")
        }
        .font(.system(size: 24, weight: .semibold))
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
    }

    private func replayButton(_ t: StoryTrigger) -> some View {
        Button { Task { await trip.listenNow(t) } } label: {
            Label("Noch einmal hören", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Danach").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(trip.player.queue) { item in
                HStack(spacing: 10) {
                    StoryBadge(trigger: item.trigger, size: 30)
                    Text(item.trigger.title).font(.subheadline).lineLimit(1)
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }
}

/// Kopf einer Geschichte: großes Symbol, Titel, Ort, Themen.
struct StoryHeader: View {
    let trigger: StoryTrigger
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: trigger.symbol)
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 170)
                .background(
                    LinearGradient(colors: [trigger.color, trigger.color.opacity(0.65), Theme.accent.opacity(0.8)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .shadow(color: trigger.color.opacity(0.3), radius: 16, y: 8)
            Text(trigger.title).font(Theme.title(26)).multilineTextAlignment(.center)
            Label(trigger.placeName, systemImage: "mappin").font(.subheadline).foregroundStyle(.secondary)
            if !trigger.topics.isEmpty {
                HStack(spacing: 6) { ForEach(trigger.topics) { TopicChip(topic: $0) } }
            }
        }
    }
}

/// Text der Geschichte zum Mitlesen, mit Quelle.
struct StoryText: View {
    @EnvironmentObject var trip: TripController
    let trigger: StoryTrigger
    @State private var details: SupabaseAPI.StoryDetails?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Zum Mitlesen").font(Theme.title(20))
            if let d = details {
                Text(d.body)
                    .font(.system(.body, design: .serif))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                if let s = d.sourceUrl, let url = URL(string: s) {
                    Link(destination: url) {
                        Label("Quelle: \(url.host() ?? s)", systemImage: "link").font(.footnote)
                    }
                }
            } else if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Text("Text gerade nicht verfügbar.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: trigger.storyId) {
            loading = true
            details = await trip.details(for: trigger)
            loading = false
        }
    }
}

/// Schmale Leiste über den Knöpfen unten, solange eine Geschichte läuft.
struct MiniPlayer: View {
    @EnvironmentObject var trip: TripController

    var body: some View {
        if let t = trip.player.current?.trigger {
            HStack(spacing: 12) {
                StoryBadge(trigger: t, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    ProgressView(value: trip.player.progress).tint(Theme.accent)
                }
                Button { trip.player.togglePause() } label: {
                    Image(systemName: trip.player.isPaused ? "play.fill" : "pause.fill")
                        .font(.title3).frame(width: 36, height: 36)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(trip.player.isPaused ? "Weiter abspielen" : "Pause")
                Button { Task { await trip.assistant.tellMore() } } label: {
                    Image(systemName: "text.badge.plus").font(.title3).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Erzähl mir mehr")
                Button { trip.player.skip() } label: {
                    Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Nächste Geschichte")
            }
            .buttonStyle(.plain)
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            .contentShape(Rectangle())
        }
    }
}
