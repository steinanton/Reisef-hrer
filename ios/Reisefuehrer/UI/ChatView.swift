import SwiftUI

/// Sprachchat: Rückfragen zur laufenden oder zuletzt gehörten Geschichte.
struct ChatView: View {
    @EnvironmentObject var trip: TripController
    @State private var typed = ""

    private var assistant: VoiceAssistant { trip.assistant }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if let s = trip.player.current?.trigger ?? trip.lastStory {
                                Label("Es geht um: \(s.title)", systemImage: "book")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(assistant.messages) { m in
                                Text(m.text)
                                    .padding(10)
                                    .background(m.fromUser ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12),
                                                in: RoundedRectangle(cornerRadius: 12))
                                    .frame(maxWidth: .infinity, alignment: m.fromUser ? .trailing : .leading)
                                    .id(m.id)
                            }
                            if assistant.state == .listening, !assistant.transcript.isEmpty {
                                Text(assistant.transcript).italic().foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            if let e = assistant.errorText {
                                Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .padding()
                    }
                    .onChange(of: assistant.messages.count) {
                        if let last = assistant.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
                Divider()
                VStack(spacing: 10) {
                    Button { assistant.toggle() } label: {
                        Label(buttonTitle, systemImage: buttonIcon)
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(assistant.state == .listening ? .red : .accentColor)
                    // Tippen geht auch (Simulator, Beifahrer).
                    HStack {
                        TextField("Oder hier tippen …", text: $typed)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.send)
                            .onSubmit(sendTyped)
                        Button("Senden", action: sendTyped).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding()
            }
            .navigationTitle("Frage stellen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Leeren") { assistant.clear() }.disabled(assistant.messages.isEmpty)
                }
            }
        }
    }

    private var buttonTitle: String {
        switch assistant.state {
        case .idle: "Fragen"
        case .listening: "Ich höre zu … (tippen zum Senden)"
        case .thinking: "Denke nach …"
        case .speaking: "Antwort läuft (tippen zum Stoppen)"
        }
    }

    private var buttonIcon: String {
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
