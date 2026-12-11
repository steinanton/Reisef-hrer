import Foundation

/// Ein Eintrag im Reisetagebuch: welche Geschichte wann gehört wurde.
/// Die Geschichte wird mitgespeichert, damit das Tagebuch auch weit weg von der Strecke vollständig bleibt.
struct HeardEntry: Codable, Identifiable, Hashable {
    let trigger: StoryTrigger
    let at: Date

    var id: String { "\(trigger.storyId.uuidString)-\(Int(at.timeIntervalSince1970))" }

    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "heard-history.json")

    static func load() -> [HeardEntry] {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([HeardEntry].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [HeardEntry]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: file, options: .atomic) }
    }
}

extension Array where Element == HeardEntry {
    /// Nach Tagen gruppiert, neueste zuerst: („Heute“, [Einträge]).
    func groupedByDay(calendar: Calendar = .current, now: Date = .now) -> [(title: String, entries: [HeardEntry])] {
        let groups = Dictionary(grouping: self) { calendar.startOfDay(for: $0.at) }
        return groups.keys.sorted(by: >).map { day in
            let title: String
            if calendar.isDate(day, inSameDayAs: now) { title = "Heute" }
            else if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: y) { title = "Gestern" }
            else { title = day.formatted(.dateTime.weekday(.wide).day().month(.wide)) }
            return (title, groups[day]!.sorted { $0.at > $1.at })
        }
    }
}
