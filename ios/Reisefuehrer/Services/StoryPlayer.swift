import Foundation
import AVFoundation
import MediaPlayer
import os

/// Spielt Geschichten nacheinander ab. Andere Audioquellen (Musik, Navigation)
/// werden leiser gestellt statt gestoppt und laufen danach normal weiter.
@MainActor
final class StoryPlayer: NSObject, ObservableObject {
    struct Item: Identifiable, Equatable {
        let trigger: StoryTrigger
        let file: URL
        let queuedAt: Date
        var id: UUID { trigger.storyId }
    }

    @Published private(set) var current: Item?
    @Published private(set) var queue: [Item] = []
    @Published private(set) var isPaused = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0

    /// Geschichten, die länger als das in der Warteschlange stehen, passen nicht mehr zum Ort.
    var maxQueueAge: TimeInterval = 15 * 60
    /// Von iOS unterbrochen (Navi-Ansage, Anruf, andere App) und noch nicht fortgesetzt.
    private var pausedByInterruption = false
    private var interruptionWatchdog: Task<Void, Never>?
    var onFinished: ((StoryTrigger) -> Void)?
    /// Geschichte gilt als gehört: zu Ende gespielt, zu mindestens 75 % gehört oder bewusst übersprungen.
    var onHeard: ((StoryTrigger) -> Void)?
    /// Geschichte wurde nicht gespielt (zu lange in der Warteschlange, Datei defekt).
    var onDropped: ((StoryTrigger) -> Void)?
    /// Kurze Richtungsansage vor der Geschichte („Schau mal nach rechts.“), wird beim Start bestimmt.
    var cueProvider: ((StoryTrigger) -> URL?)?
    private var cuePlayer: LoudPlayer?
    var onStarted: ((StoryTrigger) -> Void)?
    /// Daumen hoch/runter vom Sperrbildschirm, Lenkrad oder CarPlay.
    var onVote: ((Int) -> Void)?

    private var player: LoudPlayer?
    private var timer: Timer?
    private let session = AVAudioSession.sharedInstance()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption(_:)),
                                               name: AVAudioSession.interruptionNotification, object: session)
        setupRemoteCommands()
    }

    var isActive: Bool { current != nil }

    private static let log = Logger(subsystem: "de.steinberger.reisefuehrer", category: "audio")

    /// Wartende Geschichten verwerfen, die nicht mehr passen (z. B. Ort längst vorbei).
    func dropQueued(reason: String, where shouldDrop: (StoryTrigger) -> Bool) {
        let gone = queue.filter { shouldDrop($0.trigger) }
        guard !gone.isEmpty else { return }
        for i in gone {
            Self.log.notice("VERWORFEN: \(i.trigger.storySlug, privacy: .public) (\(reason, privacy: .public))")
            onDropped?(i.trigger)
        }
        queue.removeAll { item in gone.contains { $0.id == item.id } }
    }

    func enqueue(_ trigger: StoryTrigger, file: URL) {
        guard current?.id != trigger.storyId, !queue.contains(where: { $0.id == trigger.storyId }) else { return }
        queue.append(Item(trigger: trigger, file: file, queuedAt: .now))
        if current == nil { playNext() }
    }

    /// Sofort abspielen: unterbricht die laufende Geschichte („Was ist hier?“).
    func playNow(_ trigger: StoryTrigger, file: URL) {
        queue.removeAll { $0.id == trigger.storyId }
        queue.insert(Item(trigger: trigger, file: file, queuedAt: .now), at: 0)
        if current != nil {
            player?.stop()
            finishCurrent(completed: false)
        } else {
            playNext()
        }
    }

    /// Kurz anhalten, z. B. während einer Sprachfrage, und danach weiterspielen.
    func pauseForInterruption() {
        guard let player, player.isPlaying else { return }
        player.pause()
        isPaused = true
        updateNowPlaying()
    }

    func resumeAfterInterruption() {
        guard let player, isPaused else { return }
        try? activateSession()
        player.play()
        upgradeToPauseIfNeeded()
        isPaused = false
        updateNowPlaying()
    }

    /// Um einige Sekunden zurück- oder vorspulen.
    func seek(by seconds: TimeInterval) {
        guard let p = player else { return }
        p.currentTime = max(0, min(p.duration - 0.5, p.currentTime + seconds))
        elapsed = p.currentTime
        progress = p.duration > 0 ? p.currentTime / p.duration : 0
        updateNowPlaying()
    }

    func skip() {
        if let t = current?.trigger { onHeard?(t) }   // bewusst übersprungen zählt als gehört
        player?.stop()
        finishCurrent(completed: false)
    }

    func togglePause() {
        guard let player else { return }
        pausedByInterruption = false
        interruptionWatchdog?.cancel()
        if player.isPlaying { player.pause(); isPaused = true } else { try? activateSession(); player.play(); isPaused = false }
        updateNowPlaying()
    }

    func stopAll() {
        queue.removeAll()
        player?.stop()
        player = nil
        current = nil
        deactivateSession()
        updateNowPlaying()
    }

    // MARK: - Ablauf

    private func playNext() {
        let stale = queue.filter { Date.now.timeIntervalSince($0.queuedAt) > maxQueueAge }
        for i in stale {
            Self.log.notice("VERWORFEN: \(i.trigger.storySlug, privacy: .public) (zu alt)")
            onDropped?(i.trigger)
        }
        queue.removeAll { Date.now.timeIntervalSince($0.queuedAt) > maxQueueAge }
        guard !queue.isEmpty else {
            current = nil
            deactivateSession()
            updateNowPlaying()
            return
        }
        let item = queue.removeFirst()
        do {
            try activateSession()
            let p = try LoudPlayer(contentsOf: item.file)
            p.onFinish = { [weak self] finished in
                guard let self, finished === self.player else { return }   // Ende der Ansage ist nicht das Ende der Geschichte
                self.finishCurrent(completed: true)
            }
            // Für automatische Tests im Simulator: -muteAudio YES
            if UserDefaults.standard.bool(forKey: "muteAudio") { p.volume = 0 }
            player = p
            current = item
            isPaused = false
            if let cueURL = cueProvider?(item.trigger), let cp = try? LoudPlayer(contentsOf: cueURL) {
                // Ansage sofort, Geschichte direkt danach (gleiche Uhr, keine Lücke).
                if UserDefaults.standard.bool(forKey: "muteAudio") { cp.volume = 0 }
                cuePlayer = cp
                cp.play(afterDelay: 0.05)
                p.play(afterDelay: 0.05 + cp.duration + 0.35)
                Self.log.notice("ANSAGE: \(cueURL.lastPathComponent, privacy: .public)")
            } else {
                p.play()
            }
            upgradeToPauseIfNeeded()
            Self.log.notice("START: \(item.trigger.storySlug, privacy: .public) Warteschlange \(self.queue.count, privacy: .public)")
            onStarted?(item.trigger)
            startProgressTimer()
            updateNowPlaying()
        } catch {
            print("Abspielen fehlgeschlagen: \(error)")
            onDropped?(item.trigger)
            current = nil
            playNext()
        }
    }

    private func finishCurrent(completed: Bool) {
        cuePlayer?.stop(); cuePlayer = nil
        timer?.invalidate()
        interruptionWatchdog?.cancel()
        pausedByInterruption = false
        if let t = current?.trigger {
            Self.log.notice("ENDE: \(t.storySlug, privacy: .public) vollständig=\(completed, privacy: .public)")
            if completed || progress >= 0.75 { onHeard?(t) }
            onFinished?(t)
        }
        player?.stop()   // Audio-Engine wirklich anhalten, sonst lässt iOS die Session nicht los (Musik bleibt aus)
        player = nil
        progress = 0
        current = nil
        playNext()
    }

    // MARK: - Audio-Session

    private var wantsPauseMusic: Bool { (UserDefaults.standard.object(forKey: "pauseMusic") as? Bool) ?? true }

    func activateSession(forceMix: Bool = false) throws {
        // .spokenAudio + duckOthers: Musik wird leiser; Podcasts/Hörbücher pausieren.
        // Navigationsansagen anderer Apps ducken uns ihrerseits.
        // Einstellung „Musik pausieren“: Musik hält an und läuft danach weiter. Im Hintergrund lässt iOS
        // eine App, die gerade nichts abspielt, andere nicht unterbrechen (Fehler cannotInterruptOthers).
        // Dann starten wir leiser gestellt und schalten direkt nach Abspielbeginn auf Pausieren um
        // (upgradeToPauseIfNeeded), denn eine App, die bereits spielt, darf das.
        if !forceMix, wantsPauseMusic {
            do {
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
                try session.setActive(true)
                needsPauseUpgrade = false
                Self.log.notice("SESSION: Musik pausiert")
                return
            } catch {
                needsPauseUpgrade = true
                Self.log.notice("SESSION: Pausieren beim Start nicht erlaubt (\((error as NSError).code, privacy: .public)), erst leiser")
            }
        } else {
            needsPauseUpgrade = false
        }
        try session.setCategory(.playback, mode: .spokenAudio,
                                options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try session.setActive(true)
    }

    private var needsPauseUpgrade = false

    /// Nach Abspielbeginn: von „leiser“ auf „Musik pausieren“ umschalten, falls das vorher nicht ging.
    private func upgradeToPauseIfNeeded() {
        guard needsPauseUpgrade, wantsPauseMusic else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.needsPauseUpgrade else { return }
            do {
                try self.session.setCategory(.playback, mode: .spokenAudio, options: [])
                try self.session.setActive(true)
                self.needsPauseUpgrade = false
                Self.log.notice("SESSION: nachträglich auf Musik pausieren umgeschaltet")
            } catch {
                Self.log.notice("SESSION: Umschalten auf Pausieren fehlgeschlagen (\((error as NSError).code, privacy: .public)), bleibt leiser")
                try? self.session.setCategory(.playback, mode: .spokenAudio,
                                              options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            }
        }
    }

    private func deactivateSession() {
        // Andere Apps wieder auf volle Lautstärke bringen bzw. pausierte Musik weiterlaufen lassen.
        // Läuft noch eine Audio-Engine aus, meldet iOS „busy“: dann kurz danach noch einmal versuchen.
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            Self.log.notice("SESSION: freigegeben, Musik darf weiter")
        } catch {
            Self.log.notice("SESSION: Freigeben fehlgeschlagen (\((error as NSError).code, privacy: .public)), neuer Versuch")
            Task { @MainActor [weak self] in
                for delay in [0.3, 1.0, 2.5] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self, self.current == nil else { return }
                    if (try? self.session.setActive(false, options: .notifyOthersOnDeactivation)) != nil {
                        Self.log.notice("SESSION: freigegeben (2. Versuch)")
                        return
                    }
                }
            }
        }
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        Task { @MainActor in
            switch type {
            case .began:
                guard current != nil else { break }
                if !isPaused { pausedByInterruption = true }
                player?.pause(); cuePlayer?.stop(); cuePlayer = nil
                isPaused = true
                // Kommt kein Ende (z. B. Musik-App hat übernommen), nach 20 s gemischt weiterspielen,
                // statt dass die Warteschlange stehen bleibt.
                interruptionWatchdog?.cancel()
                interruptionWatchdog = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled, let self, self.pausedByInterruption else { return }
                    self.resumeFromInterruption(forceMix: true)
                }
            case .ended:
                // Auch ohne „shouldResume“ weiterspielen, wenn iOS uns unterbrochen hat
                // (Navi-Ansagen setzen das Flag oft nicht).
                if pausedByInterruption {
                    try? await Task.sleep(for: .milliseconds(400))
                    resumeFromInterruption(forceMix: false)
                }
            @unknown default: break
            }
            updateNowPlaying()
        }
    }

    private func resumeFromInterruption(forceMix: Bool) {
        interruptionWatchdog?.cancel()
        guard let player, pausedByInterruption else { return }
        do {
            try activateSession(forceMix: forceMix)
        } catch {
            try? activateSession(forceMix: true)
        }
        if player.play() {
            if !forceMix { upgradeToPauseIfNeeded() }
            pausedByInterruption = false
            isPaused = false
            Self.log.notice("FORTGESETZT nach Unterbrechung (gemischt=\(forceMix, privacy: .public))")
        }
        updateNowPlaying()
    }

    private func startProgressTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player, p.duration > 0 else { return }
                self.progress = p.currentTime / p.duration
                self.elapsed = p.currentTime
                self.duration = p.duration
            }
        }
    }

    // MARK: - Sperrbildschirm, Lenkradtasten, später CarPlay

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.nextTrackCommand.isEnabled = true
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip() }; return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePause() }; return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPaused == false { self?.togglePause() } }; return .success
        }
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPaused == true { self?.togglePause() } }; return .success
        }
        c.likeCommand.isEnabled = true
        c.likeCommand.localizedTitle = "Gefällt mir"
        c.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onVote?(1) }; return .success
        }
        c.dislikeCommand.isEnabled = true
        c.dislikeCommand.localizedTitle = "Gefällt mir nicht"
        c.dislikeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onVote?(-1) }; return .success
        }
    }

    private func updateNowPlaying() {
        guard let item = current, let p = player else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.trigger.title,
            MPMediaItemPropertyArtist: item.trigger.placeName,
            MPMediaItemPropertyAlbumTitle: "Reiseführer",
            MPMediaItemPropertyPlaybackDuration: p.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: p.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: p.isPlaying ? 1.0 : 0.0,
        ]
    }
}


