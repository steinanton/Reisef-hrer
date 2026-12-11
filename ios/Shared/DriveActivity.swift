import ActivityKit
import AppIntents
import Foundation

/// Live Activity einer Fahrt: Sperrbildschirm und Dynamic Island.
/// Wird von der App und von der Widget-Erweiterung gemeinsam benutzt.
struct DriveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case quiet, playing, paused, feedback, listening, thinking, speaking }
        var phase: Phase
        /// Titel der laufenden (oder gerade gehörten) Geschichte; nil in der Ruhe.
        var title: String?
        var place: String?
        /// SF-Symbol des Themas.
        var symbol: String
        /// Für den Fortschrittsbalken ohne ständige Updates (nur beim Abspielen gesetzt).
        var startedAt: Date?
        var endsAt: Date?
        /// Stand beim Pausieren (0…1).
        var progress: Double
        /// „Nächste Geschichte in etwa 6 km“ in der Ruhe.
        var nextText: String?
        var heardCount: Int
    }
    var isTest: Bool
}

/// Was ein Knopf in der Live Activity auslöst. Ausgeführt wird es in der App (LiveActivityIntent).
enum DriveAction: String {
    case whatIsHere, togglePause, skip, tellMore, voteUp, voteDown, stop, ask
}

/// Brücke zur App: die App setzt den Handler beim Start, die Widget-Erweiterung nicht.
enum DriveActionBridge {
    @MainActor static var handler: ((DriveAction) async -> Void)?
}

struct DriveActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Reiseführer-Aktion"
    static var isDiscoverable = false

    @Parameter(title: "Aktion") var action: String

    init() {}
    init(_ action: DriveAction) { self.action = action.rawValue }

    func perform() async throws -> some IntentResult {
        if let a = DriveAction(rawValue: action) { await DriveActionBridge.handler?(a) }
        return .result()
    }
}

/// „Frage stellen“ vom Sperrbildschirm: ab iOS 18 darf eine Live Activity damit das Mikrofon starten.
@available(iOS 18.0, *)
struct AskFromLockScreenIntent: AudioRecordingIntent {
    static var title: LocalizedStringResource = "Frage stellen"
    static var isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        await DriveActionBridge.handler?(.ask)
        return .result()
    }
}
