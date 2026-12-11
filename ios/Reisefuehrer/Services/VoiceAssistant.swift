import Foundation
import AVFoundation
import Speech

/// Sprachchat: Frage per Mikrofon (Spracherkennung auf dem iPhone), Antwort von Claude,
/// vorgelesen mit Leons Stimme (oder der iPhone-Stimme, falls keine Audiodatei kommt).
/// Eine laufende Geschichte wird angehalten und danach fortgesetzt.
@MainActor
final class VoiceAssistant: NSObject, ObservableObject {
    enum State: Equatable { case idle, listening, thinking, speaking }

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let fromUser: Bool
        let text: String
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var messages: [Message] = []
    @Published private(set) var errorText: String?

    /// Liefert Kontext für die Frage: Geschichte, um die es geht, und Standort.
    struct Context { var storyId: UUID?; var lat: Double?; var lon: Double?; var course: Double?; var speedKmh: Double?; var heardIds: [UUID] = [] }
    var context: () -> Context = { Context() }
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    /// Der Chat möchte eine Geschichte abspielen (nach der gesprochenen Antwort).
    var onPlayStory: (UUID) -> Void = { _ in }
    private var pendingPlay: UUID?

    private let api: SupabaseAPI?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var player: AVAudioPlayer?
    private let synth = AVSpeechSynthesizer()
    private var silenceTimer: Timer?

    init(api: SupabaseAPI?) {
        self.api = api
        super.init()
        synth.delegate = self
    }

    var isAvailable: Bool { api != nil && !(api?.pipelineToken.isEmpty ?? true) }

    /// Mikrofon-Knopf: startet das Zuhören bzw. schickt die Frage ab.
    func toggle() {
        switch state {
        case .idle: Task { await startListening() }
        case .listening: finishListening()
        case .thinking, .speaking: cancel()
        }
    }

    func cancel() {
        pendingPlay = nil
        guard state != .idle else { return }
        stopRecognition()
        player?.stop(); player = nil
        synth.stopSpeaking(at: .immediate)
        endConversationTurn()
    }

    func clear() { messages = []; transcript = ""; errorText = nil }

    // MARK: - Zuhören

    private func startListening() async {
        errorText = nil
        guard isAvailable else { errorText = "Der Chat braucht den Pipeline-Zugang (Local.xcconfig)."; return }
        guard await Self.requestPermissions() else {
            errorText = "Mikrofon oder Spracherkennung nicht erlaubt – bitte in den Einstellungen freigeben."
            return
        }
        guard let recognizer, recognizer.isAvailable else { errorText = "Spracherkennung gerade nicht verfügbar."; return }
        onBegin()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                    options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            request = req
            transcript = ""

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in
                req?.append(buffer)
            }
            engine.prepare()
            try engine.start()
            state = .listening

            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.restartSilenceTimer()
                        if result.isFinal { self.finishListening() }
                    } else if error != nil, self.state == .listening {
                        self.finishListening()
                    }
                }
            }
            restartSilenceTimer(after: 6)
        } catch {
            errorText = "Mikrofon: \(error.localizedDescription)"
            stopRecognition()
            endConversationTurn()
        }
    }

    /// Nach 1,8 s Stille gilt die Frage als fertig.
    private func restartSilenceTimer(after seconds: TimeInterval = 1.8) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in if self?.state == .listening { self?.finishListening() } }
        }
    }

    private func finishListening() {
        guard state == .listening else { return }
        stopRecognition()
        let q = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { endConversationTurn(); return }
        Task { await send(q) }
    }

    private func stopRecognition() {
        silenceTimer?.invalidate()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil; task = nil
    }

    // MARK: - Fragen und antworten

    /// Frage auch per Text (Simulator, Tests).
    /// „Erzähl mir mehr“ zur laufenden bzw. zuletzt gehörten Geschichte.
    func tellMore() async {
        guard state == .idle || state == .speaking else { return }
        if state == .speaking { cancel() }
        await send("Erzähl mir mehr.", more: true)
    }

    func send(_ question: String, more: Bool = false) async {
        guard let api else { return }
        if state == .idle { onBegin() }
        messages.append(Message(fromUser: true, text: question))
        state = .thinking
        let history = messages.dropLast().suffix(6).map {
            SupabaseAPI.ChatTurn(role: $0.fromUser ? "user" : "assistant", text: $0.text)
        }
        let ctx = context()
        do {
            let r = try await api.ask(question: question, storyId: ctx.storyId, lat: ctx.lat, lon: ctx.lon,
                                      course: ctx.course, speedKmh: ctx.speedKmh, more: more,
                                      heardIds: ctx.heardIds, history: Array(history))
            messages.append(Message(fromUser: false, text: r.text))
            pendingPlay = r.playStoryId
            speak(r.text, audio: r.audio)
        } catch {
            errorText = "Keine Antwort: \(error.localizedDescription)"
            endConversationTurn()
        }
    }

    private func speak(_ text: String, audio: Data?) {
        state = .speaking
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        if let audio, let p = try? AVAudioPlayer(data: audio) {
            p.delegate = self
            player = p
            p.play()
        } else {
            let u = AVSpeechUtterance(string: text)
            u.voice = AVSpeechSynthesisVoice(language: "de-DE")
            synth.speak(u)
        }
    }

    private func endConversationTurn() {
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onEnd()
        if let id = pendingPlay {
            pendingPlay = nil
            onPlayStory(id)
        }
    }

    private static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }
}

extension VoiceAssistant: AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.player = nil; self.endConversationTurn() }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.endConversationTurn() }
    }
}
