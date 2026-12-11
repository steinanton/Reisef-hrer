import SwiftUI
import MapKit

/// Startseite: Karte mit deinen Geschichten, Fahrt starten, was als Nächstes kommt.
struct HomeView: View {
    @EnvironmentObject var trip: TripController
    @State private var camera: MapCameraPosition = .automatic
    @State private var follow = true
    @State private var selected: StoryTrigger?
    @State private var showTopics = false
    @State private var showChat = false
    @State private var showPlayer = false
    @State private var showMap = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    mapHeader
                    VStack(alignment: .leading, spacing: 20) {
                        statusCard
                        if let err = trip.errorText { warning(err) }
                        upNext
                        if trip.player.current == nil, let last = trip.lastStory { lastHeard(last) }
                        allStoriesLink
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 24)
            }
            .ignoresSafeArea(edges: .top)
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { bottomBar }
            .overlay(alignment: .top) { toast }
            .animation(.spring(duration: 0.35), value: trip.toast)
            .animation(.spring(duration: 0.35), value: trip.player.current?.id)
            .sheet(item: $selected) { StoryDetailView(trigger: $0).environmentObject(trip) }
            .sheet(isPresented: $showTopics) { TopicsView().environmentObject(trip) }
            .sheet(isPresented: $showChat) {
                ChatView().environmentObject(trip).presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showPlayer) { NowPlayingView().environmentObject(trip) }
            .fullScreenCover(isPresented: $showMap) { StoryMapView().environmentObject(trip) }
            .onChange(of: scenePhase) { _, p in
                if p == .active, trip.mode == .idle { Task { await trip.loadInitial() } }
            }
            .task {
                await trip.loadInitial()
                // Für automatische Tests im Simulator: -autostartDrive YES
                if UserDefaults.standard.bool(forKey: "autostartDrive"), trip.mode == .idle { trip.startDriving() }
            }
            .onChange(of: trip.lastFix) { _, fix in
                guard follow, let fix else { return }
                withAnimation(.easeInOut(duration: 0.8)) {
                    camera = .camera(MapCamera(centerCoordinate: .init(latitude: fix.lat, longitude: fix.lon),
                                               distance: 30_000))
                }
            }
        }
    }

    // MARK: - Karte

    private var mapHeader: some View {
        ZStack(alignment: .top) {
            StoryMap(camera: $camera, selected: $selected)
                .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
                .frame(height: 330)
                .mask(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28, style: .continuous))
            HStack {
                circleButton("slider.horizontal.3", label: "Themen") { showTopics = true }
                Spacer()
                if !follow, trip.lastFix != nil {
                    circleButton("location.fill", label: "Mir folgen") { follow = true; camera = .automatic }
                }
                circleButton("arrow.up.left.and.arrow.down.right", label: "Große Karte") { showMap = true }
                Menu {
                    Button("Gehörte Geschichten zurücksetzen", systemImage: "arrow.counterclockwise") { trip.resetPlayed() }
                    Button("Einführung noch einmal zeigen", systemImage: "sparkles") { trip.hasSeenOnboarding = false }
                } label: { circleIcon("ellipsis") }
                .accessibilityLabel("Mehr")
            }
            .padding(.horizontal)
            .padding(.top, 54)
        }
    }

    private func circleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circleIcon(symbol) }.accessibilityLabel(label)
    }

    private func circleIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 42, height: 42)
            .background(.regularMaterial, in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }

    // MARK: - Fahrt

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(headline).font(Theme.title(26))
                Spacer()
                if trip.mode != .idle {
                    Label(trip.mode == .driving ? "Live" : "Test", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(trip.mode == .driving ? Color.green : Theme.warm, in: Capsule())
                        .symbolEffect(.pulse, isActive: true)
                }
            }
            Text(subline).font(.subheadline).foregroundStyle(.secondary)
            Label("Häufigkeit: \(trip.frequency.label)", systemImage: "dial.medium")
                .font(.footnote).foregroundStyle(.secondary)
                .onTapGesture { showTopics = true }
            if let p = trip.pipelineText {
                Label(p, systemImage: "sparkles").font(.footnote).foregroundStyle(Theme.accent)
            }
            if [.denied, .restricted].contains(trip.location.authorization) {
                Button { openSettings() } label: {
                    Label("Standort ist nicht erlaubt. Hier in den Einstellungen auf „Immer“ stellen.", systemImage: "location.slash")
                        .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            } else if trip.location.authorization == .authorizedWhenInUse {
                Button { openSettings() } label: {
                    Label("Standort steht auf „Beim Verwenden“. Für Geschichten bei gesperrtem Bildschirm hier auf „Immer“ stellen.",
                          systemImage: "location.circle")
                        .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
            if trip.mode == .idle {
                HStack {
                    Label("Zum Losfahren unten auf Start tippen.", systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await trip.startSimulation() } } label: {
                        Label("Testfahrt", systemImage: "play.circle")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .card()
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private var headline: String {
        switch trip.mode {
        case .idle: "Gute Fahrt!"
        case .driving: "Unterwegs"
        case .simulating: "Testfahrt A8"
        }
    }

    private var subline: String {
        let n = trip.wantedTriggers.count
        let heard = trip.triggers.filter { trip.playedStoryIds.contains($0.storyId) }.count
        switch trip.mode {
        case .idle:
            return n == 0 ? "Starte die Fahrt, dann erzähle ich dir, woran du vorbeikommst."
                          : "\(n) Geschichten im Umkreis von 60 km. Unterwegs lade ich laufend die nächsten nach."
        case .driving, .simulating:
            return "\(trip.statusText) · \(heard) von \(trip.triggers.count) gehört"
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
    }

    // MARK: - Geschichten

    private var nextStories: [(trigger: StoryTrigger, distance: Double)] {
        trip.upcoming.filter { trip.allows($0.trigger) && !trip.playedStoryIds.contains($0.trigger.storyId) }
    }

    @ViewBuilder private var upNext: some View {
        let list = Array(nextStories.prefix(12))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(trip.lastFix == nil ? "Entdecken" : "Als Nächstes")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(list, id: \.trigger.id) { e in
                            Button { selected = e.trigger } label: { StoryCard(trigger: e.trigger, distance: e.distance) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal).padding(.vertical, 6)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    private func lastHeard(_ t: StoryTrigger) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Zuletzt gehört")
            HStack(spacing: 12) {
                StoryBadge(trigger: t)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.headline).lineLimit(2)
                    Text(t.placeName).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                VoteButtons(trigger: t)
            }
            .card(padding: 12)
            .onTapGesture { showPlayer = true }
        }
    }

    private var allStoriesLink: some View {
        NavigationLink { StoryListView().environmentObject(trip) } label: {
            HStack {
                Image(systemName: "books.vertical").foregroundStyle(Theme.accent)
                Text("Alle Geschichten").font(.headline)
                Spacer()
                Text("\(trip.triggers.count)").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .card(padding: 14)
        }
        .buttonStyle(.plain)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(Theme.title(20))
    }

    // MARK: - Unten

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if trip.player.current != nil {
                MiniPlayer().environmentObject(trip)
                    .onTapGesture { showPlayer = true }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if trip.assistant.state != .idle || !trip.assistant.transcript.isEmpty || trip.assistant.errorText != nil {
                AssistantBanner().environmentObject(trip)
                    .onTapGesture { showChat = true }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                // Großer Start/Stopp-Knopf: im Auto gut zu treffen.
                Button {
                    if trip.mode == .idle { trip.startDriving() } else { trip.stop() }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: trip.mode == .idle ? "play.fill" : "stop.fill").font(.title2.weight(.bold))
                        Text(trip.mode == .idle ? "Start" : "Stopp").font(.caption.weight(.bold))
                    }
                    .frame(width: 76, height: 62)
                    .foregroundStyle(.white)
                    .background((trip.mode == .idle ? Color.green : Color.red).gradient,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(trip.mode == .idle ? "Fahrt starten" : "Fahrt beenden")
                Button { Task { await trip.whatIsHere() } } label: {
                    Label("Was ist hier?", systemImage: "mappin.and.ellipse")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .foregroundStyle(.white)
                        .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                // Mikrofon hört sofort zu; Antwort kommt gesprochen. Langes Drücken öffnet den Chat.
                Button { trip.assistant.toggle() } label: {
                    Image(systemName: micSymbol)
                        .font(.title2.weight(.semibold))
                        .frame(width: 62, height: 62)
                        .foregroundStyle(trip.assistant.state == .listening ? .white : Theme.accent)
                        .background(trip.assistant.state == .listening ? AnyShapeStyle(Color.red.gradient)
                                                                       : AnyShapeStyle(Theme.accent.opacity(0.14)),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .symbolEffect(.variableColor.iterative, isActive: trip.assistant.state == .listening)
                        .contentTransition(.symbolEffect(.replace))
                }
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in showChat = true })
                .accessibilityLabel("Frage stellen")
            }
        }
        .padding(.horizontal).padding(.top, 10).padding(.bottom, 6)
        .background(.bar)
        .animation(.spring(duration: 0.3), value: trip.assistant.state)
    }

    private var micSymbol: String {
        switch trip.assistant.state {
        case .idle: "mic.fill"
        case .listening: "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        }
    }

    @ViewBuilder private var toast: some View {
        if let t = trip.toast {
            Text(t).font(.callout.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.thickMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                .transition(.move(edge: .top).combined(with: .opacity))
                .padding(.top, 8)
        }
    }
}

/// Karte mit allen geladenen Geschichten und deinem Standort.
struct StoryMap: View {
    @EnvironmentObject var trip: TripController
    @Binding var camera: MapCameraPosition
    @Binding var selected: StoryTrigger?

    var body: some View {
        Map(position: $camera) {
            ForEach(trip.triggers) { t in
                Annotation(t.title, coordinate: t.coordinate, anchor: .bottom) {
                    StoryPin(trigger: t,
                             played: trip.playedStoryIds.contains(t.storyId),
                             playing: trip.player.current?.trigger.storyId == t.storyId,
                             wanted: trip.allows(t))
                        .onTapGesture { selected = t }
                }
                .annotationTitles(.hidden)
            }
            if let f = trip.lastFix {
                Annotation("Du", coordinate: .init(latitude: f.lat, longitude: f.lon)) {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(f.course >= 0 ? f.course : 0))
                        .frame(width: 30, height: 30)
                        .background(Color.blue, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .shadow(radius: 4)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls { MapScaleView() }
    }
}

struct StoryPin: View {
    let trigger: StoryTrigger
    var played = false
    var playing = false
    var wanted = true

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: played && !playing ? "checkmark" : trigger.symbol)
                .font(.system(size: playing ? 16 : 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: playing ? 38 : 28, height: playing ? 38 : 28)
                .background((played && !playing ? Color.gray : trigger.color).gradient, in: Circle())
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .symbolEffect(.bounce, value: playing)
            Image(systemName: "triangle.fill")
                .font(.system(size: 8))
                .rotationEffect(.degrees(180))
                .foregroundStyle(played && !playing ? Color.gray : trigger.color)
                .offset(y: -2)
        }
        .opacity(wanted ? 1 : 0.45)
        .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
    }
}

/// Karte für eine Geschichte in der Leiste „Als Nächstes“.
struct StoryCard: View {
    let trigger: StoryTrigger
    let distance: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StoryBadge(trigger: trigger, size: 38)
                Spacer()
                if distance.isFinite {
                    Text(Fmt.distance(distance))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                }
            }
            Text(trigger.title)
                .font(.system(.headline, design: .serif))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            HStack(spacing: 4) {
                Image(systemName: "mappin").font(.caption2)
                Text(trigger.placeName).lineLimit(1)
                if let d = Fmt.minutes(trigger.durationS) { Text("· \(d)") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 200, alignment: .topLeading)
        .card(padding: 14)
    }
}

struct VoteButtons: View {
    @EnvironmentObject var trip: TripController
    let trigger: StoryTrigger
    var size: CGFloat = 36

    var body: some View {
        let v = trip.myVote(for: trigger)
        HStack(spacing: 8) {
            voteButton(-1, on: v < 0, symbol: "hand.thumbsdown", tint: .orange, label: "Gefällt mir nicht")
            voteButton(1, on: v > 0, symbol: "hand.thumbsup", tint: .green, label: "Gefällt mir")
        }
    }

    private func voteButton(_ value: Int, on: Bool, symbol: String, tint: Color, label: String) -> some View {
        Button { trip.vote(value, for: trigger) } label: {
            Image(systemName: on ? symbol + ".fill" : symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(on ? .white : tint)
                .frame(width: size, height: size)
                .background(on ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.12)), in: Circle())
                .symbolEffect(.bounce, value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Zeigt kurz, was das Mikrofon gehört hat und was geantwortet wird.
struct AssistantBanner: View {
    @EnvironmentObject var trip: TripController
    private var a: VoiceAssistant { trip.assistant }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: a.state == .listening ? "ear" : "bubble.left.and.text.bubble.right")
                .foregroundStyle(Theme.accent).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                switch a.state {
                case .listening:
                    Text(a.transcript.isEmpty ? "Ich höre zu … zum Beispiel „Was ist das da rechts?“" : a.transcript)
                        .font(.subheadline).foregroundStyle(a.transcript.isEmpty ? .secondary : .primary)
                case .thinking:
                    Text("Einen Moment …").font(.subheadline).foregroundStyle(.secondary)
                default:
                    if let e = a.errorText {
                        Text(e).font(.footnote).foregroundStyle(.orange)
                    } else if let last = a.messages.last {
                        Text(last.text).font(.subheadline).lineLimit(3)
                    }
                }
            }
            Spacer(minLength: 0)
            if a.state != .idle {
                Button { a.cancel() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Abbrechen")
            } else {
                Button { a.clear() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Ausblenden")
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}
