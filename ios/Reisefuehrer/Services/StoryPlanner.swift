import Foundation

/// Erzählfenster und Fahrplan (Antons Freigabe 12.12.): Statt bei jedem GPS-Punkt zu prüfen, was gerade „auslöst“,
/// rechnet die App für jede Geschichte aus, wann sie auf der Strecke voraus am besten passt, und baut daraus
/// einen Fahrplan für die nächsten Minuten. Reine Logik ohne iOS-Abhängigkeiten, damit sie sich testen lässt.
struct StoryPlanner {
    /// Wie weit der Fahrplan vorausschaut.
    var horizon: TimeInterval = 15 * 60
    /// So lange nach dem nächsten Punkt zum Ort darf eine Geschichte noch beginnen.
    var lateStart: TimeInterval = 20
    /// Unter diesem Tempo (m/s) gibt es keine Strecke voraus: erzählt wird, was jetzt in Reichweite ist.
    var minSpeed: Double = 2
    /// Länge einer Geschichte, wenn sie (noch) unbekannt ist.
    var defaultDuration: TimeInterval = 80
    /// So sicher musst du an einem Ort vorbeikommen, damit er eingeplant wird.
    var minPassProbability: Double = 0.6

    /// Wann eine Geschichte passt, in Sekunden ab jetzt.
    struct Window: Equatable {
        let trigger: StoryTrigger
        let earliest: TimeInterval
        let ideal: TimeInterval
        let latest: TimeInterval
        let duration: TimeInterval
        /// Wie nah du dem Ort kommst (Meter).
        let closest: Double
        var value: Double
    }

    struct Planned: Equatable {
        let trigger: StoryTrigger
        /// Start in Sekunden ab jetzt (0 = jetzt).
        let start: TimeInterval
        let duration: TimeInterval
        /// Wie weit du bis zum Start noch fährst (Meter).
        let distance: Double
    }

    /// Erzählfenster einer Geschichte. Der Punkt mit Radius ist der Erzählbereich (bei Pipeline-Geschichten der Ort selbst).
    /// - Kreis ohne Fahrtrichtung: Start so, dass du dem Ort im ersten Drittel der Erzählung am nächsten bist;
    ///   frühestens beim Eintritt in den Bereich, spätestens kurz nach dem nächsten Punkt.
    /// - Mit Fahrtrichtung (erste A8-Geschichten, Text sagt „gleich“, „rechts“): Start beim Erreichen des Punktes.
    func window(for t: StoryTrigger, fix: Fix, prev: Fix?, heading: Double?, maxReach: Double,
                duration: TimeInterval?, accuracyBonus: Double = 100, routes: [RoutePath] = []) -> Window? {
        let dur = (duration ?? 0) > 0 ? duration! : defaultDuration
        let r = min(Double(t.radiusM), maxReach) + min(max(fix.accuracy, 0), accuracyBonus)
        let d = Geo.distance(fix.lat, fix.lon, t.lat, t.lon)
        let v = fix.speed
        if let b = t.bearingDeg {
            guard let h = heading, Geo.angleDiff(h, Double(b)) <= Double(t.bearingToleranceDeg) else { return nil }
        }
        // Zwischen zwei Messungen durch den Bereich gefahren (Funkloch, Zeitraffer): jetzt noch erlaubt.
        var passedBetween = false
        if let p = prev, Geo.distance(p.lat, p.lon, fix.lat, fix.lon) < 5_000,
           fix.timestamp.timeIntervalSince(p.timestamp) < 300 {
            passedBetween = Geo.distanceToSegment(pLat: t.lat, pLon: t.lon, aLat: p.lat, aLon: p.lon,
                                                  bLat: fix.lat, bLon: fix.lon) <= r
        }
        func now(_ closest: Double) -> Window {
            Window(trigger: t, earliest: 0, ideal: 0, latest: 10, duration: dur, closest: closest, value: 0)
        }
        guard let h = heading, v >= minSpeed else {
            // Stand oder Schritttempo: nur was jetzt in Reichweite ist.
            guard d <= r || passedBetween else { return nil }
            return Window(trigger: t, earliest: 0, ideal: 0, latest: 60, duration: dur, closest: d, value: 0)
        }
        let tEnter: Double, tClosest: Double, tExit: Double, closest: Double
        if !routes.isEmpty {
            // Entlang der wahrscheinlichen Strecken: Wie sicher kommst du vorbei, und wann?
            var pPass = 0.0
            var best: (prob: Double, pass: (enter: Double, closestAt: Double, closest: Double, exit: Double))?
            for route in routes {
                guard let ps = route.pass(lat: t.lat, lon: t.lon, r: r) else { continue }
                pPass += route.probability
                if best == nil || route.probability > best!.prob { best = (route.probability, ps) }
            }
            guard let ps = best?.pass, pPass >= minPassProbability else { return passedBetween ? now(d) : nil }
            (tEnter, tClosest, tExit, closest) = (ps.enter / v, ps.closestAt / v, ps.exit / v, ps.closest)
        } else {
            // Ohne Straßendaten: gerade voraus. Wo liegt der Punkt: längs (along) und quer (cross).
            let rel = (Geo.bearing(fix.lat, fix.lon, t.lat, t.lon) - h) * .pi / 180
            let along = d * cos(rel)
            let cross = abs(d * sin(rel))
            let c = along > 0 ? cross : d
            guard c <= r else { return passedBetween ? now(c) : nil }
            if along < -v * lateStart { return passedBetween ? now(c) : nil }   // schon vorbei
            let half = sqrt(max(0, r * r - cross * cross))
            (tEnter, tClosest, tExit, closest) = (d <= r ? 0 : max(0, (along - half) / v), max(0, along) / v, (along + half) / v, c)
        }
        if t.bearingDeg != nil {
            // Fester Punkt: beim Erreichen erzählen, nicht lange danach.
            let latest = min(tEnter + 15, max(tExit, 0))
            return Window(trigger: t, earliest: tEnter, ideal: tEnter, latest: latest, duration: dur, closest: closest, value: 0)
        }
        let latest = min(tClosest + lateStart, max(tExit, 0))
        guard latest >= 0 else { return passedBetween ? now(closest) : nil }
        let ideal = min(max(tClosest - dur / 3, tEnter), latest)
        return Window(trigger: t, earliest: tEnter, ideal: ideal, latest: latest, duration: dur, closest: closest, value: 0)
    }

    /// Bester Fahrplan ohne Überschneidung: die wertvollsten Geschichten zuerst einplanen, jeweils so nah wie möglich
    /// an ihrem Idealzeitpunkt, mit `gap` Sekunden Stille dazwischen. `busyUntil`: frühestmöglicher Start
    /// (laufende Geschichte plus Pause). In dichten Gegenden bleiben so die besten übrig, nicht die ersten.
    func plan(_ windows: [Window], busyUntil: TimeInterval, gap: TimeInterval, speed: Double) -> [Planned] {
        var placed: [(w: Window, start: TimeInterval)] = []
        let ordered = windows
            .filter { $0.earliest <= horizon }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.ideal < $1.ideal }
        for w in ordered {
            let lo = max(w.earliest, busyUntil, 0)
            let hi = w.latest
            guard lo <= hi else { continue }
            func fits(_ s: TimeInterval) -> Bool {
                guard s >= lo - 0.001, s <= hi + 0.001 else { return false }
                return placed.allSatisfy { p in
                    s >= p.start + p.w.duration + gap || s + w.duration + gap <= p.start
                }
            }
            var options = [min(max(w.ideal, lo), hi), lo, hi]
            for p in placed {
                options.append(p.start + p.w.duration + gap)
                options.append(p.start - gap - w.duration)
            }
            let best = options.filter(fits).min { abs($0 - w.ideal) < abs($1 - w.ideal) }
            if let s = best { placed.append((w, s)) }
        }
        return placed.sorted { $0.start < $1.start }.map {
            Planned(trigger: $0.w.trigger, start: $0.start, duration: $0.w.duration,
                    distance: speed >= minSpeed ? $0.start * speed : $0.w.closest)
        }
    }
}

/// Wie oft du eine Gegend schon gefahren bist (nur auf dem iPhone gespeichert). Raster ca. 5 km.
struct RouteFamiliarity: Codable, Equatable {
    /// Zahl der Fahrten je Rasterzelle.
    var drives: [String: Int] = [:]
    /// Zellen der laufenden Fahrt (jede Zelle zählt je Fahrt einmal).
    var thisDrive: Set<String> = []
    var lastSeen: Date?

    /// Ab der dritten Fahrt gilt eine Gegend als bekannt.
    static let knownAfter = 3

    static func cell(_ lat: Double, _ lon: Double) -> String {
        "\(Int((lat / 0.05).rounded(.down))):\(Int((lon / 0.075).rounded(.down)))"
    }

    mutating func startDrive() { thisDrive = [] }

    /// Standort der laufenden Fahrt eintragen. Nach zwei Stunden ohne Standort beginnt eine neue Fahrt.
    mutating func visit(_ lat: Double, _ lon: Double, at date: Date) {
        if let l = lastSeen, date.timeIntervalSince(l) > 2 * 3600 { thisDrive = [] }
        lastSeen = date
        let c = Self.cell(lat, lon)
        if thisDrive.insert(c).inserted { drives[c, default: 0] += 1 }
    }

    func isKnown(_ lat: Double, _ lon: Double) -> Bool {
        (drives[Self.cell(lat, lon)] ?? 0) >= Self.knownAfter
    }

    private static let key = "routeFamiliarity"
    static func load() -> RouteFamiliarity {
        guard let d = UserDefaults.standard.data(forKey: key),
              let f = try? JSONDecoder().decode(RouteFamiliarity.self, from: d) else { return RouteFamiliarity() }
        return f
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
