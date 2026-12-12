import Foundation
import CoreLocation
import Combine
import AVFoundation
import MapKit
import os

/// Zentrale Steuerung einer Fahrt: Standort -> Auslöse-Logik -> Audio.
/// Bewusst unabhängig von der Oberfläche, damit iPhone-UI und später CarPlay
/// dieselbe Instanz benutzen.
@MainActor
final class TripController: ObservableObject {
    static let shared = TripController()

    enum Mode: Equatable { case idle, driving, simulating }

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var triggers: [StoryTrigger] = []
    @Published private(set) var lastFix: Fix?
    @Published private(set) var statusText = "Bereit"
    @Published private(set) var errorText: String?
    @Published private(set) var playedStoryIds: Set<UUID> = []
    /// Was die Geschichten-Pipeline gerade macht (nil = aus).
    @Published private(set) var pipelineText: String?
    /// Themenwahl und gelernte Vorlieben.
    @Published private(set) var profile = InterestProfile.load()
    /// Zuletzt gehörte Geschichte (für Daumen hoch/runter und Rückfragen nach dem Ende).
    @Published private(set) var lastStory: StoryTrigger?
    /// Kurze Rückmeldung für die Oberfläche („Danke“, „Nichts in der Nähe“ …).
    @Published private(set) var toast: String?
    /// Reisetagebuch: alle gehörten Geschichten mit Zeitpunkt, neueste zuerst (ohne Testfahrten).
    @Published private(set) var history: [HeardEntry] = HeardEntry.load()
    /// Gerade zu Ende erzählte Geschichte: der Fahrmodus fragt 15 Sekunden lang nach dem Daumen.
    @Published private(set) var justFinished: StoryTrigger?

    let location = LocationService()
    let player = StoryPlayer()
    lazy var assistant: VoiceAssistant = makeAssistant()
    /// Optionales Ziel (Route von Apple Karten).
    let destination = DestinationRoute()
    /// Straßennetz und wahrscheinliche Strecken voraus.
    private lazy var roads = RoadService(api: api)
    /// Wahrscheinliche Strecken voraus (für Fahrplan und Karte).
    @Published private(set) var routes: [RoutePath] = []

    private let api = SupabaseAPI.fromBundle()
    private let cache = AudioCache()
    private let simulation = SimulatedDrive()
    private var engine: TriggerEngine
    private var loadedCenter: (lat: Double, lon: Double)?
    private var isLoading = false
    private var pipelineBusy = false
    private var lastPipelineCall: (lat: Double, lon: Double, at: Date)?
    private var bag = Set<AnyCancellable>()

    /// Wie weit um den Standort Geschichten geladen werden, und ab welcher Strecke neu geladen wird.
    private let loadRadius = 60_000.0
    private let reloadAfter = 25_000.0

    private static let playedKey = "playedStories"
    private static let triggersFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "triggers.json")

    private init() {
        engine = Self.persistedEngine()
        playedStoryIds = Set(engine.played.keys)
        if let data = try? Data(contentsOf: Self.triggersFile),
           let saved = try? JSONDecoder().decode([StoryTrigger].self, from: data) {
            triggers = saved   // offline weiterfahren mit dem letzten Stand
        }
        location.onFix = { [weak self] fix in self?.handle(fix) }
        simulation.onFix = { [weak self] fix in self?.handle(fix) }
        simulation.isPaused = { [weak self] in self?.player.isActive ?? false }
        player.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        location.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        destination.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        if api == nil { errorText = "Supabase-Key fehlt (ios/Config/Local.xcconfig)." }
        player.onStarted = { [weak self] t in self?.lastStory = t }
        player.onFinished = { [weak self] t in
            self?.lastStory = t
            self?.lastStoryEnded = .now   // die Pause der Häufigkeit zählt ab dem Ende der Geschichte
            self?.offerFeedback(for: t)
        }
        player.onHeard = { [weak self] t in self?.markHeard(t) }
        player.cueProvider = { [weak self] t in self?.cue(for: t) }
        Task { await prefetchCues() }
        player.onDropped = { t in Self.log.notice("NICHT GESPIELT: \(t.storySlug, privacy: .public)") }
        player.onVote = { [weak self] v in self?.vote(v) }
    }

    private func makeAssistant() -> VoiceAssistant {
        let a = VoiceAssistant(api: api)
        a.context = { [weak self] in
            guard let self else { return .init() }
            var pos = self.currentPosition
            if self.askAheadSeconds > 0, let f = self.lastFix { pos = self.projected(f, seconds: self.askAheadSeconds) }
            return .init(storyId: self.player.current?.trigger.storyId ?? self.lastStory?.storyId,
                         lat: pos?.lat, lon: pos?.lon, course: self.heading,
                         speedKmh: (self.lastFix?.speed ?? -1) >= 0 ? self.lastFix!.speed * 3.6 : nil,
                         heardIds: Array(self.playedStoryIds))
        }
        a.onBegin = { [weak self] in self?.player.pauseForInterruption() }
        a.onEnd = { [weak self] in self?.player.resumeAfterInterruption() }
        a.onPlayStory = { [weak self] id in
            guard let self else { return }
            Task {
                if let t = self.triggers.first(where: { $0.storyId == id }) {
                    await self.listenNow(t)
                } else {
                    self.flash("Diese Geschichte habe ich gerade nicht geladen.")
                }
            }
        }
        a.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        return a
    }

    /// Reihen-Auswahl wurde wieder entfernt (Antons Wunsch): alle Geschichten laufen mit,
    /// gesteuert über Themen und Häufigkeit.
    let series = Series.all

    /// Wie oft automatisch erzählt wird (Schieberegler).
    @Published var frequency = Frequency(rawValue: UserDefaults.standard.object(forKey: "frequency") as? Int ?? 2) ?? .balanced {
        didSet { UserDefaults.standard.set(frequency.rawValue, forKey: "frequency") }
    }
    /// Was auf oft gefahrenen Strecken passiert (Einstellungen). Start: „Ab und zu“.
    @Published var knownRouteMode = KnownRouteMode(rawValue: UserDefaults.standard.object(forKey: "knownRouteMode") as? Int ?? 1) ?? .sometimes {
        didSet { UserDefaults.standard.set(knownRouteMode.rawValue, forKey: "knownRouteMode") }
    }
    /// Fahrplan der nächsten Minuten (Erzählfenster), nächste zuerst.
    @Published private(set) var plan: [StoryPlanner.Planned] = []
    /// Du fährst gerade eine bekannte Strecke und ich halte mich deshalb zurück.
    @Published private(set) var knownRouteHolding = false
    private let planner = StoryPlanner()
    private var familiarity = RouteFamiliarity.load()
    private var lastKnownAuto: Date?
    /// In dieser Fahrt schon automatisch gestartet (auch wenn übersprungen): nicht noch einmal von selbst.
    private var startedThisDrive: Set<UUID> = []
    /// Je Wahrzeichen-Bündel höchstens zwei Geschichten pro Fahrt.
    private var bundleCount: [String: Int] = [:]
    private static let maxPerBundle = 2
    private var scores: [UUID: Int] = [:]
    private var lastAutoStart: Date?
    private var lastStoryEnded: Date?
    private var askAheadSeconds: TimeInterval = 0

    /// Wo du in `seconds` Sekunden ungefähr bist (geradeaus mit aktuellem Tempo).
    func projected(_ f: Fix, seconds: TimeInterval) -> (lat: Double, lon: Double) {
        guard let h = heading, f.speed > 2 else { return (f.lat, f.lon) }
        let p = Geo.offset(f.lat, f.lon, bearing: h, meters: f.speed * seconds)
        return (p.lat, p.lon)
    }

    /// Qualität einer Geschichte; die handverlesenen ersten Geschichten ohne Urteil zählen als 8.
    func score(_ t: StoryTrigger) -> Int { scores[t.storyId] ?? 8 }

    /// Wird diese Geschichte unterwegs automatisch erzählt? (Themen, Bewertung, Reihe)
    func allows(_ t: StoryTrigger) -> Bool { profile.allows(t) && series.includes(t) }

    /// Geschichten, die zum Interessenprofil passen (nur diese starten automatisch).
    var wantedTriggers: [StoryTrigger] { triggers.filter(allows) }

    static let log = Logger(subsystem: "de.steinberger.reisefuehrer", category: "fahrt")
    /// Restzeit der Pause zwischen zwei automatischen Geschichten (Häufigkeit), sonst nil.
    var gapRemaining: TimeInterval? {
        guard frequency != .always, frequency.minGap > 0 else { return nil }
        if let item = player.current {
            let rest = (player.duration > 0 ? player.duration : (item.trigger.durationS ?? 90)) - player.elapsed
            return max(0, rest) + frequency.minGap
        }
        guard let end = lastStoryEnded else { return nil }
        let r = frequency.minGap - Date.now.timeIntervalSince(end)
        return r > 0 ? r : nil
    }

    // MARK: - Steuerung

    func startDriving() {
        simulation.stop()
        if mode == .simulating {
            // Die Testfahrt zählt nicht als gehört.
            player.stopAll()
            engine = Self.persistedEngine()
            playedStoryIds = Set(engine.played.keys)
        }
        loadedCenter = nil   // beim ersten GPS-Punkt frisch vom Server laden
        familiarity.startDrive()
        roads.startDrive()
        startedThisDrive = []
        bundleCount = [:]
        location.start()
        mode = .driving
        statusText = "Warte auf GPS …"
    }

    func stop() {
        location.stop()
        simulation.stop()
        player.stopAll()
        if mode == .simulating {
            engine = Self.persistedEngine()
            playedStoryIds = Set(engine.played.keys)
        }
        mode = .idle
        plan = []
        routes = []
        knownRouteHolding = false
        justFinished = nil
        statusText = "Angehalten"
    }

    /// Testfahrt München → Salzburg im Zeitraffer, ohne GPS.
    func startSimulation() async {
        location.stop()
        player.stopAll()
        engine = TriggerEngine()   // eigene, nicht gespeicherte Liste für die Testfahrt
        playedStoryIds = []
        startedThisDrive = []
        bundleCount = [:]
        if triggers.isEmpty {
            statusText = "Lade Geschichten …"
            await reload(lat: 47.85, lon: 12.3, force: true)
        }
        guard !triggers.isEmpty else { statusText = "Keine Geschichten geladen"; return }
        mode = .simulating
        statusText = "Testfahrt läuft"
        simulation.start(triggers: wantedTriggers)
    }

    /// Geschichte von Hand starten (Liste in der App).
    func play(_ trigger: StoryTrigger) async {
        do {
            let file = try await audioFile(for: trigger)
            player.enqueue(trigger, file: file)
        } catch {
            errorText = "Audio nicht geladen: \(error.localizedDescription)"
        }
    }

    /// Sofort erzählen (aus Karte, Liste oder „Noch einmal hören“): unterbricht die laufende Geschichte.
    func listenNow(_ trigger: StoryTrigger) async {
        do {
            let file = try await audioFile(for: trigger)
            player.playNow(trigger, file: file)
        } catch {
            errorText = "Audio nicht geladen: \(error.localizedDescription)"
        }
    }

    /// Beim Öffnen der App schon Geschichten zeigen: um den letzten Standort, sonst entlang der A8.
    func loadInitial() async {
        location.requestOnce()
        // Kurz auf einen Standort warten, dann immer frisch laden (neue Geschichten vom Server).
        for _ in 0..<10 where location.lastLocation == nil { try? await Task.sleep(for: .milliseconds(300)) }
        if let l = location.lastLocation {
            await reload(lat: l.coordinate.latitude, lon: l.coordinate.longitude, force: true)
        }
        if triggers.isEmpty { await reload(lat: 47.85, lon: 12.3, force: true) }
    }

    private var durationCache: [UUID: Double] = [:]

    /// Länge der Geschichte: aus der Datenbank, sonst aus der (vorab geladenen) Audiodatei.
    func duration(for t: StoryTrigger) async -> Double? {
        if let d = t.durationS, d > 0 { return d }
        if let d = durationCache[t.storyId] { return d }
        guard let file = try? await audioFile(for: t),
              let d = try? await AVURLAsset(url: file).load(.duration).seconds, d.isFinite, d > 0 else { return nil }
        durationCache[t.storyId] = d
        return d
    }

    private var derivedHeading: Double?

    /// Fahrtrichtung in Grad: vom GPS, wenn schnell genug, sonst aus den letzten Messungen.
    var heading: Double? {
        guard let f = lastFix else { return nil }
        if f.course >= 0, f.speed >= 3 { return f.course }
        return derivedHeading
    }

    // MARK: - Richtungsansagen

    private static let cueKeys: [String] = ["voraus-nah"] + (1...6).map { "voraus-\($0)" }
        + ["rechts", "links"].flatMap { s in ["\(s)-nah", "\(s)-hinten"] + (1...6).map { "\(s)-\($0)" } }
        + ["norden", "nordosten", "osten", "suedosten", "sueden", "suedwesten", "westen", "nordwesten"].map { "fern-\($0)" }
    private var cueFiles: [String: URL] = [:]

    private var cuesTriedAt: Date?

    private func prefetchCues() async {
        guard let api, cuesTriedAt.map({ Date.now.timeIntervalSince($0) > 300 }) ?? true else { return }
        cuesTriedAt = .now
        for key in Self.cueKeys where cueFiles[key] == nil {
            if let url = try? await cache.file(hash: "cue-v1-\(key)", remote: api.publicAudioURL(path: "cues/\(key).mp3")) {
                cueFiles[key] = url
            }
        }
    }

    /// Wo liegt der Ort einer Geschichte gerade? Nur für Kreis-Auslöser (Punkt = Ort);
    /// die ersten A8-Geschichten sagen links/rechts schon im Text.
    /// Von Hand geschriebene Reihen (A8 Drittes Reich, A95): Ihr Punkt liegt an der Autobahn, nicht am Ort
    /// (z. B. Kehlsteinhaus bei Piding), daher keine Richtungsansage.
    private static let noCuePrefixes = ["a8-ns-", "a95-"]

    func cue(for t: StoryTrigger) -> URL? {
        // Ansage am echten Ort: Kennt der Server die Ortslage (place_lat/lon), gilt sie, sonst der Punkt selbst.
        let realPlace = t.placeLat != nil
        guard t.bearingDeg == nil, realPlace || !Self.noCuePrefixes.contains(where: { t.storySlug.contains($0) }),
              let pos = currentPosition, let h = heading else { return nil }
        let place = t.place
        let d = Geo.distance(pos.lat, pos.lon, place.lat, place.lon)
        // Ferne Orte (Kehlsteinhaus von der A8): nur die Himmelsrichtung, für Wahrzeichen.
        if d > 6_500 {
            guard t.isLandmark, d <= 40_000 else { return nil }
            let dirs = ["norden", "nordosten", "osten", "suedosten", "sueden", "suedwesten", "westen", "nordwesten"]
            let b = Geo.bearing(pos.lat, pos.lon, place.lat, place.lon)
            let key = "fern-" + dirs[Int(((b + 22.5) / 45).rounded(.down)) % 8]
            if cueFiles[key] == nil { Task { await prefetchCues() } }
            return cueFiles[key]
        }
        var rel = Geo.bearing(pos.lat, pos.lon, place.lat, place.lon) - h
        rel = (rel + 540).truncatingRemainder(dividingBy: 360) - 180
        let side = rel < 0 ? "links" : "rechts"
        let km = max(1, min(6, Int((d / 1000).rounded())))
        let key: String
        if abs(rel) < 25 { key = d < 800 ? "voraus-nah" : "voraus-\(km)" }
        else if abs(rel) > 130 { key = "\(side)-hinten" }
        else { key = d < 800 ? "\(side)-nah" : "\(side)-\(km)" }
        if cueFiles[key] == nil { Task { await prefetchCues() } }
        return cueFiles[key]
    }

    /// Wo du gerade bist: letzte Messung der Fahrt, sonst der letzte bekannte Standort.
    var currentPosition: (lat: Double, lon: Double)? {
        if let f = lastFix { return (f.lat, f.lon) }
        if let l = location.lastLocation { return (l.coordinate.latitude, l.coordinate.longitude) }
        return nil
    }

    // MARK: - Ziel

    func setDestination(_ item: MKMapItem) async {
        let pos = currentPosition
        await destination.set(item, from: pos?.lat, pos?.lon)
        if let e = destination.errorText { flash(e) }
    }

    // MARK: - Interessen und Bewertung

    func setTopic(_ topic: Topic, enabled: Bool) {
        if enabled { profile.disabled.remove(topic.rawValue) } else { profile.disabled.insert(topic.rawValue) }
        profile.save()
    }

    /// Daumen hoch (+1) oder runter (−1) für die laufende bzw. zuletzt gehörte Geschichte.
    /// Daumen runter überspringt eine laufende Geschichte.
    func vote(_ v: Int, for story: StoryTrigger? = nil) {
        if story == nil || story?.storyId == justFinished?.storyId { justFinished = nil }
        guard let t = story ?? player.current?.trigger ?? lastStory else { return }
        profile.record(vote: v, for: t)
        profile.save()
        flash(v > 0 ? "Danke! Mehr davon." : "Verstanden, weniger davon.")
        if v < 0, player.current?.trigger.storyId == t.storyId { player.skip() }
        guard let api else { return }
        Task { try? await api.submitFeedback(storyId: t.storyId, vote: v) }
    }

    private var detailsCache: [UUID: SupabaseAPI.StoryDetails] = [:]

    /// Text zum Mitlesen (einmal geladen, dann im Speicher).
    func details(for t: StoryTrigger) async -> SupabaseAPI.StoryDetails? {
        if let d = detailsCache[t.storyId] { return d }
        guard let api, let d = try? await api.storyDetails(id: t.storyId) else { return nil }
        detailsCache[t.storyId] = d
        return d
    }

    var hasSeenOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "onboardingDone") }
        set { UserDefaults.standard.set(newValue, forKey: "onboardingDone"); objectWillChange.send() }
    }

    func requestLocationPermission() { location.requestPermission() }

    func myVote(for t: StoryTrigger) -> Int { profile.votes[t.storyId] ?? 0 }

    // MARK: - „Was ist hier?“

    /// Erzählt sofort die passendste noch nicht gehörte Geschichte in der Nähe.
    /// Nähe zählt am meisten, gelernte Vorlieben verschieben die Wahl um einige Kilometer.
    func whatIsHere() async {
        guard let f = lastFix ?? location.lastLocation.map({ Fix($0) }) else {
            flash(mode == .idle ? "Starte zuerst die Fahrt oder die Testfahrt." : "Ich weiß noch nicht, wo du bist.")
            return
        }
        if triggers.isEmpty { await reload(lat: f.lat, lon: f.lon, force: true) }
        // „Hier“ = der Ort beim Drücken, um die Rechenzeit vorgerückt (gespeicherte Geschichte ~2 s, Live-Antwort ~10 s).
        // Nicht weit voraus und nicht weit hinten: Autobahn 3 km, Landstraße 2 km, Ort/Stand 1,5 km.
        let reach: Double = f.speed >= 25 ? 3_000 : f.speed >= 14 ? 2_000 : 1_500
        let here = projected(f, seconds: 2)
        let ranked = triggers
            .filter { allows($0) && !playedStoryIds.contains($0.storyId) && $0.storyId != player.current?.trigger.storyId }
            .compactMap { t -> (StoryTrigger, Double)? in
                let d = Geo.distance(here.lat, here.lon, t.lat, t.lon)
                guard d <= reach else { return nil }
                return (t, d / 1000 - 0.5 * profile.affinity(t))
            }
            .sorted { $0.1 < $1.1 }
        guard let best = ranked.first?.0 else {
            // Keine fertige, ungehörte Geschichte: live etwas zum Ort erzählen (Claude + Wikipedia-Umgebung)
            // und unterwegs die Pipeline anstoßen, damit bald echte Geschichten da sind.
            if mode == .driving { Task { await askPipeline(f, force: true) } }
            if assistant.isAvailable, assistant.state == .idle {
                flash("Ich schaue, was es hier gibt …")
                let km = String(format: "%.1f", reach / 1000).replacingOccurrences(of: ".", with: ",")
                askAheadSeconds = 10   // die Antwort kommt nach ~10 s: Standort so weit vorrücken
                defer { askAheadSeconds = 0 }
                await assistant.send("Was ist genau hier, wo ich gerade bin? Erzähl mir das Spannendste zu dem Ort oder dem, was ich gerade sehe, höchstens etwa \(km) Kilometer entfernt, nichts weiter weg. Gibt es eine fertige Geschichte genau hier, die ich noch nicht kenne, spiel sie ab.")
            } else {
                flash("Hier in der Nähe habe ich gerade keine neue Geschichte.")
            }
            return
        }
        do {
            let file = try await audioFile(for: best)
            player.playNow(best, file: file)
        } catch {
            errorText = "Audio nicht geladen: \(error.localizedDescription)"
        }
    }

    private func flash(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toast == text { toast = nil }
        }
    }

    /// Erst wenn eine Geschichte wirklich gehört wurde, gilt sie als gehört (Häkchen, 6 h Sperre).
    private func markHeard(_ t: StoryTrigger) {
        engine.markPlayed(t.storyId, at: .now)
        playedStoryIds.insert(t.storyId)
        if mode != .simulating {
            persistPlayed()
            recordHistory(t)
        }
    }

    private func recordHistory(_ t: StoryTrigger) {
        // Dieselbe Geschichte kurz hintereinander (z. B. nochmal gehört) nur einmal eintragen.
        if let first = history.first, first.trigger.storyId == t.storyId, Date.now.timeIntervalSince(first.at) < 15 * 60 { return }
        history.insert(HeardEntry(trigger: t, at: .now), at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
        HeardEntry.save(history)
    }

    func clearHistory() {
        history = []
        HeardEntry.save(history)
    }

    private func offerFeedback(for t: StoryTrigger) {
        guard mode != .idle else { return }
        justFinished = t
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            if self.justFinished?.storyId == t.storyId { self.justFinished = nil }
        }
    }

    func dismissFeedback() { justFinished = nil }

    func resetPlayed() {
        engine.resetPlayed()
        playedStoryIds = []
        if mode != .simulating { persistPlayed() }
    }

    // MARK: - Ablauf

    private func handle(_ fix: Fix) {
        let prev = lastFix
        if let p = lastFix, Geo.distance(p.lat, p.lon, fix.lat, fix.lon) > 30 {
            derivedHeading = Geo.bearing(p.lat, p.lon, fix.lat, fix.lon)
        }
        lastFix = fix
        if mode == .driving { statusText = fix.speed > 1 ? String(format: "%.0f km/h", fix.speed * 3.6) : "Standort ok" }
        if mode == .driving, fix.accuracy >= 0, fix.accuracy < 100 {
            let before = familiarity.thisDrive.count
            familiarity.visit(fix.lat, fix.lon, at: fix.timestamp)
            if familiarity.thisDrive.count != before { familiarity.save() }
        }
        Task { await reload(lat: fix.lat, lon: fix.lon) }
        if mode == .driving { Task { await askPipeline(fix) } }

        // Wartet eine Geschichte noch, während du schon weit weg bist (z. B. schon über der Grenze), passt sie nicht mehr.
        player.dropQueued(reason: "Ort zu weit weg") { t in
            Geo.distance(fix.lat, fix.lon, t.lat, t.lon) > Double(t.radiusM) + 4_000
        }
        replan(fix, prev: prev)
    }

    /// Bekannte Strecke (ab der 3. Fahrt): Darf gerade automatisch etwas Neues kommen?
    private func knownRouteAllows(_ fix: Fix) -> Bool {
        guard mode == .driving, familiarity.isKnown(fix.lat, fix.lon) else { return true }
        guard let gap = knownRouteMode.knownGap else { return false }
        guard let last = lastKnownAuto else { return true }
        return fix.timestamp.timeIntervalSince(last) >= gap
    }

    /// Erzählfenster aller Geschichten in der Gegend berechnen, Fahrplan bauen, und starten, was jetzt dran ist.
    private func replan(_ fix: Fix, prev: Fix?) {
        guard fix.accuracy >= 0, fix.accuracy < 200 else { return }
        let allowed = knownRouteAllows(fix)
        knownRouteHolding = !allowed
        guard allowed else { plan = []; return }
        // Autobahn: große Kreise voll nutzen; Landstraße und Ort: eher das Nahe erzählen.
        let maxReach: Double = fix.speed >= 25 ? 15_000 : fix.speed >= 14 ? 5_000 : 3_000
        let h = heading
        let firstTimeHere = mode != .driving || !familiarity.isKnown(fix.lat, fix.lon)
        // Strecke voraus: mit Ziel die Route, sonst der Straße folgen (Wahrscheinlichkeiten an Kreuzungen),
        // ohne Straßendaten gerade aus.
        let horizon = max(3_000, min(30_000, max(0, fix.speed) * 900))
        if mode == .driving { roads.ensureTiles(lat: fix.lat, lon: fix.lon, heading: h, ahead: horizon) }
        if let r = destination.remaining(from: fix, horizon: horizon) {
            routes = [r]
        } else {
            routes = mode == .driving ? roads.routes(for: fix, heading: h, horizon: horizon) : []
        }
        // Bündel: nur die nächste ungehörte Geschichte eines Wahrzeichens kommt in Frage, höchstens zwei je Fahrt.
        var nextInBundle: [String: Int] = [:]
        for t in wantedTriggers where !playedStoryIds.contains(t.storyId) && !startedThisDrive.contains(t.storyId) {
            if let b = t.bundle { nextInBundle[b] = min(nextInBundle[b] ?? .max, t.bundleOrder ?? 0) }
        }
        var windows: [StoryPlanner.Window] = []
        var seen = Set<UUID>()
        for t in wantedTriggers {
            guard Geo.distance(fix.lat, fix.lon, t.lat, t.lon) <= horizon + Double(t.radiusM) + 2_000,
                  !playedStoryIds.contains(t.storyId), !startedThisDrive.contains(t.storyId),
                  t.storyId != player.current?.trigger.storyId,
                  frequency == .always || score(t) >= frequency.minScore,
                  t.bundle.map({ (bundleCount[$0] ?? 0) < Self.maxPerBundle && (t.bundleOrder ?? 0) == nextInBundle[$0] }) ?? true,
                  var w = planner.window(for: t, fix: fix, prev: prev, heading: h, maxReach: t.isLandmark ? 30_000 : maxReach,
                                         duration: durationCache[t.storyId] ?? t.durationS, routes: routes),
                  seen.insert(t.storyId).inserted else { continue }
            // Wertung: Qualität, deine Themen, wie nah du dem Ort kommst.
            // Erstfahrer: Wahrzeichen zuerst. Nah am Ort: lokale Geschichten gewinnen.
            w.value = Double(score(t)) + 0.7 * profile.affinity(t) + (w.closest < 1_000 ? 1 : w.closest < 3_000 ? 0.5 : 0)
                + (t.isLandmark && firstTimeHere ? 1.5 : 0)
            windows.append(w)
        }
        let gap = frequency.minGap
        var busy: TimeInterval = 0
        if let item = player.current {
            let rest = (player.duration > 0 ? player.duration : (item.trigger.durationS ?? 90)) - player.elapsed
            busy = max(0, rest) + gap + Double(player.queue.count) * 90
        } else if let end = lastStoryEnded {
            busy = max(0, gap - Date.now.timeIntervalSince(end))
        }
        plan = planner.plan(windows, busyUntil: busy, gap: gap, speed: max(0, fix.speed))

        guard let next = plan.first, next.start <= 1, player.current == nil, player.queue.isEmpty,
              assistant.state == .idle else { return }
        if let last = lastAutoStart, fix.timestamp.timeIntervalSince(last) < 5 { return }
        lastAutoStart = fix.timestamp
        if mode == .driving, familiarity.isKnown(fix.lat, fix.lon) { lastKnownAuto = fix.timestamp }
        startedThisDrive.insert(next.trigger.storyId)
        if let b = next.trigger.bundle { bundleCount[b, default: 0] += 1 }
        let place = next.trigger.place
        Self.log.notice("GESTARTET (Fahrplan): \(next.trigger.title, privacy: .public) (\(next.trigger.storySlug, privacy: .public)) bei \(fix.lat, privacy: .public),\(fix.lon, privacy: .public) \(Int(fix.speed * 3.6), privacy: .public) km/h, Ort \(Int(Geo.distance(fix.lat, fix.lon, place.lat, place.lon)), privacy: .public) m, Plan \(self.plan.count, privacy: .public)")
        enqueueAuto(next.trigger)
    }

    private func enqueueAuto(_ t: StoryTrigger) {
        Task {
            do {
                let file = try await audioFile(for: t)
                player.enqueue(t, file: file)
            } catch {
                errorText = "Audio für „\(t.title)“ nicht geladen."
                startedThisDrive.remove(t.storyId)   // beim nächsten Standort noch einmal versuchen
            }
        }
    }

    private func reload(lat: Double, lon: Double, force: Bool = false) async {
        guard let api, !isLoading else { return }
        if !force, let c = loadedCenter, Geo.distance(c.lat, c.lon, lat, lon) < reloadAfter { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await api.triggersNear(lat: lat, lon: lon, radiusM: loadRadius)
            triggers = list
            Self.log.notice("GELADEN: \(list.count, privacy: .public) Geschichten um \(lat, privacy: .public),\(lon, privacy: .public)")
            loadedCenter = (lat, lon)
            errorText = nil
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: Self.triggersFile) }
            Task { await prefetch(list) }   // im Hintergrund, Start wartet nicht darauf
            Task { if let s = try? await api.storyScores(ids: list.map(\.storyId)) { scores.merge(s) { $1 } } }
        } catch {
            errorText = "Geschichten nicht geladen: \(error.localizedDescription)"
        }
    }

    /// Server erzeugt Geschichten für die Strecke voraus (alle ~3 km bzw. 2 Minuten, nie parallel).
    private func askPipeline(_ fix: Fix, force: Bool = false) async {
        guard let api, !api.pipelineToken.isEmpty, !pipelineBusy, fix.accuracy >= 0, fix.accuracy < 100 else { return }
        let moving = fix.speed >= 4
        if !force, let last = lastPipelineCall {
            let moved = Geo.distance(last.lat, last.lon, fix.lat, fix.lon)
            let age = fix.timestamp.timeIntervalSince(last.at)
            let due = moving ? (moved >= 3_000 || (age >= 120 && moved >= 500)) : (moved >= 1_000 || age >= 600)
            guard due else { return }
        }
        pipelineBusy = true
        lastPipelineCall = (fix.lat, fix.lon, fix.timestamp)
        defer { pipelineBusy = false }
        if pipelineText == nil { pipelineText = "Suche Geschichten voraus …" }
        // Strecke schon durchgehört? Dann soll der Server für bekannte Abschnitte Neues nachlegen.
        let unheardNear = wantedTriggers.filter {
            !playedStoryIds.contains($0.storyId) && Geo.distance(fix.lat, fix.lon, $0.lat, $0.lon) < 20_000
        }.count
        // Bekannte Strecke: „Immer Neues“ legt immer nach, „Ab und zu“ nur, wenn bald wieder etwas kommen darf, „Still“ nie.
        let known = familiarity.isKnown(fix.lat, fix.lon)
        let refillAllowed: Bool
        switch knownRouteMode {
        case .always: refillAllowed = true
        case .sometimes: refillAllowed = !known || lastKnownAuto.map { fix.timestamp.timeIntervalSince($0) >= 25 * 60 } ?? true
        case .quiet: refillAllowed = !known
        }
        do {
            let r = try await api.generateAhead(
                lat: fix.lat, lon: fix.lon,
                course: moving && fix.course >= 0 ? fix.course : nil,
                speedKmh: fix.speed >= 0 ? fix.speed * 3.6 : nil,
                refill: unheardNear < 2 && refillAllowed)
            let n = r.newStories ?? 0
            if n > 0 {
                pipelineText = n == 1 ? "1 neue Geschichte voraus" : "\(n) neue Geschichten voraus"
                await reload(lat: fix.lat, lon: fix.lon, force: true)
            } else {
                pipelineText = (r.waiting ?? 0) > 0 ? "Schreibe weitere Geschichten …" : "Nichts Neues voraus"
            }
        } catch {
            pipelineText = "Pipeline: \(error.localizedDescription)"
        }
    }

    /// Alle Dateien in Reichweite vorab laden, damit unterwegs kein Funkloch stört.
    private func prefetch(_ list: [StoryTrigger]) async {
        for t in list {
            _ = try? await audioFile(for: t)
            _ = await duration(for: t)   // für den Fahrplan
        }
    }

    private func audioFile(for t: StoryTrigger) async throws -> URL {
        guard let api else { throw URLError(.userAuthenticationRequired) }
        return try await cache.file(hash: t.audioHash, remote: api.publicAudioURL(path: t.audioPath))
    }

    private static func persistedEngine() -> TriggerEngine {
        let saved = (UserDefaults.standard.dictionary(forKey: playedKey) as? [String: Date]) ?? [:]
        return TriggerEngine(played: Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }))
    }

    private func persistPlayed() {
        let dict = Dictionary(uniqueKeysWithValues: engine.played.map { ($0.key.uuidString, $0.value) })
        UserDefaults.standard.set(dict, forKey: Self.playedKey)
    }

    // MARK: - Für die Anzeige

    /// Geschichten, die von hier aus wirklich noch kommen können, nächste zuerst (für „Nächste Geschichte in …“).
    var nextReachable: [(trigger: StoryTrigger, distance: Double)] {
        // Unterwegs: genau der Fahrplan, also das, was wirklich als Nächstes kommt.
        if mode != .idle { return plan.map { ($0.trigger, $0.distance) } }
        guard let f = currentPosition else { return [] }
        let now = Date.now
        let h = heading
        // Während der Pause zählen nur Geschichten, die man erst nach der Pause erreicht.
        let minDistance = (gapRemaining ?? 0) * max(0, lastFix?.speed ?? 0)
        return upcoming.filter { item in
            guard item.distance >= minDistance else { return false }
            let t = item.trigger
            return allows(t) && !playedStoryIds.contains(t.storyId)
                && (frequency == .always || score(t) >= frequency.minScore)
                && engine.canStillFire(t, lat: f.lat, lon: f.lon, heading: h, now: now)
        }
    }

    /// Nächste Geschichte vor dem Fahrzeug (Luftlinie).
    var upcoming: [(trigger: StoryTrigger, distance: Double)] {
        guard let f = currentPosition else { return triggers.map { ($0, .infinity) } }
        return triggers
            .map { ($0, Geo.distance(f.lat, f.lon, $0.lat, $0.lon)) }
            .sorted { $0.1 < $1.1 }
    }
}
