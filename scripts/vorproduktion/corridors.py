#!/usr/bin/env python3
"""Korridor-Zellen für die Vorproduktion: Bayern, Österreich, Schweiz.

Holt Straßen aus OpenStreetMap (Overpass) und bestimmt die Suchzellen der Pipeline
(Raster wie supabase/functions/_shared/geo.ts: 0,06° × 0,09°), die nahe an diesen Straßen liegen.

Stufen (kleiner = zuerst):
  1  Antons Strecken: A8, A95, A952, A93 (DE) und A12, A13, A10 (AT)
  2  übrige Autobahnen
  3  Schnellstraßen / Autostraßen (trunk)
  4  Passstraßen (Straßen über einen Pass)
  5  Bundes-/Hauptstraßen (primary)
  6  gesamte Fläche: jede übrige Zelle mit einem Ort (OSM place=city/town/village/hamlet)

  python3 corridors.py OUTDIR          -> OUTDIR/cells.json, OUTDIR/packages.json   (BY, AT, CH)
  python3 corridors.py OUTDIR-DE --regions DE --exclude OUTDIR/cells.json --prefix D
      übriges Deutschland, ohne die Zellen, die schon in OUTDIR liegen; Paket-IDs D2-…
Nur Standardbibliothek. Zwischenergebnisse von Overpass werden in OUTDIR/osm/ gecacht.
"""
import json, math, pathlib, sys, time, urllib.parse, urllib.request

CELL_LAT, CELL_LON = 0.06, 0.09
UA = "ReisefuehrerPrototyp/0.1 (private Testinstallation)"
OVERPASS = ["https://overpass.private.coffee/api/interpreter", "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
            "https://overpass.kumi.systems/api/interpreter", "https://overpass-api.de/api/interpreter"]
REGIONS = {
    "BY": 'area["ISO3166-2"="DE-BY"]->.r;',
    "AT": 'area["ISO3166-1"="AT"][admin_level=2]->.r;',
    "CH": 'area["ISO3166-1"="CH"][admin_level=2]->.r;',
    "DE": 'area["ISO3166-1"="DE"][admin_level=2]->.r;',
}
TIER1 = {("BY", "A 8"), ("BY", "A 95"), ("BY", "A 952"), ("BY", "A 93"),
         ("AT", "A12"), ("AT", "A13"), ("AT", "A10"), ("AT", "A 12"), ("AT", "A 13"), ("AT", "A 10")}
QUERIES = {
    "motorway": 'way[highway=motorway](area.r);',
    "trunk": 'way[highway=trunk](area.r);',
    "pass": 'node[mountain_pass=yes](area.r)->.p; way(bn.p)[highway~"^(primary|secondary|tertiary|trunk)$"];',
    "primary": 'way[highway=primary](area.r);',
    "area": 'node[place~"^(city|town|village|hamlet)$"](area.r);',
}
CORRIDOR_M = {"motorway": 3000, "trunk": 3000, "pass": 4000, "primary": 2000, "area": 0}
TIER = {"motorway": 2, "trunk": 3, "pass": 4, "primary": 5, "area": 6}


def overpass(q: str) -> dict:
    body = urllib.parse.urlencode({"data": q}).encode()
    for attempt in range(16):
        url = OVERPASS[attempt % len(OVERPASS)]
        try:
            req = urllib.request.Request(url, data=body, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=900) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001
            print(f"  Overpass {url}: {e}, neuer Versuch", file=sys.stderr)
            time.sleep(min(300, 20 * (attempt + 1)))
    raise SystemExit("Overpass nicht erreichbar")


def fetch(outdir: pathlib.Path, region: str, kind: str) -> list:
    f = outdir / "osm" / f"{region}-{kind}.json"
    if f.exists():
        return json.loads(f.read_text())
    print(f"Overpass: {region} {kind} …", flush=True)
    out = "out skel;" if kind == "area" else "out tags geom;"
    q = f"[out:json][timeout:900];{REGIONS[region]}{QUERIES[kind]}{out}"
    data = overpass(q)
    if kind == "area":  # Orte als Ein-Punkt-"Wege"
        ways = [{"ref": "", "name": "", "geom": [(round(e["lat"], 5), round(e["lon"], 5))]}
                for e in data.get("elements", []) if e.get("type") == "node"]
    else:
        ways = [{"ref": (e.get("tags") or {}).get("ref", ""), "name": (e.get("tags") or {}).get("name", ""),
                 "geom": [(round(p["lat"], 5), round(p["lon"], 5)) for p in e.get("geometry", [])]}
                for e in data.get("elements", []) if e.get("type") == "way"]
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(json.dumps(ways))
    time.sleep(10)
    return ways


def cell_of(lat, lon):
    return f"{math.floor(lat / CELL_LAT)}:{math.floor(lon / CELL_LON)}"


def cell_center(c):
    a, b = map(int, c.split(":"))
    return (a + 0.5) * CELL_LAT, (b + 0.5) * CELL_LON


def cells_near(lat, lon, radius_m):
    """Alle Zellen, die ein Kreis um (lat, lon) berührt (über das Rechteck des Kreises, eng genug)."""
    dlat = radius_m / 111_320
    dlon = radius_m / (111_320 * math.cos(math.radians(lat)))
    out = set()
    a0, a1 = math.floor((lat - dlat) / CELL_LAT), math.floor((lat + dlat) / CELL_LAT)
    b0, b1 = math.floor((lon - dlon) / CELL_LON), math.floor((lon + dlon) / CELL_LON)
    for a in range(a0, a1 + 1):
        for b in range(b0, b1 + 1):
            # nächster Punkt des Zellrechtecks zum Kreismittelpunkt
            plat = min(max(lat, a * CELL_LAT), (a + 1) * CELL_LAT)
            plon = min(max(lon, b * CELL_LON), (b + 1) * CELL_LON)
            dy = (plat - lat) * 111_320
            dx = (plon - lon) * 111_320 * math.cos(math.radians(lat))
            if dx * dx + dy * dy <= radius_m * radius_m:
                out.add(f"{a}:{b}")
    return out


def sample(geom, step_m=1000):
    """Punkte entlang einer Linie, etwa alle step_m Meter (inkl. Ecken)."""
    if not geom:
        return
    yield geom[0]
    for (la1, lo1), (la2, lo2) in zip(geom, geom[1:]):
        dy = (la2 - la1) * 111_320
        dx = (lo2 - lo1) * 111_320 * math.cos(math.radians(la1))
        n = int(math.hypot(dx, dy) // step_m)
        for i in range(1, n + 1):
            t = i / (n + 1)
            yield la1 + t * (la2 - la1), lo1 + t * (lo2 - lo1)
        yield la2, lo2


def morton(c):
    a, b = map(int, c.split(":"))
    a += 10_000; b += 10_000
    z = 0
    for i in range(16):
        z |= ((a >> i) & 1) << (2 * i + 1) | ((b >> i) & 1) << (2 * i)
    return z


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("--regions", default="BY,AT,CH")
    ap.add_argument("--exclude", help="cells.json eines früheren Laufs, dessen Zellen ausgelassen werden")
    ap.add_argument("--prefix", default="T")
    args = ap.parse_args()
    outdir = pathlib.Path(args.outdir).resolve()
    outdir.mkdir(parents=True, exist_ok=True)
    exclude = {c["cell"] for c in json.loads(pathlib.Path(args.exclude).read_text())} if args.exclude else set()
    cells: dict[str, dict] = {}
    for region in args.regions.split(","):
        for kind in QUERIES:
            ways = fetch(outdir, region, kind)
            for w in ways:
                tier = TIER[kind]
                refs = [r.strip() for r in w["ref"].split(";") if r.strip()]
                if any((region, r) in TIER1 for r in refs):
                    tier = 1
                for lat, lon in sample(w["geom"]):
                    near = cells_near(lat, lon, CORRIDOR_M[kind]) if CORRIDOR_M[kind] else {cell_of(lat, lon)}
                    for c in near - exclude:
                        e = cells.setdefault(c, {"cell": c, "tier": tier, "region": region, "refs": set()})
                        e["tier"] = min(e["tier"], tier)
                        e["refs"].update(refs[:3])
            print(f"  {region} {kind}: {len(ways)} Wege, Zellen bisher {len(cells)}", flush=True)
    # Zellen, deren Mitte weit außerhalb liegt, bleiben drin: lieber eine Zelle zu viel.
    out = []
    for c in cells.values():
        lat, lon = cell_center(c["cell"])
        out.append({"cell": c["cell"], "tier": c["tier"], "region": c["region"], "lat": round(lat, 4),
                    "lon": round(lon, 4), "refs": sorted(c["refs"])[:6]})
    out.sort(key=lambda c: (c["tier"], morton(c["cell"])))
    (outdir / "cells.json").write_text(json.dumps(out, ensure_ascii=False, indent=0))
    # Pakete à 10 benachbarten Zellen derselben Stufe (Z-Kurve hält Nachbarn zusammen)
    packages = []
    for tier in sorted({c["tier"] for c in out}):
        tc = [c for c in out if c["tier"] == tier]
        for i in range(0, len(tc), 10):
            packages.append({"id": f"{args.prefix}{tier}-{len(packages) + 1:04d}", "tier": tier,
                             "cells": [c["cell"] for c in tc[i:i + 10]]})
    (outdir / "packages.json").write_text(json.dumps(packages, indent=0))
    by_tier = {}
    for c in out:
        by_tier[c["tier"]] = by_tier.get(c["tier"], 0) + 1
    print("Zellen je Stufe:", by_tier, "Pakete:", len(packages))


if __name__ == "__main__":
    main()
