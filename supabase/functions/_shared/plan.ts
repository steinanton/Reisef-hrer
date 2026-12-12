// Reine Planungslogik (ohne Netz), damit sie sich testen lässt.
import { cellOf, destination, distance, LatLon, relativeToPath } from "./geo.ts";

export interface Position extends LatLon {
  /** Fahrtrichtung in Grad, negativ/undefiniert = unbekannt */
  course?: number;
  /** km/h, negativ/undefiniert = unbekannt */
  speed_kmh?: number;
}

/** Straßenart, geschätzt aus dem Tempo: Autobahn ab 90 km/h, Landstraße ab 50, sonst Ort. */
export type RoadMode = "autobahn" | "land" | "ort";
export function roadMode(speedKmh: number | undefined): RoadMode {
  const v = speedKmh ?? 0;
  return v >= 90 ? "autobahn" : v >= 50 ? "land" : "ort";
}
/** Wie weit neben der Strecke gesucht wird: Autobahn weit (man sieht viel, hält nirgends), Landstraße näher. */
export function maxOffFor(mode: RoadMode): number {
  return mode === "autobahn" ? 10_000 : mode === "land" ? 4_000 : 3_000;
}

export interface Lookahead {
  mode?: RoadMode;
  start: LatLon;
  end: LatLon;
  /** Länge des Vorlaufs in Metern (0 = Richtung unbekannt, dann rundum) */
  length: number;
  /** Zellen, die abgesucht sein müssen */
  cells: string[];
}

/** Vorlauf 6–20 km je nach Tempo (130 km/h → 20 km, also gut 9 Minuten Vorsprung). */
export function lookaheadMeters(speedKmh: number | undefined): number {
  if (speedKmh === undefined || speedKmh < 0) return 12_000;
  return Math.round(Math.max(6_000, Math.min(20_000, (speedKmh / 130) * 20_000)));
}

export function planLookahead(p: Position): Lookahead {
  const start = { lat: p.lat, lon: p.lon };
  const known = p.course !== undefined && p.course >= 0 && (p.speed_kmh ?? 0) >= 15;
  const cells = new Set<string>([cellOf(start)]);
  if (!known) {
    // Richtung unbekannt (Stand, Stadt): Umgebung rundum, 6 km.
    for (const b of [0, 60, 120, 180, 240, 300]) cells.add(cellOf(destination(start, b, 5_000)));
    return { start, end: start, length: 0, cells: [...cells] };
  }
  const length = lookaheadMeters(p.speed_kmh);
  const end = destination(start, p.course!, length);
  // Straßen sind nicht gerade: neben der Linie 3 km links und rechts abtasten,
  // auf der Autobahn dazu einen äußeren Gürtel bei 8 km für das, was man von weitem sieht (Seen, Berge, Burgen, Städte).
  for (let d = 0; d <= length; d += 3_000) {
    const c = destination(start, p.course!, d);
    cells.add(cellOf(c));
    cells.add(cellOf(destination(c, p.course! + 90, 3_000)));
    cells.add(cellOf(destination(c, p.course! - 90, 3_000)));
    if (roadMode(p.speed_kmh) === "autobahn" && d % 6_000 === 0) {
      cells.add(cellOf(destination(c, p.course! + 90, 8_000)));
      cells.add(cellOf(destination(c, p.course! - 90, 8_000)));
    }
  }
  cells.add(cellOf(end));
  return { mode: roadMode(p.speed_kmh), start, end, length, cells: [...cells] };
}

export interface CandidateLike extends LatLon { id: string; status: string }

export interface Ranked<T> { c: T; along: number; off: number }

/**
 * Welche Kandidaten jetzt dran sind: vor dem Fahrzeug (mind. 1,5 km, sonst ist es zu spät),
 * höchstens `maxOff` neben der vermuteten Strecke, nächstgelegene zuerst.
 */
export function rankCandidates<T extends CandidateLike>(
  list: T[], la: Lookahead, opts: { maxOff?: number; minAhead?: number } = {},
): Ranked<T>[] {
  const maxOff = opts.maxOff ?? maxOffFor(la.mode ?? "land");
  const minAhead = opts.minAhead ?? 1_500;
  const out: Ranked<T>[] = [];
  for (const c of list) {
    if (la.length === 0) {
      const d = distance(la.start, c);
      if (d <= 6_000) out.push({ c, along: d, off: 0 });
      continue;
    }
    const r = relativeToPath(c, la.start, la.end);
    if (r.along < minAhead || r.along > la.length + 2_000 || r.off > maxOff) continue;
    out.push({ c, along: r.along, off: r.off });
  }
  return out.sort((a, b) => a.along - b.along);
}

/**
 * Auslöseradius: so groß, wie die Geschichte es verträgt (Modell-Vorschlag, 1,5–15 km).
 * Liegt der Ort nah an der Strecke (bis 4 km), mindestens so groß, dass die Strecke den Kreis sicher schneidet.
 * Weiter entfernte Orte behalten ihren eigenen Radius: Große Ziele (See, Berg, Burg) reichen bis zur Strecke,
 * kleine kommen nur für Fahrer, die näher vorbeifahren.
 */
export function triggerRadius(suggestedKm: number, offPathM: number, significance?: string): number {
  const s = Number.isFinite(suggestedKm) ? suggestedKm * 1000 : 2_500;
  const r = offPathM <= 4_000 ? Math.max(s, offPathM + 1_200) : s;
  // Bedeutungsstufe begrenzt die Reichweite: Ort bis 3 km, Region bis 10 km, Wahrzeichen 15 bis 30 km.
  if (significance === "wahrzeichen") return Math.round(Math.max(15_000, Math.min(30_000, r)));
  const cap = significance === "ort" ? 3_000 : significance === "region" ? 10_000 : 15_000;
  return Math.round(Math.max(1_500, Math.min(cap, r)));
}
