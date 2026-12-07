// Kleine Geo-Helfer (Kugel, reicht für Entfernungen bis ~50 km völlig aus).

const R = 6_371_000;
const rad = (d: number) => (d * Math.PI) / 180;
const deg = (r: number) => (r * 180) / Math.PI;

export interface LatLon { lat: number; lon: number }

export function distance(a: LatLon, b: LatLon): number {
  const dLat = rad(b.lat - a.lat), dLon = rad(b.lon - a.lon);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Punkt in `meters` Entfernung von `p` in Richtung `bearingDeg`. */
export function destination(p: LatLon, bearingDeg: number, meters: number): LatLon {
  const d = meters / R, b = rad(bearingDeg), la = rad(p.lat), lo = rad(p.lon);
  const la2 = Math.asin(Math.sin(la) * Math.cos(d) + Math.cos(la) * Math.sin(d) * Math.cos(b));
  const lo2 = lo + Math.atan2(Math.sin(b) * Math.sin(d) * Math.cos(la), Math.cos(d) - Math.sin(la) * Math.sin(la2));
  return { lat: deg(la2), lon: ((deg(lo2) + 540) % 360) - 180 };
}

/**
 * Lage eines Punkts relativ zur Strecke start→end (lokal eben gerechnet):
 * along = Meter entlang der Strecke (negativ = hinter dem Start), off = seitlicher Abstand zur Strecke
 * (auf das Segment begrenzt).
 */
export function relativeToPath(p: LatLon, start: LatLon, end: LatLon): { along: number; off: number } {
  const kx = Math.cos(rad(start.lat)) * rad(1) * R, ky = rad(1) * R;
  const ex = (end.lon - start.lon) * kx, ey = (end.lat - start.lat) * ky;
  const px = (p.lon - start.lon) * kx, py = (p.lat - start.lat) * ky;
  const len2 = ex * ex + ey * ey;
  if (len2 === 0) return { along: 0, off: Math.hypot(px, py) };
  const t = (px * ex + py * ey) / len2;
  const along = t * Math.sqrt(len2);
  const tc = Math.max(0, Math.min(1, t));
  const off = Math.hypot(px - tc * ex, py - tc * ey);
  return { along, off };
}

// Suchraster: Zellen von ca. 6,7 × 6,7 km in Mitteleuropa.
export const CELL_LAT = 0.06;
export const CELL_LON = 0.09;

export function cellOf(p: LatLon): string {
  return `${Math.floor(p.lat / CELL_LAT)}:${Math.floor(p.lon / CELL_LON)}`;
}

export function cellCenter(cell: string): LatLon {
  const [a, b] = cell.split(":").map(Number);
  return { lat: (a + 0.5) * CELL_LAT, lon: (b + 0.5) * CELL_LON };
}

/** Radius (m), mit dem eine Wikipedia-Umkreissuche um die Zellmitte die ganze Zelle abdeckt. */
export function cellSearchRadius(cell: string): number {
  const c = cellCenter(cell);
  const corner = { lat: c.lat + CELL_LAT / 2, lon: c.lon + CELL_LON / 2 };
  return Math.min(10_000, Math.ceil(distance(c, corner) + 200));
}
