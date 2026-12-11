import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct ReisefuehrerWidgets: WidgetBundle {
    var body: some Widget { DriveLiveActivity() }
}

private enum LA {
    static let ground = Color(red: 0.055, green: 0.082, blue: 0.09)
    static let tile = Color(red: 0.13, green: 0.19, blue: 0.19)
    static let teal = Color(red: 0.11, green: 0.42, blue: 0.40)
    static let tealLight = Color(red: 0.33, green: 0.72, blue: 0.68)
    static let warm = Color(red: 0.89, green: 0.55, blue: 0.27)
}

/// Sperrbildschirm und Dynamic Island während einer Fahrt.
struct DriveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveActivityAttributes.self) { context in
            LockScreenView(state: context.state, isTest: context.attributes.isTest)
                .activityBackgroundTint(LA.ground)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: s.phase == .listening ? "mic.fill" : s.symbol)
                        .font(.title2).foregroundStyle(LA.tealLight)
                        .padding(.leading, 8).padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(s.phase == .quiet ? "Ruhe · \(s.heardCount) gehört" : phaseLabel(s.phase))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(s.title ?? s.nextText ?? "Ich halte Ausschau.")
                            .font(.headline).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        StoryProgress(state: s)
                        ActionRow(state: s, compact: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: s.phase == .listening ? "mic.fill" : s.symbol).foregroundStyle(LA.tealLight)
            } compactTrailing: {
                if s.phase == .playing, let end = s.endsAt {
                    Text(timerInterval: Date.now...max(end, .now), countsDown: true)
                        .monospacedDigit().frame(width: 40).foregroundStyle(LA.tealLight)
                } else {
                    Image(systemName: s.phase == .paused ? "pause.fill" : "car.fill").foregroundStyle(.secondary)
                }
            } minimal: {
                Image(systemName: s.symbol).foregroundStyle(LA.tealLight)
            }
        }
    }
}

private func phaseLabel(_ p: DriveActivityAttributes.ContentState.Phase) -> String {
    switch p {
    case .quiet: "Ruhe"
    case .playing: "Erzählt gerade"
    case .paused: "Pausiert"
    case .feedback: "Gerade gehört"
    case .listening: "Ich höre zu"
    case .thinking: "Einen Moment …"
    case .speaking: "Ich antworte"
    }
}

private struct LockScreenView: View {
    let state: DriveActivityAttributes.ContentState
    let isTest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: state.phase == .listening ? "mic.fill" : state.symbol)
                    .font(.title3.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(state.phase == .listening ? LA.warm : LA.teal,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerLine).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    Text(mainLine).font(.headline).foregroundStyle(.white).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            StoryProgress(state: state)
            ActionRow(state: state, compact: false)
        }
        .padding(14)
    }

    private var headerLine: String {
        let base = phaseLabel(state.phase)
        let withPlace = [base, state.place].compactMap { $0 }.joined(separator: " · ")
        return isTest ? "Testfahrt · " + withPlace : withPlace
    }

    private var mainLine: String {
        switch state.phase {
        case .quiet: state.nextText ?? "Ich halte Ausschau."
        case .feedback: "Hat's dir gefallen?"
        case .listening: "Frag einfach."
        default: state.title ?? "Reiseführer"
        }
    }
}

private struct StoryProgress: View {
    let state: DriveActivityAttributes.ContentState

    var body: some View {
        if state.phase == .playing, let start = state.startedAt, let end = state.endsAt, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(LA.tealLight)
        } else if state.phase == .paused {
            ProgressView(value: state.progress).tint(LA.tealLight)
        }
    }
}

/// Die Knöpfe: dieselben wie im Fahrmodus. Nach einer Geschichte Daumen und „Erzähl mehr“.
private struct ActionRow: View {
    let state: DriveActivityAttributes.ContentState
    let compact: Bool

    var body: some View {
        HStack(spacing: 8) {
            if state.phase == .feedback {
                button(.voteDown, "hand.thumbsdown.fill", "Eher nicht", LA.tile)
                button(.voteUp, "hand.thumbsup.fill", "Gut", LA.teal)
                button(.tellMore, "text.badge.plus", "Mehr", LA.warm, dark: true)
            } else {
                button(.whatIsHere, "mappin.and.ellipse", "Was ist hier?", LA.teal)
                askButton
                if state.phase == .playing || state.phase == .paused {
                    button(.togglePause, state.phase == .paused ? "play.fill" : "pause.fill", nil, LA.tile)
                    button(.skip, "forward.end.fill", nil, LA.tile)
                } else {
                    button(.stop, "stop.fill", nil, LA.tile)
                }
            }
        }
    }

    @ViewBuilder private var askButton: some View {
        if #available(iOS 18.0, *) {
            Button(intent: AskFromLockScreenIntent()) {
                label("mic.fill", "Frage", LA.warm, dark: true)
            }
            .buttonStyle(.plain)
        }
    }

    private func button(_ a: DriveAction, _ symbol: String, _ title: String?, _ color: Color, dark: Bool = false) -> some View {
        Button(intent: DriveActionIntent(a)) { label(symbol, title, color, dark: dark) }
            .buttonStyle(.plain)
    }

    private func label(_ symbol: String, _ title: String?, _ color: Color, dark: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            if let title, !compact || title.count <= 6 { Text(title).lineLimit(1) }
        }
        .font(.subheadline.weight(.bold))
        .foregroundStyle(dark ? Color(red: 0.11, green: 0.07, blue: 0.02) : .white)
        .frame(maxWidth: title == nil ? 52 : .infinity, minHeight: 40)
        .background(color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
