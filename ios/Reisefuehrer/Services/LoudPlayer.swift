import AVFoundation

/// Spielt eine Audiodatei lauter ab: Vorverstärkung plus Peak-Limiter (Apple-Effekt), damit die Stimme
/// (gemessen ca. −19 LUFS, Spitzen −1,7 dBTP) etwa so laut klingt wie Musik (−14 LUFS bei Spotify/Apple Music),
/// ohne zu übersteuern. Ersatz für AVAudioPlayer im Umfang, den StoryPlayer und VoiceAssistant brauchen.
@MainActor
final class LoudPlayer {
    /// Vorverstärkung in dB (Einstellung „Stimme lauter“, Standard +6 dB ≈ −13 LUFS nach dem Limiter).
    static var gainDB: Float {
        Float((UserDefaults.standard.object(forKey: "voiceGainDB") as? Double) ?? 6)
    }

    var onFinish: (@MainActor (LoudPlayer) -> Void)?
    let duration: TimeInterval
    private(set) var isPlaying = false
    var volume: Float {
        get { node.volume }
        set { node.volume = newValue }
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let limiter: AVAudioUnitEffect
    private let file: AVAudioFile
    private var tempFile: URL?
    private var sampleRate: Double { file.processingFormat.sampleRate }
    private var segmentStart: TimeInterval = 0   // Zeitpunkt in der Datei, ab dem das laufende Segment geplant ist
    private var scheduled = false
    private var token = 0
    private var pausedAt: TimeInterval = 0
    private var configObserver: NSObjectProtocol?

    init(contentsOf url: URL) throws {
        file = try AVAudioFile(forReading: url)
        duration = Double(file.length) / file.processingFormat.sampleRate
        limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(node)
        engine.attach(limiter)
        engine.connect(node, to: limiter, format: file.processingFormat)
        engine.connect(limiter, to: engine.mainMixerNode, format: file.processingFormat)
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, Self.gainDB, 0)
        engine.prepare()
        // Routenwechsel (Bluetooth, CarPlay) hält die Engine an: dann an derselben Stelle weiterspielen.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleConfigurationChange() }
        }
    }

    convenience init(data: Data) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "antwort-\(UUID().uuidString).mp3")
        try data.write(to: url)
        try self.init(contentsOf: url)
        tempFile = url
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        if let tempFile { try? FileManager.default.removeItem(at: tempFile) }
    }

    /// Aktuelle Position in Sekunden.
    var currentTime: TimeInterval {
        get {
            guard isPlaying, let render = node.lastRenderTime, let t = node.playerTime(forNodeTime: render) else {
                return pausedAt
            }
            let pos = segmentStart + max(0, Double(t.sampleTime) / t.sampleRate)
            return min(duration, pos)
        }
        set {
            let target = max(0, min(duration, newValue))
            let wasPlaying = isPlaying
            schedule(from: target)
            pausedAt = target
            if wasPlaying { startNode(at: nil) }
        }
    }

    @discardableResult
    func play() -> Bool { start(at: nil) }

    /// Startet nach `delay` Sekunden, auf der gemeinsamen Host-Uhr (Ansage und Geschichte bleiben im Takt).
    @discardableResult
    func play(afterDelay delay: TimeInterval) -> Bool {
        start(at: AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: max(0, delay))))
    }

    func pause() {
        guard isPlaying else { return }
        pausedAt = currentTime
        isPlaying = false
        // Neu planen statt node.pause(): so überlebt die Position auch ein Anhalten der Engine.
        schedule(from: pausedAt)
    }

    func stop() {
        token += 1
        isPlaying = false
        scheduled = false
        node.stop()
        engine.stop()
    }

    // MARK: - Intern

    private func start(at time: AVAudioTime?) -> Bool {
        if isPlaying, !engine.isRunning {   // Engine wurde von außen angehalten (Unterbrechung)
            isPlaying = false
            scheduled = false
        }
        guard !isPlaying else { return true }
        if !engine.isRunning {
            do { try engine.start() } catch {
                print("Audio-Engine startet nicht: \(error)")
                return false
            }
        }
        if !scheduled { schedule(from: pausedAt) }
        startNode(at: time)
        return true
    }

    private func startNode(at time: AVAudioTime?) {
        isPlaying = true
        node.play(at: time)
    }

    private func schedule(from seconds: TimeInterval) {
        token += 1
        let myToken = token
        node.stop()
        segmentStart = seconds
        let startFrame = AVAudioFramePosition(seconds * sampleRate)
        let frames = file.length - startFrame
        guard frames > 0 else { scheduled = false; return }
        scheduled = true
        node.scheduleSegment(file, startingFrame: startFrame, frameCount: AVAudioFrameCount(frames), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, myToken == self.token, self.isPlaying else { return }
                    self.isPlaying = false
                    self.scheduled = false
                    self.pausedAt = self.duration
                    self.onFinish?(self)
                }
            }
        }
    }

    private func handleConfigurationChange() {
        let wasPlaying = isPlaying
        let pos = wasPlaying ? currentTime : pausedAt
        isPlaying = false
        schedule(from: pos)
        pausedAt = pos
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            startNode(at: nil)
        }
    }
}
