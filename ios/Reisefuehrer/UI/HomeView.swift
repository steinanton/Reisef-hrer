import SwiftUI
import MapKit

/// Reiter „Aktuell“: vor der Fahrt zum Losfahren, während der Fahrt die Seite für den Beifahrer.
/// Karte mit Strecke, laufende Geschichte darüber, die zwei Hauptknöpfe wie im Fahrmodus,
/// und was als Nächstes kommt (Thema und Entfernung, ohne Titel).
struct HomeView: View {
    @EnvironmentObject var trip: TripController
    var showDriveMode: () -> Void = {}
    var openHeard: () -> Void = {}
    var openSettings: () -> Void = {}

    @State private var camera: MapCameraPosition = .automatic
    @State private var follow = true
    @State private var selected: StoryTrigger?
    @State private var showChat = false
    @State private var showPlayer = false
    @State private var showMap = false
    @State private var showDestination = false
    /// Quer ist die Höhe knapp: dann steht die laufende Geschichte unter der Karte statt darüber.
    @Environment(\.verticalSizeClass) private var vClass
    private var isCompactHeight: Bool { vClass == .compact }

    private var isDriving: Bool { trip.mode != .idle }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    mapHeader
                    VStack(alignment: .leading, spacing: 16) {
                        if let err = trip.errorText { warning(err) }
                        locationHint
                        if !isDriving { startButton }
                        else if trip.player.current == nil { quietCard }
                        mainButtons
                        if trip.assistant.state != .idle || !trip.assistant.transcript.isEmpty || trip.assistant.errorText != nil {
                            AssistantBanner().environmentObject(trip)
                                .onTapGesture { showChat = true }
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        ahead
                        if !isDriving {
                            lastTrip
                            if trip.history.isEmpty { howTo }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 24)
            }
            .ignoresSafeArea(edges: .top)
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .top) { toast }
            .animation(.spring(duration: 0.35), value: trip.toast)
            .animation(.spring(duration: 0.35), value: trip.player.current?.id)
            .animation(.spring(duration: 0.3), value: trip.assistant.state)
            .sheet(item: $selected) { StorySheet(trigger: $0).environmentObject(trip) }
            .sheet(isPresented: $showChat) {
                ChatView().environmentObject(trip).presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showPlayer) { NowPlayingView().environmentObject(trip) }
            .fullScreenCover(isPresented: $showMap) { StoryMapView().environmentObject(trip) }
            .sheet(isPresented: $showDestination) { DestinationSearchView().environmentObject(trip) }
            .onChange(of: trip.lastFix) { _, fix in
                guard follow, let fix else { return }
                withAnimation(.easeInOut(duration: 0.8)) {
                    camera = .camera(MapCamera(centerCoordinate: .init(latitude: fix.lat, longitude: fix.lon),
                                               distance: isDriving ? 18_000 : 30_000,
                                               heading: isDriving && fix.course >= 0 ? fix.course : 0))
                }
            }
        }
    }

    // MARK: - Karte mit laufender Geschichte

    @ViewBuilder private var mapHeader: some View {
        if isCompactHeight {
            // Quer: Karte links, laufende Geschichte rechts daneben, damit nichts unter der Reiterleiste liegt.
            HStack(alignment: .top, spacing: 12) {
                storyMap
                    .frame(height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(alignment: .top) { mapButtons.padding(.top, 10) }
                if trip.player.current != nil {
                    NowPlayingCard(open: { showPlayer = true })
                        .environmentObject(trip)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
        } else {
            ZStack(alignment: .bottom) {
                storyMap
                    .frame(height: trip.player.current != nil ? 420 : 340)
                    .mask(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28, style: .continuous))
                if trip.player.current != nil {
                    NowPlayingCard(open: { showPlayer = true })
                        .environmentObject(trip)
                        .padding(12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) { mapButtons.padding(.top, 54) }
        }
    }

    private var storyMap: some View {
        StoryMap(camera: $camera, selected: $selected)
            .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
    }

    private var mapButtons: some View {
        HStack(spacing: 8) {
            Spacer()
            if !follow, trip.lastFix != nil {
                mapButton("Mir folgen", "location.fill") { follow = true; camera = .automatic }
            }
            mapButton("Karte", "arrow.up.left.and.arrow.down.right") { showMap = true }
            if isDriving {
                Button(action: showDriveMode) {
                    Label("Fahrmodus", systemImage: "car.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(Color(red: 0.06, green: 0.09, blue: 0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, isCompactHeight ? 10 : 16)
    }

    private func mapButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12).frame(height: 40)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Losfahren und Hauptknöpfe

    private var startButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { trip.startDriving() } label: {
                Label("Fahrt starten", systemImage: "car.fill")
                    .font(.title3.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .foregroundStyle(.white)
                    .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            destinationRow
            Button(action: openSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text(settingsSummary)
                    Spacer(minLength: 0)
                    Text("Ändern").fontWeight(.semibold).foregroundStyle(Theme.accent)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    /// Ziel ist freiwillig: mit Ziel plane ich entlang der Route.
    private var destinationRow: some View {
        Button { showDestination = true } label: {
            HStack(spacing: 6) {
                Image(systemName: trip.destination.isSet ? "flag.checkered" : "flag")
                Text(trip.destination.name.map { "Ziel: \($0)" } ?? "Wohin? (freiwillig)")
                    .lineLimit(1)
                Spacer(minLength: 0)
                if trip.destination.isRouting { ProgressView().controlSize(.mini) }
                Text(trip.destination.isSet ? "Ändern" : "Ziel wählen").fontWeight(.semibold).foregroundStyle(Theme.accent)
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private var settingsSummary: String {
        let on = Topic.allCases.count - trip.profile.disabled.count
        return "\(on) von \(Topic.allCases.count) Themen · \(trip.frequency.label)"
    }

    private var quietCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trip.mode == .simulating ? "Testfahrt · Ruhe" : "Ruhe").font(.subheadline).foregroundStyle(.secondary)
            Text(nextText).font(Theme.title(22))
            destinationRow.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    private var nextText: String {
        if trip.lastFix == nil { return "Warte auf GPS …" }
        guard let d = nextStories.first?.distance, d.isFinite else { return "Ich halte Ausschau." }
        return "Nächste Geschichte in etwa \(Fmt.distance(d))"
    }

    private var mainButtons: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button { Task { await trip.whatIsHere() } } label: {
                    Label("Was ist hier?", systemImage: "mappin.and.ellipse")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(isDriving ? .white : Theme.accent)
                        .background(isDriving ? AnyShapeStyle(Theme.accent.gradient) : AnyShapeStyle(Theme.accent.opacity(0.14)),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                Button { trip.assistant.toggle() } label: {
                    Label(micTitle, systemImage: micSymbol)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(trip.assistant.state == .listening || isDriving ? .white : Theme.warm)
                        .background(trip.assistant.state == .listening ? AnyShapeStyle(Color.red.gradient)
                                    : isDriving ? AnyShapeStyle(Theme.warm.gradient) : AnyShapeStyle(Theme.warm.opacity(0.16)),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .symbolEffect(.variableColor.iterative, isActive: trip.assistant.state == .listening)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("Frage stellen")
            }
            .buttonStyle(.plain)
            HStack {
                Spacer()
                Button("Lieber tippen statt sprechen") { showChat = true }
                    .font(.footnote.weight(.medium))
            }
        }
    }

    private var micTitle: String {
        switch trip.assistant.state {
        case .idle: "Frage stellen"
        case .listening: "Ich höre zu"
        case .thinking: "Einen Moment"
        case .speaking: "Antwort läuft"
        }
    }

    private var micSymbol: String {
        switch trip.assistant.state {
        case .idle: "mic.fill"
        case .listening: "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        }
    }

    // MARK: - Was kommt

    private var nextStories: [(trigger: StoryTrigger, distance: Double)] {
        trip.nextReachable
    }

    @ViewBuilder private var ahead: some View {
        let list = Array(nextStories.prefix(6))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(isDriving ? "Auf deiner Strecke" : "In der Nähe").font(Theme.title(20))
                    Spacer()
                    if !isDriving {
                        Text("\(nextStories.count) noch nicht gehört").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(list, id: \.trigger.id) { e in
                            Button { selected = e.trigger } label: { TeaserChip(trigger: e.trigger, distance: e.distance) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal).padding(.vertical, 6)
                }
                .padding(.horizontal, -16)
                Text("Titel verrate ich erst, wenn wir da sind. Antippen zum Vorhören.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Vor der Fahrt

    @ViewBuilder private var lastTrip: some View {
        if let first = trip.history.first {
            let day = trip.history.filter { Calendar.current.isDate($0.at, inSameDayAs: first.at) }
            let liked = day.filter { trip.myVote(for: $0.trigger) > 0 }.count
            Button(action: openHeard) {
                HStack(spacing: 12) {
                    Image(systemName: "book.fill")
                        .font(.title3).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Zuletzt gehört: \(day.count) \(day.count == 1 ? "Geschichte" : "Geschichten")").font(.headline)
                        Text(lastTripSubtitle(first.at, liked: liked)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .card(padding: 12)
            }
            .buttonStyle(.plain)
        }
    }

    private func lastTripSubtitle(_ date: Date, liked: Int) -> String {
        let day = Calendar.current.isDateInToday(date) ? "Heute"
            : Calendar.current.isDateInYesterday(date) ? "Gestern"
            : date.formatted(.dateTime.day().month(.wide))
        return liked > 0 ? "\(day) · \(liked) mit Daumen hoch" : day
    }

    private var howTo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("So geht's").font(Theme.title(20))
            step(1, "Fahrt starten und das Handy weglegen. Der Fahrmodus öffnet sich von selbst.")
            step(2, "Kommst du an etwas Spannendem vorbei, erzähle ich davon. Musik wird so lange leiser oder hält an.")
            step(3, "Fragen? „Frage stellen“ tippen und einfach sprechen.")
            step(4, "Daumen hoch oder runter nach jeder Geschichte: So lerne ich, was dich interessiert.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.footnote.weight(.bold)).foregroundStyle(Theme.accent)
                .frame(width: 24, height: 24)
                .background(Theme.accent.opacity(0.14), in: Circle())
            Text(text).font(.subheadline)
        }
    }

    // MARK: - Hinweise

    @ViewBuilder private var locationHint: some View {
        if [.denied, .restricted].contains(trip.location.authorization) {
            hintButton("Standort ist nicht erlaubt. Hier in den Einstellungen auf „Immer“ stellen.", "location.slash")
        } else if trip.location.authorization == .authorizedWhenInUse {
            hintButton("Standort steht auf „Beim Verwenden“. Für Geschichten bei gesperrtem Bildschirm hier auf „Immer“ stellen.",
                       "location.circle")
        }
    }

    private func hintButton(_ text: String, _ symbol: String) -> some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        } label: {
            Label(text, systemImage: symbol)
                .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 12)
        }
        .buttonStyle(.plain)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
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

/// Die laufende Geschichte als Karte über der Karte: Titel, Restzeit, Steuerung.
/// Antippen oder nach oben wischen öffnet die große Ansicht mit dem Text zum Mitlesen.
struct NowPlayingCard: View {
    @EnvironmentObject var trip: TripController
    var open: () -> Void

    var body: some View {
        if let t = trip.player.current?.trigger {
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                HStack {
                    Text("\(trip.player.isPaused ? "Pausiert" : "Erzählt gerade") · \(t.placeName)").lineLimit(1)
                    Spacer()
                    Text("noch " + Fmt.time(max(0, trip.player.duration - trip.player.elapsed))).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(t.title).font(Theme.title(20)).lineLimit(2)
                ProgressView(value: trip.player.progress).tint(Theme.accent)
                HStack {
                    voteButton(-1, t, "hand.thumbsdown", "Gefällt mir nicht")
                    Spacer()
                    Button { Task { await trip.assistant.tellMore() } } label: {
                        Image(systemName: "text.badge.plus").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Erzähl mir mehr")
                    Spacer()
                    Button { trip.player.togglePause() } label: {
                        Image(systemName: trip.player.isPaused ? "play.fill" : "pause.fill")
                            .font(.title2.weight(.bold)).foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Theme.accent.gradient, in: Circle())
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(trip.player.isPaused ? "Weiter abspielen" : "Pause")
                    Spacer()
                    Button { trip.player.skip() } label: {
                        Image(systemName: "forward.end.fill").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Nächste Geschichte")
                    Spacer()
                    voteButton(1, t, "hand.thumbsup", "Gefällt mir")
                }
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height < -30 { open() } })
        }
    }

    private func voteButton(_ v: Int, _ t: StoryTrigger, _ symbol: String, _ label: String) -> some View {
        let on = v > 0 ? trip.myVote(for: t) > 0 : trip.myVote(for: t) < 0
        return Button { trip.vote(v, for: t) } label: {
            Image(systemName: on ? symbol + ".fill" : symbol).font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}

/// Vorschau auf eine kommende Geschichte: Thema und Entfernung, kein Titel.
struct TeaserChip: View {
    let trigger: StoryTrigger
    let distance: Double

    var body: some View {
        VStack(spacing: 6) {
            StoryBadge(trigger: trigger, size: 40)
            Text(distance.isFinite ? Fmt.distance(distance) : "–")
                .font(.subheadline.weight(.bold).monospacedDigit())
            Text(trigger.mainTopic?.label ?? "Geschichte")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
        }
        .frame(width: 96)
        .card(padding: 10)
    }
}

/// Was beim Antippen einer Geschichte (Karte, Strecke) aufgeht: Gehörtes im Detail, Ungehörtes nur angeteasert.
struct StorySheet: View {
    @EnvironmentObject var trip: TripController
    let trigger: StoryTrigger

    var body: some View {
        if trip.playedStoryIds.contains(trigger.storyId) || trip.history.contains(where: { $0.trigger.storyId == trigger.storyId }) {
            StoryDetailView(trigger: trigger)
        } else {
            StoryTeaserView(trigger: trigger).presentationDetents([.height(300)])
        }
    }
}

/// Ungehörte Geschichte: Thema, Entfernung, „Jetzt schon anhören“. Der Titel bleibt eine Überraschung.
struct StoryTeaserView: View {
    @EnvironmentObject var trip: TripController
    @Environment(\.dismiss) private var dismiss
    let trigger: StoryTrigger

    private var distance: Double? {
        guard let p = trip.currentPosition else { return nil }
        return Geo.distance(p.lat, p.lon, trigger.lat, trigger.lon)
    }

    private var headline: String {
        let topic = trigger.mainTopic?.label ?? "Eine Geschichte"
        guard let d = distance else { return topic }
        return "\(topic) in \(Fmt.distance(d))"
    }

    private var hint: String {
        if trip.mode != .idle, let d = distance, let speed = trip.lastFix?.speed, speed > 3, trip.allows(trigger) {
            let min = max(1, Int((d / speed / 60).rounded()))
            return "Kommt in etwa \(min) \(min == 1 ? "Minute" : "Minuten") von selbst."
        }
        return trip.allows(trigger) ? "Wird erzählt, wenn du dort vorbeikommst."
                                    : "Thema abgewählt: wird unterwegs nicht von selbst erzählt."
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                StoryBadge(trigger: trigger, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline).font(Theme.title(22))
                    Text(hint).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Button {
                Task { await trip.listenNow(trigger); dismiss() }
            } label: {
                Label("Jetzt schon anhören", systemImage: "play.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white)
                    .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            Text("Der Titel bleibt bis dahin eine Überraschung.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
        .padding(.top, 8)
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
