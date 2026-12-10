import SwiftUI

/// Sprachchat: Rückfragen zur laufenden oder zuletzt gehörten Geschichte.
struct ChatView: View {
    @EnvironmentObject var trip: TripController
    @State private var typed = ""

    private var assistant: VoiceAssistant { trip.assistant }
    private var story: StoryTrigger? { trip.player.current?.trigger ?? trip.lastStory }

    private let suggestions = ["Wie ging es weiter?", "Erzähl mir mehr darüber", "Was gibt es hier noch zu sehen?"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let s = story {
                                HStack(spacing: 10) {
                                    StoryBadge(trigger: s, size: 30)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Es geht um").font(.caption2).foregroundStyle(.secondary)
                                        Text(s.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    }
                                }
                                .card(padding: 10)
                            }
                            if assistant.messages.isEmpty { emptyState }
                            ForEach(assistant.messages) { bubble($0).id($0.id) }
                            if assistant.state == .listening, !assistant.transcript.isEmpty {
                                Text(assistant.transcript).italic().foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            if assistant.state == .thinking {
                                HStack(spacing: 6) {
                                    ProgressView()
                                    Text("Ich überlege …").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            if let e = assistant.errorText {
                                Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                            }
                        }
                        .padding()
                    }
                    .onChange(of: assistant.messages.count) {
                        if let last = assistant.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
                inputArea
            }
            .background(Theme.paper)
            .navigationTitle("Frag mich")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Leeren") { assistant.clear() }.disabled(assistant.messages.isEmpty)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Frag einfach, was dich interessiert, zur Geschichte oder zur Gegend.")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(suggestions, id: \.self) { s in
                Button { Task { await assistant.send(s) } } label: {
                    Label(s, systemImage: "sparkle")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Theme.accent.opacity(0.1), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    private func bubble(_ m: VoiceAssistant.Message) -> some View {
        Text(m.text)
            .font(m.fromUser ? .body : .system(.body, design: .serif))
            .foregroundStyle(m.fromUser ? .white : .primary)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(m.fromUser ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(Theme.card),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(m.fromUser ? 0 : 0.05), radius: 6, y: 2)
            .frame(maxWidth: 320, alignment: m.fromUser ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: m.fromUser ? .trailing : .leading)
    }

    private var inputArea: some View {
        VStack(spacing: 12) {
            Button { assistant.toggle() } label: {
                ZStack {
                    if assistant.state == .listening {
                        Circle().fill(Color.red.opacity(0.18)).frame(width: 96, height: 96)
                            .phaseAnimator([1.0, 1.18]) { v, p in v.scaleEffect(p) } animation: { _ in .easeInOut(duration: 0.7) }
                    }
                    Image(systemName: micIcon)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background((assistant.state == .listening ? Color.red : Theme.accent).gradient, in: Circle())
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(height: 96)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(micHint)
            Text(micHint).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("Oder hier tippen …", text: $typed)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card, in: Capsule())
                    .submitLabel(.send)
                    .onSubmit(sendTyped)
                Button(action: sendTyped) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Senden")
            }
        }
        .padding()
        .background(.bar)
    }

    private var micHint: String {
        switch assistant.state {
        case .idle: "Tippen und Frage stellen"
        case .listening: "Ich höre zu … tippen zum Senden"
        case .thinking: "Einen Moment …"
        case .speaking: "Antwort läuft, tippen zum Stoppen"
        }
    }

    private var micIcon: String {
        switch assistant.state {
        case .idle: "mic.fill"
        case .listening: "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        }
    }

    private func sendTyped() {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        typed = ""
        Task { await assistant.send(q) }
    }
}
