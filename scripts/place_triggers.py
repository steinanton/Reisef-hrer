#!/usr/bin/env python3
"""Prüft Auslösekreise gegen echte Strecken (OSRM) und passt den Radius an, damit jede Strecke,
die am Ort vorbeiführt, den Kreis sicher schneidet. Schreibt außerdem GPX-Dateien für die
Xcode-Ortssimulation.

  python3 scripts/place_triggers.py data/a95-stories.json

Strecken stehen unten in ROUTES. Braucht Internet (router.project-osrm.org).
"""
import json, math, pathlib, sys, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
MUC = (48.1185, 11.5245)  # Luise-Kiesselbach-Platz, Beginn der A95
ROUTES = {
    "A95-Muenchen-Garmisch": [MUC, (47.4925, 11.0950)],
    "A95-Muenchen-Starnberg": [MUC, (47.9990, 11.3410)],
    "A95-Muenchen-Penzberg-Roche": [MUC, (47.7370, 11.3660)],
}
MARGIN_KM, MAX_KM = 1.2, 6.0


def osrm(points):
    coords = ";".join(f"{lon},{lat}" for lat, lon in points)
    url = f"https://router.project-osrm.org/route/v1/driving/{coords}?overview=full&geometries=geojson"
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "ReisefuehrerPrototyp/0.1"}), timeout=60) as r:
        data = json.load(r)
    return [(lat, lon) for lon, lat in data["routes"][0]["geometry"]["coordinates"]]


def dist_m(a, b):
    R = 6371000
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    h = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(b[1] - a[1]) / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def seg_dist(p, a, b):
    kx = math.cos(math.radians(p[0])) * 111320
    ky = 110540
    ax, ay, bx, by = (a[1] - p[1]) * kx, (a[0] - p[0]) * ky, (b[1] - p[1]) * kx, (b[0] - p[0]) * ky
    dx, dy = bx - ax, by - ay
    l2 = dx * dx + dy * dy
    t = 0 if l2 == 0 else max(0, min(1, -(ax * dx + ay * dy) / l2))
    return math.hypot(ax + t * dx, ay + t * dy)


def route_dist(p, line):
    return min(seg_dist(p, line[i], line[i + 1]) for i in range(len(line) - 1))


def gpx(name, line):
    # Zeitstempel wie bei echter Fahrt (~120 km/h), damit Xcode realistisch abspielt.
    from datetime import datetime, timedelta, timezone
    pts, acc = [line[0]], 0.0
    for i in range(1, len(line)):
        acc += dist_m(line[i - 1], line[i])
        if acc >= 150:
            pts.append(line[i]); acc = 0.0
    tm, out = datetime(2026, 12, 7, 10, 0, tzinfo=timezone.utc), []
    for k, p in enumerate(pts):
        if k:
            tm += timedelta(seconds=dist_m(pts[k - 1], p) / 33.0)
        out.append(f'  <wpt lat="{p[0]:.6f}" lon="{p[1]:.6f}"><time>{tm.strftime("%Y-%m-%dT%H:%M:%SZ")}</time></wpt>')
    return '<?xml version="1.0"?>\n<gpx version="1.1" creator="reisefuehrer">\n' + "\n".join(out) + "\n</gpx>\n"


def main(path):
    data = json.loads(pathlib.Path(path).read_text())
    lines = {}
    for name, pts in ROUTES.items():
        lines[name] = osrm(pts)
        (ROOT / f"ios/Simulation/{name}.gpx").write_text(gpx(name, lines[name]))
        print(f"{name}: {len(lines[name])} Punkte, GPX geschrieben")
    for s in data["stories"]:
        p = (s["lat"], s["lon"])
        offs = {n: route_dist(p, l) for n, l in lines.items()}
        best = min(offs.values())
        need = best / 1000 + MARGIN_KM
        old = s["radius_km"]
        if need > old:
            s["radius_km"] = round(min(MAX_KM, need), 1)
        hit = [n for n, d in offs.items() if d / 1000 <= s["radius_km"] - 0.3]
        flag = "" if best / 1000 <= MAX_KM - MARGIN_KM else "  !! zu weit von jeder Strecke"
        print(f"{s['slug']:32s} Abstand {best/1000:4.1f} km  Radius {old} → {s['radius_km']} km  trifft: {', '.join(hit) or '-'}{flag}")
    pathlib.Path(path).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else str(ROOT / "data/a95-stories.json"))
