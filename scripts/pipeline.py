#!/usr/bin/env python3
"""Ruft die Edge Function generate-ahead vom Mac aus auf (Token aus ios/Config/Local.xcconfig).

  scripts/pipeline.py ahead 47.78 11.35 --course 200 --speed 120 [--dry-run]
  scripts/pipeline.py route ios/Simulation/A95-Muenchen-Garmisch.gpx [--dry-run] [--every 3]
      fährt eine GPX-Strecke ab und fragt alle n km, wie die App es unterwegs täte
  scripts/pipeline.py import data/a95-stories.json [--voice]
      übernimmt fertige Texte (z. B. übergangsweise in einer Claude-Sitzung geschrieben)
  scripts/pipeline.py voice <candidate_id> …
"""
import argparse, json, math, pathlib, re, sys, time, urllib.request, urllib.error
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
URL = "https://xrhuxvfkikynaawvjoij.supabase.co/functions/v1/generate-ahead"


def token() -> str:
    cfg = (ROOT / "ios/Config/Local.xcconfig").read_text()
    m = re.findall(r"^PIPELINE_TOKEN\s*=\s*(\S+)", cfg, re.M)
    if not m:
        sys.exit("PIPELINE_TOKEN fehlt in ios/Config/Local.xcconfig (scripts/setup_pipeline.sh ausführen)")
    return m[-1]


def call(body: dict) -> dict:
    req = urllib.request.Request(URL, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "x-pipeline-token": token()})
    try:
        with urllib.request.urlopen(req, timeout=200) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}: {e.read().decode()[:400]}"}


def show(res: dict):
    if res.get("error"):
        print("  FEHLER:", res["error"])
    for o in res.get("outcomes", []):
        s = o.get("story") or {}
        line = f"  [{o['status']}] {o.get('title')}"
        if o.get("score") is not None:
            line += f"  ({o['score']}/10)"
        if o.get("reason"):
            line += f"  – {o['reason']}"
        print(line)
        if s.get("text"):
            print(f"      » {s.get('title')} · {s.get('place_name')} · {','.join(s.get('tags', []))} · {s.get('tone')} · r={s.get('radius_km')} km")
            print("      " + s["text"].replace("\n", " "))
    extra = {k: res[k] for k in ("lookahead_km", "cells", "waiting", "new_stories", "ms") if k in res}
    print("  ", json.dumps(extra, ensure_ascii=False))


def dist(a, b):
    R = 6371000
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = p2 - p1, math.radians(b[1] - a[1])
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def bearing(a, b):
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dl = math.radians(b[1] - a[1])
    y = math.sin(dl) * math.cos(p2)
    x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl)
    return (math.degrees(math.atan2(y, x)) + 360) % 360


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("ahead"); a.add_argument("lat", type=float); a.add_argument("lon", type=float)
    a.add_argument("--course", type=float); a.add_argument("--speed", type=float); a.add_argument("--dry-run", action="store_true")
    r = sub.add_parser("route"); r.add_argument("gpx"); r.add_argument("--dry-run", action="store_true")
    r.add_argument("--every", type=float, default=3.0); r.add_argument("--speed", type=float, default=120)
    i = sub.add_parser("import"); i.add_argument("file"); i.add_argument("--voice", action="store_true")
    v = sub.add_parser("voice"); v.add_argument("ids", nargs="+")
    args = ap.parse_args()

    if args.cmd == "ahead":
        show(call({"lat": args.lat, "lon": args.lon, "course": args.course, "speed_kmh": args.speed, "dry_run": args.dry_run}))
    elif args.cmd == "import":
        data = json.loads(pathlib.Path(args.file).read_text())
        stories = data["stories"] if isinstance(data, dict) else data
        for k in range(0, len(stories), 4):  # in kleinen Paketen, damit kein Aufruf zu lange dauert
            show(call({"mode": "import", "voice": args.voice, "stories": stories[k:k + 4]}))
    elif args.cmd == "voice":
        show(call({"mode": "voice", "candidate_ids": args.ids}))
    elif args.cmd == "route":
        ns = {"g": "http://www.topografix.com/GPX/1/1"}
        pts = [(float(p.get("lat")), float(p.get("lon"))) for p in ET.parse(args.gpx).getroot().iterfind(".//g:trkpt", ns)]
        pts += [(float(p.get("lat")), float(p.get("lon"))) for p in ET.parse(args.gpx).getroot().iterfind(".//g:wpt", ns)] if not pts else []
        acc, last = 0.0, None
        for k in range(1, len(pts)):
            acc += dist(pts[k - 1], pts[k])
            if last is None or acc - last >= args.every * 1000:
                last = acc
                j = min(len(pts) - 1, k + 3)
                c = bearing(pts[k], pts[j])
                print(f"km {acc/1000:5.1f}  ({pts[k][0]:.4f}, {pts[k][1]:.4f})  Kurs {c:.0f}°")
                t0 = time.time()
                show(call({"lat": pts[k][0], "lon": pts[k][1], "course": c, "speed_kmh": args.speed, "dry_run": args.dry_run}))
                print(f"   ({time.time()-t0:.0f} s)")


if __name__ == "__main__":
    main()
