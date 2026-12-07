import Foundation
import CoreLocation
import Combine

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

    let location = LocationService()
    let player = StoryPlayer()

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
        if api == nil { errorText = "Supabase-Key fehlt (ios/Config/Local.xcconfig)." }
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
        statusText = "Angehalten"
    }

    /// Testfahrt München → Salzburg im Zeitraffer, ohne GPS.
    func startSimulation() async {
        location.stop()
        player.stopAll()
        engine = TriggerEngine()   // eigene, nicht gespeicherte Liste für die Testfahrt
        playedStoryIds = []
        if triggers.isEmpty {
            statusText = "Lade Geschichten …"
            await reload(lat: 47.85, lon: 12.3, force: true)
        }
        guard !triggers.isEmpty else { statusText = "Keine Geschichten geladen"; return }
        mode = .simulating
        statusText = "Testfahrt läuft"
        simulation.start(triggers: triggers)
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

    func resetPlayed() {
        engine.resetPlayed()
        playedStoryIds = []
        if mode != .simulating { persistPlayed() }
    }

    // MARK: - Ablauf

    private func handle(_ fix: Fix) {
        lastFix = fix
        if mode == .driving { statusText = fix.speed > 1 ? String(format: "%.0f km/h", fix.speed * 3.6) : "Standort ok" }
        Task { await reload(lat: fix.lat, lon: fix.lon) }
        if mode == .driving { Task { await askPipeline(fix) } }

        let fired = engine.update(with: fix, triggers: triggers)
        guard !fired.isEmpty else { return }
        playedStoryIds.formUnion(fired.map(\.storyId))
        if mode == .driving { persistPlayed() }
        for t in fired {
            Task {
                do {
                    let file = try await audioFile(for: t)
                    player.enqueue(t, file: file)
                } catch {
                    errorText = "Audio für „\(t.title)“ nicht geladen."
                }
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
            loadedCenter = (lat, lon)
            errorText = nil
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: Self.triggersFile) }
            Task { await prefetch(list) }   // im Hintergrund, Start wartet nicht darauf
        } catch {
            errorText = "Geschichten nicht geladen: \(error.localizedDescription)"
        }
    }

    /// Server erzeugt Geschichten für die Strecke voraus (alle ~3 km bzw. 2 Minuten, nie parallel).
    private func askPipeline(_ fix: Fix) async {
        guard let api, !api.pipelineToken.isEmpty, !pipelineBusy, fix.accuracy >= 0, fix.accuracy < 100 else { return }
        let moving = fix.speed >= 4
        if let last = lastPipelineCall {
            let moved = Geo.distance(last.lat, last.lon, fix.lat, fix.lon)
            let age = fix.timestamp.timeIntervalSince(last.at)
            let due = moving ? (moved >= 3_000 || (age >= 120 && moved >= 500)) : (moved >= 1_000 || age >= 600)
            guard due else { return }
        }
        pipelineBusy = true
        lastPipelineCall = (fix.lat, fix.lon, fix.timestamp)
        defer { pipelineBusy = false }
        if pipelineText == nil { pipelineText = "Suche Geschichten voraus …" }
        do {
            let r = try await api.generateAhead(
                lat: fix.lat, lon: fix.lon,
                course: moving && fix.course >= 0 ? fix.course : nil,
                speedKmh: fix.speed >= 0 ? fix.speed * 3.6 : nil)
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
        for t in list { _ = try? await audioFile(for: t) }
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

    /// Nächste Geschichte vor dem Fahrzeug (Luftlinie).
    var upcoming: [(trigger: StoryTrigger, distance: Double)] {
        guard let f = lastFix else { return triggers.map { ($0, .infinity) } }
        return triggers
            .map { ($0, Geo.distance(f.lat, f.lon, $0.lat, $0.lon)) }
            .sorted { $0.1 < $1.1 }
    }
}
