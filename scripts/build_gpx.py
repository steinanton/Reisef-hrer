#!/usr/bin/env python3
"""Erzeugt ios/Simulation/A8-Muenchen-Salzburg.gpx aus den Auslösepunkten (für Xcode „Simulate Location“).
Je Punkt: 600 m davor, der Punkt, 300 m danach; ~120 km/h."""
import json, math
from datetime import datetime, timedelta, timezone
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent
d = json.loads((ROOT / "data/a8-stories.json").read_text(encoding="utf-8"))
R = 6371000
def off(lat, lon, b, m):
    δ, θ, φ1, λ1 = m / R, math.radians(b), math.radians(lat), math.radians(lon)
    φ2 = math.asin(math.sin(φ1)*math.cos(δ) + math.cos(φ1)*math.sin(δ)*math.cos(θ))
    λ2 = λ1 + math.atan2(math.sin(θ)*math.sin(δ)*math.cos(φ1), math.cos(δ) - math.sin(φ1)*math.sin(φ2))
    return math.degrees(φ2), math.degrees(λ2)
def dist(a, b):
    p1, p2 = math.radians(a[0]), math.radians(b[0]); dp = p2-p1; dl = math.radians(b[1]-a[1])
    h = math.sin(dp/2)**2 + math.cos(p1)*math.cos(p2)*math.sin(dl/2)**2
    return 2*R*math.asin(math.sqrt(h))
pts = []
for s in sorted(d["stories"], key=lambda s: s["trigger"]["route_km"]):
    t = s["trigger"]; b = t["bearing_deg"]
    pts += [off(t["lat"], t["lon"], b+180, 600), (t["lat"], t["lon"]), off(t["lat"], t["lon"], b, 300)]
t0 = datetime(2026, 12, 7, 10, 0, tzinfo=timezone.utc); tm = t0; out = []
for i, p in enumerate(pts):
    if i: tm += timedelta(seconds=dist(pts[i-1], p) / 33.0)
    out.append(f'  <wpt lat="{p[0]:.6f}" lon="{p[1]:.6f}"><time>{tm.strftime("%Y-%m-%dT%H:%M:%SZ")}</time></wpt>')
gpx = '<?xml version="1.0"?>\n<gpx version="1.1" creator="reisefuehrer">\n' + "\n".join(out) + "\n</gpx>\n"
(ROOT / "ios/Simulation/A8-Muenchen-Salzburg.gpx").write_text(gpx, encoding="utf-8")
print(len(pts), "Punkte")
