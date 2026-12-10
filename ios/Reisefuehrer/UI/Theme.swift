import SwiftUI

/// Gestaltung: ruhiges Petrol als Akzent, warme Papiertöne, Überschriften in Serifenschrift
/// (wie ein Reisejournal). Farben passen sich dem Dunkelmodus an.
enum Theme {
    static let accent = Color("AccentColor")
    static let warm = Color(red: 0.89, green: 0.55, blue: 0.27)
    static let paper = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.07, green: 0.09, blue: 0.10, alpha: 1)
        : UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1) })
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.12, green: 0.15, blue: 0.16, alpha: 1)
        : UIColor.white })

    static func title(_ size: CGFloat = 28) -> Font { .system(size: size, weight: .semibold, design: .serif) }

    /// Eine Farbe je Thema, damit man Geschichten auf der Karte und in Listen auseinanderhält.
    static func color(for topic: Topic?) -> Color {
        switch topic {
        case .geschichte: Color(red: 0.55, green: 0.38, blue: 0.22)
        case .menschenSchicksale: Color(red: 0.80, green: 0.36, blue: 0.40)
        case .kriminalfaelleRaetsel: Color(red: 0.35, green: 0.32, blue: 0.55)
        case .sagenLegenden: Color(red: 0.52, green: 0.35, blue: 0.70)
        case .katastrophe: Color(red: 0.85, green: 0.35, blue: 0.20)
        case .wasFastPassiertWaere: Color(red: 0.90, green: 0.60, blue: 0.15)
        case .technik: Color(red: 0.30, green: 0.45, blue: 0.62)
        case .natur: Color(red: 0.30, green: 0.58, blue: 0.35)
        case .kultur: Color(red: 0.70, green: 0.30, blue: 0.55)
        case .essenTrinken: Color(red: 0.75, green: 0.50, blue: 0.25)
        case .sport: Color(red: 0.20, green: 0.60, blue: 0.70)
        case .kinder: Color(red: 0.95, green: 0.55, blue: 0.45)
        case nil: accent
        }
    }
}

extension StoryTrigger {
    var topics: [Topic] { tags.compactMap(Topic.init(rawValue:)) }
    var mainTopic: Topic? { topics.first }
    var color: Color { Theme.color(for: mainTopic) }
    var symbol: String { mainTopic?.symbol ?? "book" }
}

/// Weiße Karte mit weichem Schatten.
struct CardStyle: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardStyle(padding: padding)) }
}

/// Kleines Etikett für ein Thema.
struct TopicChip: View {
    let topic: Topic
    var body: some View {
        Label(topic.label, systemImage: topic.symbol)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(Theme.color(for: topic))
            .background(Theme.color(for: topic).opacity(0.12), in: Capsule())
    }
}

/// Rundes Symbol im Themenfarbton.
struct StoryBadge: View {
    let trigger: StoryTrigger
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: trigger.symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(trigger.color.gradient, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

enum Fmt {
    static func distance(_ m: Double) -> String {
        guard m.isFinite else { return "" }
        return m < 1000 ? "\(Int(m / 10) * 10) m" : String(format: "%.1f km", m / 1000).replacingOccurrences(of: ".", with: ",")
    }
    static func time(_ s: TimeInterval) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
    static func minutes(_ s: Double?) -> String? {
        guard let s, s > 0 else { return nil }
        return s < 90 ? "\(Int(s)) s" : "\(Int((s / 60).rounded())) min"
    }
}
