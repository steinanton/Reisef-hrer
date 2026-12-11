import ActivityKit
import Combine
import Foundation
import os

/// Hält die Live Activity (Sperrbildschirm, Dynamic Island) im Takt mit der Fahrt:
/// startet mit der Fahrt, endet mit ihr, und führt die Knöpfe darauf in der App aus.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var activity: Activity<DriveActivityAttributes>?
    private var last: DriveActivityAttributes.ContentState?
    private var bag = Set<AnyCancellable>()
    private weak var trip: TripController?
    private static let log = Logger(subsystem: "de.steinberger.reisefuehrer", category: "liveactivity")

    func attach(_ trip: TripController) {
        guard self.trip == nil else { return }
        self.trip = trip
        DriveActionBridge.handler = { [weak trip] action in
            guard let trip else { return }
            await Self.perform(action, on: trip)
        }
        // Reste einer abgebrochenen Fahrt (App beendet) aufräumen.
        Task {
            for a in Activity<DriveActivityAttributes>.activities where a.id != activity?.id {
                await a.end(nil, dismissalPolicy: .immediate)
            }
        }
        // objectWillChange kommt vor der Änderung: gedrosselt und auf der nächsten Runde lesen.
        trip.objectWillChange
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
            .store(in: &bag)
    }

    private static func perform(_ action: DriveAction, on trip: TripController) async {
        switch action {
        case .whatIsHere: await trip.whatIsHere()
        case .togglePause: trip.player.togglePause()
        case .skip: trip.player.skip()
        case .tellMore: trip.dismissFeedback(); await trip.assistant.tellMore()
        case .voteUp: trip.vote(1, for: trip.justFinished)
        case .voteDown: trip.vote(-1, for: trip.justFinished)
        case .stop: trip.stop()
        case .ask: trip.assistant.toggle()
        }
    }

    private func sync() {
        guard let trip else { return }
        guard trip.mode != .idle else { end(); return }
        let state = makeState(trip)
        if activity == nil {
            start(state, isTest: trip.mode == .simulating)
        } else if needsUpdate(state) {
            update(state)
        }
    }

    private func makeState(_ trip: TripController) -> DriveActivityAttributes.ContentState {
        let p = trip.player
        let a = trip.assistant
        var s = DriveActivityAttributes.ContentState(phase: .quiet, title: nil, place: nil, symbol: "car.fill",
                                                     startedAt: nil, endsAt: nil, progress: 0, nextText: nil,
                                                     heardCount: trip.history.count)
        switch a.state {
        case .listening: s.phase = .listening
        case .thinking: s.phase = .thinking
        case .speaking: s.phase = .speaking
        case .idle: break
        }
        if let t = p.current?.trigger {
            if a.state == .idle { s.phase = p.isPaused ? .paused : .playing }
            s.title = t.title
            s.place = t.placeName
            s.symbol = t.symbol
            s.progress = p.progress
            if !p.isPaused, p.duration > 0 {
                let now = Date.now
                s.startedAt = now.addingTimeInterval(-p.elapsed)
                s.endsAt = now.addingTimeInterval(max(0, p.duration - p.elapsed))
            }
        } else if let t = trip.justFinished, a.state == .idle {
            s.phase = .feedback
            s.title = t.title
            s.place = t.placeName
            s.symbol = t.symbol
        } else if trip.lastFix == nil {
            s.nextText = "Warte auf GPS …"
        } else if let next = trip.upcoming.first(where: { trip.allows($0.trigger) && !trip.playedStoryIds.contains($0.trigger.storyId) }),
                  next.distance.isFinite {
            s.nextText = "Nächste Geschichte in etwa \(Fmt.distance(next.distance))"
        }
        return s
    }

    /// Nur bei echten Änderungen aktualisieren; kleine Zeitabweichungen beim Abspielen ignorieren.
    private func needsUpdate(_ s: DriveActivityAttributes.ContentState) -> Bool {
        guard let l = last else { return true }
        var a = s, b = l
        let drift = abs((a.endsAt ?? .distantPast).timeIntervalSince(b.endsAt ?? .distantPast))
        a.startedAt = nil; a.endsAt = nil; b.startedAt = nil; b.endsAt = nil
        if s.phase != .paused { a.progress = 0; b.progress = 0 }
        return a != b || drift > 3
    }

    private func start(_ state: DriveActivityAttributes.ContentState, isTest: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(attributes: DriveActivityAttributes(isTest: isTest),
                                            content: ActivityContent(state: state, staleDate: nil),
                                            pushType: nil)
            last = state
        } catch {
            Self.log.error("Live Activity nicht gestartet: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func update(_ state: DriveActivityAttributes.ContentState) {
        guard let activity else { return }
        last = state
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func end() {
        guard let activity else { return }
        self.activity = nil
        last = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
