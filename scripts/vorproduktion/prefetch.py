#!/usr/bin/env python3
"""Wikipedia vorladen, ohne KI: je Paket (aus corridors.py) alle Orte jeder Zelle samt Artikeltext.

  python3 prefetch.py OUTDIR [--workers 4] [--min-bytes 2500] [--tiers 1,2,3]

Schreibt OUTDIR/pakete/<id>.json.gz, Paket für Paket in der Reihenfolge von packages.json.
Fertige Pakete werden übersprungen, also jederzeit abbrech- und wiederaufnehmbar.
Gleiche Abfragen wie die Pipeline (supabase/functions/_shared/wikipedia.ts), damit die Daten passen.
"""
import argparse, gzip, json, math, pathlib, re, sys, time, urllib.parse, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

API = "https://de.wikipedia.org/w/api.php"
UA = "ReisefuehrerPrototyp/0.1 (private Testinstallation; Geschichten zu Orten an der Strecke)"
CELL_LAT, CELL_LON = 0.06, 0.09
MAX_CHARS = 24_000


def call(params: dict) -> dict:
    q = {"format": "json", "formatversion": "2", "maxlag": "5", **params}
    url = API + "?" + urllib.parse.urlencode(q)
    for attempt in range(8):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA, "Api-User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                data = json.load(r)
            if data.get("error", {}).get("code") == "maxlag":
                time.sleep(5 * (attempt + 1)); continue
            return data
        except urllib.error.HTTPError as e:
            if e.code < 500 and e.code != 429:
                raise
        except Exception:  # noqa: BLE001  Netzfehler
            pass
        time.sleep(2 ** attempt)
    raise RuntimeError(f"Wikipedia nicht erreichbar: {url[:200]}")


def cell_of(lat, lon):
    return f"{math.floor(lat / CELL_LAT)}:{math.floor(lon / CELL_LON)}"


def dist(a, b):
    R = 6371000
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = p2 - p1, math.radians(b[1] - a[1])
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(min(1, h)))


def places_in_cell(cell: str) -> list:
    a, b = map(int, cell.split(":"))
    c = ((a + 0.5) * CELL_LAT, (b + 0.5) * CELL_LON)
    radius = min(10_000, math.ceil(dist(c, (c[0] + CELL_LAT / 2, c[1] + CELL_LON / 2)) + 200))
    data = call({"action": "query", "generator": "geosearch", "ggscoord": f"{c[0]}|{c[1]}",
                 "ggsradius": str(radius), "ggslimit": "500", "ggsnamespace": "0",
                 "prop": "coordinates|description|info|pageprops", "ppprop": "wikibase_item|disambiguation",
                 "colimit": "max"})
    out = []
    for p in (data.get("query") or {}).get("pages", []):
        if not p.get("coordinates") or (p.get("pageprops") or {}).get("disambiguation") is not None:
            continue
        lat, lon = p["coordinates"][0]["lat"], p["coordinates"][0]["lon"]
        if cell_of(lat, lon) != cell:  # wie die Pipeline: Kandidat gehört zur Zelle seines Standorts
            continue
        out.append({"pageid": p["pageid"], "title": p["title"], "description": p.get("description", ""),
                    "lat": round(lat, 5), "lon": round(lon, 5), "length": p.get("length", 0),
                    "wikidata": (p.get("pageprops") or {}).get("wikibase_item")})
    return out


def article(pageid: int) -> dict:
    data = call({"action": "query", "pageids": str(pageid), "prop": "extracts|info", "explaintext": "1",
                 "exsectionformat": "plain", "inprop": "url"})
    p = ((data.get("query") or {}).get("pages") or [{}])[0]
    text = p.get("extract") or ""
    m = re.search(r"\n(Literatur|Weblinks|Einzelnachweise|Anmerkungen|Quellen)\n", text)
    if m:
        text = text[:m.start()]
    if len(text) > MAX_CHARS:
        text = text[:MAX_CHARS] + "\n[… Artikel hier gekürzt]"
    return {"text": text, "url": p.get("fullurl") or f"https://de.wikipedia.org/?curid={pageid}"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--min-bytes", type=int, default=2500, help="Artikeltext nur ab dieser Artikellänge laden")
    ap.add_argument("--tiers", default="", help="z. B. 1,2,3 (leer = alle)")
    args = ap.parse_args()
    outdir = pathlib.Path(args.outdir).resolve()
    packages = json.loads((outdir / "packages.json").read_text())
    cells_meta = {c["cell"]: c for c in json.loads((outdir / "cells.json").read_text())}
    tiers = {int(t) for t in args.tiers.split(",") if t}
    (outdir / "pakete").mkdir(exist_ok=True)
    log = open(outdir / "prefetch.log", "a")
    t0 = time.time()
    done = 0
    with ThreadPoolExecutor(args.workers) as pool:
        for pk in packages:
            if tiers and pk["tier"] not in tiers:
                continue
            f = outdir / "pakete" / f"{pk['id']}.json.gz"
            if f.exists():
                done += 1
                continue
            cells = list(pool.map(places_in_cell, pk["cells"]))
            need = [p for places in cells for p in places if p["length"] >= args.min_bytes]
            texts = dict(zip([p["pageid"] for p in need], pool.map(lambda p: article(p["pageid"]), need)))
            for places in cells:
                for p in places:
                    if p["pageid"] in texts:
                        p.update(texts[p["pageid"]])
            pkg = {"id": pk["id"], "tier": pk["tier"],
                   "cells": [{**{k: cells_meta[c][k] for k in ("cell", "lat", "lon", "region", "refs")},
                              "places": places} for c, places in zip(pk["cells"], cells)]}
            tmp = f.with_suffix(".tmp")
            with gzip.open(tmp, "wt", encoding="utf-8") as g:
                json.dump(pkg, g, ensure_ascii=False)
            tmp.rename(f)
            done += 1
            n = sum(len(x) for x in cells)
            msg = f"{time.strftime('%H:%M:%S')} {pk['id']}: {n} Orte, {len(texts)} Texte · {done}/{len(packages)} · {int(time.time() - t0)} s"
            print(msg, flush=True)
            log.write(msg + "\n"); log.flush()
    print("fertig")


if __name__ == "__main__":
    main()
