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
    var maxQueueAge: TimeInterval = 4 * 60
    var onFinished: ((StoryTrigger) -> Void)?
    var onStarted: ((StoryTrigger) -> Void)?
    /// Daumen hoch/runter vom Sperrbildschirm, Lenkrad oder CarPlay.
    var onVote: ((Int) -> Void)?

    private var player: AVAudioPlayer?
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
        player?.stop()
        finishCurrent(completed: false)
    }

    func togglePause() {
        guard let player else { return }
        if player.isPlaying { player.pause(); isPaused = true } else { player.play(); isPaused = false }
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
        for i in stale { Self.log.notice("VERWORFEN: \(i.trigger.storySlug, privacy: .public) (zu alt)") }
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
            let p = try AVAudioPlayer(contentsOf: item.file)
            p.delegate = self
            p.prepareToPlay()
            // Für automatische Tests im Simulator: -muteAudio YES
            if UserDefaults.standard.bool(forKey: "muteAudio") { p.volume = 0 }
            player = p
            current = item
            isPaused = false
            p.play()
            Self.log.notice("START: \(item.trigger.storySlug, privacy: .public) Warteschlange \(self.queue.count, privacy: .public)")
            onStarted?(item.trigger)
            startProgressTimer()
            updateNowPlaying()
        } catch {
            print("Abspielen fehlgeschlagen: \(error)")
            current = nil
            playNext()
        }
    }

    private func finishCurrent(completed: Bool) {
        timer?.invalidate()
        if let t = current?.trigger {
            Self.log.notice("ENDE: \(t.storySlug, privacy: .public) vollständig=\(completed, privacy: .public)")
            onFinished?(t)
        }
        player = nil
        progress = 0
        current = nil
        playNext()
    }

    // MARK: - Audio-Session

    func activateSession() throws {
        // .spokenAudio + duckOthers: Musik wird leiser; Podcasts/Hörbücher pausieren.
        // Navigationsansagen anderer Apps ducken uns ihrerseits.
        // Einstellung „Musik pausieren“: Musik hält an und läuft danach weiter. Klappt das nicht
        // (iOS lässt es im Hintergrund nicht immer zu), wird die Musik wie sonst leiser gestellt.
        if (UserDefaults.standard.object(forKey: "pauseMusic") as? Bool) ?? true {
            do {
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
                try session.setActive(true)
                return
            } catch {
                print("Musik pausieren ging nicht, stelle leiser: \(error)")
            }
        }
        try session.setCategory(.playback, mode: .spokenAudio,
                                options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try session.setActive(true)
    }

    private func deactivateSession() {
        // Andere Apps wieder auf volle Lautstärke bringen.
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        Task { @MainActor in
            switch type {
            case .began:
                isPaused = true
            case .ended:
                let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
                if opts.contains(.shouldResume), let player {
                    try? activateSession()
                    player.play()
                    isPaused = false
                }
            @unknown default: break
            }
            updateNowPlaying()
        }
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

extension StoryPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finishCurrent(completed: flag) }
    }
}
