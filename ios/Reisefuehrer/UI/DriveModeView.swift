import SwiftUI

/// Fahrmodus: öffnet sich von selbst, sobald eine Fahrt läuft.
/// Dunkel, höchstens ein kurzer Satz zum Lesen, vier große Felder, die nie den Platz wechseln.
/// Hochkant zwei mal zwei Felder, quer daneben die laufende Geschichte.
struct DriveModeView: View {
    @EnvironmentObject var trip: TripController
    var onPassenger: () -> Void

    @State private var stopPressing = false

    private static let ground = Color(red: 0.055, green: 0.082, blue: 0.09)
    private static let panel = Color(red: 0.09, green: 0.14, blue: 0.15)
    private static let tile = Color(red: 0.13, green: 0.19, blue: 0.19)
    private static let teal = Color(red: 0.11, green: 0.42, blue: 0.40)

    private var showFeedback: Bool { trip.player.current == nil && trip.justFinished != nil }
    private var assistantActive: Bool { trip.assistant.state != .idle }

    var body: some View {
        GeometryReader { g in
            let landscape = g.size.width > g.size.height
            Group {
                if assistantActive {
                    assistantScreen
                } else if landscape {
                    HStack(spacing: 14) {
                        VStack(spacing: 12) {
                            topBar
                            statusPanel.frame(maxHeight: .infinity)
                            stopButton
                        }
                        .frame(width: g.size.width * 0.4)
                        controls
                    }
                } else {
                    VStack(spacing: 12) {
                        topBar
                        statusPanel
                        controls
                        stopButton
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Self.ground.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) { toast }
        .animation(.spring(duration: 0.3), value: showFeedback)
        .animation(.spring(duration: 0.3), value: trip.assistant.state)
        .animation(.spring(duration: 0.35), value: trip.toast)
        // Während der Fahrt bleibt der Bildschirm an, damit die Knöpfe ohne Entsperren erreichbar sind.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    // MARK: - Oben

    private var topBar: some View {
        // Zu wenig Platz: erst „Fahrt läuft“ weglassen, dann „Beifahrer?“ als Symbol. Nie abschneiden.
        ViewThatFits(in: .horizontal) {
            topBarRow(showStatus: true, compactPassenger: false)
            topBarRow(showStatus: false, compactPassenger: false)
            topBarRow(showStatus: false, compactPassenger: true)
        }
    }

    private func topBarRow(showStatus: Bool, compactPassenger: Bool) -> some View {
        HStack {
            if showStatus {
                Text(trip.mode == .simulating ? "Testfahrt läuft" : "Fahrt läuft")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
                    .fixedSize()
                Spacer(minLength: 8)
            }
            frequencyControl.fixedSize()
            Spacer(minLength: 8)
            Button(action: onPassenger) {
                Group {
                    if compactPassenger {
                        Image(systemName: "person.2").font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 34)
                    } else {
                        Text("Beifahrer?").font(.subheadline.weight(.semibold)).fixedSize()
                            .padding(.horizontal, 12).frame(height: 34)
                    }
                }
                .overlay(Capsule().stroke(.white.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Beifahrer-Ansicht öffnen")
        }
    }

    /// Häufigkeit mit zwei großen Tasten: weniger / mehr Geschichten.
    private var frequencyControl: some View {
        HStack(spacing: 6) {
            freqButton("minus", label: "Weniger Geschichten", to: Frequency(rawValue: trip.frequency.rawValue + 1))
            Text(trip.frequency.label)
                .font(.subheadline.weight(.bold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(minWidth: 86)
                .accessibilityLabel("Häufigkeit: \(trip.frequency.label)")
            freqButton("plus", label: "Mehr Geschichten", to: Frequency(rawValue: trip.frequency.rawValue - 1))
        }
    }

    private func freqButton(_ symbol: String, label: String, to next: Frequency?) -> some View {
        Button {
            guard let next else { return }
            trip.frequency = next
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .frame(width: 44, height: 44)
                .background(Self.tile, in: Circle())
        }
        .buttonStyle(.plain)
        .opacity(next == nil ? 0.35 : 1)
        .disabled(next == nil)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let item = trip.player.current {
                Text(trip.player.isPaused ? "Pausiert" : "Erzählt gerade").font(.headline).foregroundStyle(.white.opacity(0.6))
                Text(item.trigger.title)
                    .font(.system(size: 28, weight: .heavy))
                    .lineLimit(2).minimumScaleFactor(0.7)
                ProgressView(value: trip.player.progress).tint(Color(red: 0.33, green: 0.72, blue: 0.68))
                Text("noch \(remaining)").font(.headline).foregroundStyle(.white.opacity(0.6))
            } else if showFeedback {
                Text("Gerade gehört").font(.headline).foregroundStyle(.white.opacity(0.6))
                Text("Hat's dir gefallen?").font(.system(size: 28, weight: .heavy))
            } else {
                Text("Ruhe").font(.headline).foregroundStyle(.white.opacity(0.6))
                Text(quietText).font(.system(size: 28, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.7)
                if let e = trip.errorText {
                    Text(e).font(.subheadline).foregroundStyle(.orange).lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Self.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var remaining: String {
        let s = max(0, trip.player.duration - trip.player.elapsed)
        return s >= 90 ? "\(Int((s / 60).rounded())) Minuten" : "\(Int(s)) Sekunden"
    }

    private var quietText: String {
        if trip.lastFix == nil { return "Warte auf GPS …" }
        if trip.knownRouteHolding { return "Bekannte Strecke, ich halte mich zurück." }
        let next = trip.nextReachable.first
        guard let d = next?.distance, d.isFinite else { return "Ich halte Ausschau." }
        return "Nächste Geschichte in etwa \(Fmt.distance(d))"
    }

    // MARK: - Die vier Felder

    @ViewBuilder private var controls: some View {
        if showFeedback, let t = trip.justFinished {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    tile("Eher nicht", "hand.thumbsdown.fill", Self.tile) { trip.vote(-1, for: t) }
                    tile("Ja, gut", "hand.thumbsup.fill", Self.teal) { trip.vote(1, for: t) }
                }
                tile("Erzähl mir mehr", "text.badge.plus", Theme.warm, dark: true) {
                    trip.dismissFeedback()
                    Task { await trip.assistant.tellMore() }
                }
            }
            .transition(.opacity)
        } else {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    tile("Was ist hier?", "mappin.and.ellipse", Self.teal) { Task { await trip.whatIsHere() } }
                    tile("Frage stellen", "mic.fill", Theme.warm, dark: true) { trip.assistant.toggle() }
                }
                HStack(spacing: 12) {
                    tile(trip.player.isPaused ? "Weiter" : "Pause",
                         trip.player.isPaused ? "play.fill" : "pause.fill", Self.tile) { trip.player.togglePause() }
                        .disabled(trip.player.current == nil)
                        .opacity(trip.player.current == nil ? 0.45 : 1)
                    tile("Nächste", "forward.end.fill", Self.tile) { trip.player.skip() }
                        .disabled(trip.player.current == nil)
                        .opacity(trip.player.current == nil ? 0.45 : 1)
                }
            }
            .transition(.opacity)
        }
    }

    private func tile(_ title: String, _ symbol: String, _ color: Color, dark: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 40, weight: .semibold))
                Text(title).font(.system(size: 22, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(dark ? Color(red: 0.11, green: 0.07, blue: 0.02) : .white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 110)
            .background(color, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(PressScale())
    }

    // MARK: - Stopp nur mit Absicht

    private var stopButton: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(red: 0.85, green: 0.35, blue: 0.28).opacity(0.7), lineWidth: 1.5)
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.85, green: 0.35, blue: 0.28).opacity(0.35))
                    .frame(width: stopPressing ? g.size.width : 0)
                    .animation(stopPressing ? .linear(duration: 0.8) : .easeOut(duration: 0.2), value: stopPressing)
            }
            Text(stopPressing ? "Weiter halten …" : "Halten: Fahrt beenden")
                .font(.headline)
                .foregroundStyle(Color(red: 0.95, green: 0.66, blue: 0.6))
                .frame(maxWidth: .infinity)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.8) {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            trip.stop()
        } onPressingChanged: { stopPressing = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fahrt beenden")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { trip.stop() }
    }

    // MARK: - Zuhören und Antworten

    private var assistantScreen: some View {
        let a = trip.assistant
        return VStack(spacing: 24) {
            HStack {
                Text(a.state == .listening ? "Ich höre zu" : a.state == .thinking ? "Einen Moment …" : "Ich antworte")
                    .font(.headline).foregroundStyle(.white.opacity(0.65))
                Spacer()
            }
            Spacer()
            Button { a.toggle() } label: {
                Image(systemName: a.state == .listening ? "mic.fill" : a.state == .thinking ? "ellipsis" : "speaker.wave.2.fill")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(Color(red: 0.11, green: 0.07, blue: 0.02))
                    .frame(width: 150, height: 150)
                    .background(Theme.warm, in: Circle())
                    .background(Theme.warm.opacity(0.25), in: Circle().inset(by: -26))
                    .symbolEffect(.variableColor.iterative, isActive: a.state == .listening)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(a.state == .listening ? "Frage abschicken" : "Abbrechen")
            Text(a.state == .listening ? (a.transcript.isEmpty ? "Frag einfach, zum Beispiel „Was ist das da rechts?“" : "„\(a.transcript)“")
                                       : "")
                .font(.system(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Spacer()
            Button { a.cancel() } label: {
                Text(a.state == .speaking ? "Fertig" : "Abbrechen")
                    .font(.title3.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(Self.tile, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(PressScale())
        }
    }

    @ViewBuilder private var toast: some View {
        if let t = trip.toast {
            Text(t).font(.headline)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(Self.panel, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.15)))
                .transition(.move(edge: .top).combined(with: .opacity))
                .padding(.top, 8)
        }
    }
}

/// Leichtes Eindrücken beim Tippen, damit man spürt, dass der Knopf getroffen wurde.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
