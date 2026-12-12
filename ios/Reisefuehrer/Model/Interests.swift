import Foundation

/// Die zwölf Themen der Geschichten (gleiche Schlüssel wie `stories.tags` und die Pipeline).
enum Topic: String, CaseIterable, Identifiable, Codable {
    case geschichte, menschenSchicksale = "menschen-schicksale", kriminalfaelleRaetsel = "kriminalfaelle-raetsel"
    case sagenLegenden = "sagen-legenden", katastrophe, wasFastPassiertWaere = "was-fast-passiert-waere"
    case technik, natur, kultur, essenTrinken = "essen-trinken", sport, kinder

    var id: String { rawValue }

    var label: String {
        switch self {
        case .geschichte: "Geschichte"
        case .menschenSchicksale: "Menschen und Schicksale"
        case .kriminalfaelleRaetsel: "Kriminalfälle und Rätsel"
        case .sagenLegenden: "Sagen und Legenden"
        case .katastrophe: "Katastrophen"
        case .wasFastPassiertWaere: "Was fast passiert wäre"
        case .technik: "Technik"
        case .natur: "Natur"
        case .kultur: "Kultur"
        case .essenTrinken: "Essen und Trinken"
        case .sport: "Sport"
        case .kinder: "Für Kinder"
        }
    }

    var symbol: String {
        switch self {
        case .geschichte: "building.columns"
        case .menschenSchicksale: "person.2"
        case .kriminalfaelleRaetsel: "magnifyingglass"
        case .sagenLegenden: "sparkles"
        case .katastrophe: "flame"
        case .wasFastPassiertWaere: "arrow.triangle.branch"
        case .technik: "gearshape.2"
        case .natur: "leaf"
        case .kultur: "theatermasks"
        case .essenTrinken: "fork.knife"
        case .sport: "figure.run"
        case .kinder: "figure.and.child.holdinghands"
        }
    }
}

/// Was der Fahrer hören will: abgewählte Themen und gelernte Vorlieben aus Daumen hoch/runter.
struct InterestProfile: Codable, Equatable {
    var disabled: Set<String> = []
    /// Gewicht je Thema, −3…+3, aus den Bewertungen gelernt.
    var weights: [String: Int] = [:]
    /// Eigene Bewertungen je Geschichte (+1/−1), damit die Anzeige stimmt.
    var votes: [UUID: Int] = [:]

    /// Eine Geschichte wird automatisch gespielt, wenn mindestens eines ihrer Themen gewünscht ist
    /// (Geschichten ohne Themen immer) und sie nicht selbst abgelehnt wurde.
    func allows(_ t: StoryTrigger) -> Bool {
        if votes[t.storyId] == -1 { return false }
        if t.tags.isEmpty { return true }
        return t.tags.contains { !disabled.contains($0) }
    }

    /// Wie gut eine Geschichte zum Profil passt (für „Was ist hier?“).
    func affinity(_ t: StoryTrigger) -> Double {
        guard !t.tags.isEmpty else { return 0 }
        return Double(t.tags.reduce(0) { $0 + (weights[$1] ?? 0) }) / Double(t.tags.count)
    }

    mutating func record(vote: Int, for t: StoryTrigger) {
        let old = votes[t.storyId] ?? 0
        guard old != vote else { return }
        votes[t.storyId] = vote
        for tag in t.tags { weights[tag] = max(-3, min(3, (weights[tag] ?? 0) - old + vote)) }
    }

    private static let key = "interestProfile"
    static func load() -> InterestProfile {
        guard let d = UserDefaults.standard.data(forKey: key),
              let p = try? JSONDecoder().decode(InterestProfile.self, from: d) else { return InterestProfile() }
        return p
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

/// Zufällige Kennung dieser Installation (für Bewertungen, kein Personenbezug).
enum DeviceID {
    static var value: UUID {
        if let s = UserDefaults.standard.string(forKey: "deviceId"), let id = UUID(uuidString: s) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: "deviceId")
        return id
    }
}

/// Wie oft unterwegs erzählt wird: von „ständig“ bis „nur Wichtiges, alle paar Minuten“.
enum Frequency: Int, CaseIterable, Identifiable {
    case always, often, balanced, rare, important
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .always: "Ständig"
        case .often: "Oft"
        case .balanced: "Ausgewogen"
        case .rare: "Selten"
        case .important: "Nur Wichtiges"
        }
    }
    /// Mindestabstand zwischen zwei automatisch erzählten Geschichten.
    /// Jede Stufe unterscheidet sich in Abstand UND Qualitätsschwelle, damit sich alle fünf spürbar anders anfühlen.
    var minGap: TimeInterval {
        switch self {
        case .always: 0
        case .often: 60
        case .balanced: 3 * 60
        case .rare: 6 * 60
        case .important: 10 * 60
        }
    }
    /// Mindest-Qualitätsurteil (1–10) einer Geschichte.
    var minScore: Int {
        switch self {
        case .always: 0
        case .often: 6
        case .balanced: 7
        case .rare: 8
        case .important: 9
        }
    }
    var explanation: String {
        switch self {
        case .always: "Alles, was es am Weg gibt, eine Geschichte nach der anderen."
        case .often: "Fast alles, nur das Schwächste lasse ich weg. Mindestens eine Minute Pause dazwischen."
        case .balanced: "Gute Geschichten, mit etwa drei Minuten Pause dazwischen."
        case .rare: "Nur sehr gute Geschichten, höchstens alle sechs Minuten."
        case .important: "Nur die besten Geschichten, höchstens alle zehn Minuten."
        }
    }
}

/// Geschichten-Reihen: die Reihe „Drittes Reich und Zweiter Weltkrieg“ (Slugs mit „-ns-“)
/// lässt sich einzeln hören oder ausblenden. Beide Reihen nutzen dieselben Themen.
enum Series: String, CaseIterable, Identifiable {
    case all, onlyNS, withoutNS
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "Alle"
        case .onlyNS: "Nur Drittes Reich"
        case .withoutNS: "Ohne Drittes Reich"
        }
    }
    static func isNS(_ t: StoryTrigger) -> Bool { t.storySlug.contains("-ns-") }
    func includes(_ t: StoryTrigger) -> Bool {
        switch self {
        case .all: true
        case .onlyNS: Self.isNS(t)
        case .withoutNS: !Self.isNS(t)
        }
    }
}

/// Was auf Strecken passiert, die du schon oft gefahren bist (ab der dritten Fahrt). Antons Wahl 12.12.: alle drei einstellbar.
enum KnownRouteMode: Int, CaseIterable, Identifiable {
    case always, sometimes, quiet
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .always: "Immer Neues"
        case .sometimes: "Ab und zu"
        case .quiet: "Still"
        }
    }
    var explanation: String {
        switch self {
        case .always: "Auch auf Strecken, die du schon oft gefahren bist, suche ich laufend neue Geschichten und erzähle sie."
        case .sometimes: "Auf Strecken, die du schon oft gefahren bist, erzähle ich höchstens alle halbe Stunde etwas Neues."
        case .quiet: "Auf Strecken, die du schon oft gefahren bist, bleibe ich still. „Was ist hier?“ und Fragen gehen trotzdem."
        }
    }
    /// Mindestabstand zwischen zwei neuen Geschichten auf bekannter Strecke (nil = keine).
    var knownGap: TimeInterval? {
        switch self {
        case .always: 0
        case .sometimes: 30 * 60
        case .quiet: nil
        }
    }
}
