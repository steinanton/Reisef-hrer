#!/usr/bin/env python3
"""Wikipedia vorladen, ohne KI: je Paket (aus corridors.py) alle Orte jeder Zelle samt Artikeltext.

  python3 prefetch.py OUTDIR [--workers 4] [--min-bytes 2500] [--tiers 1,2,3]

Schreibt OUTDIR/pakete/<id>.json.gz, Paket für Paket in der Reihenfolge von packages.json.
Fertige Pakete werden übersprungen, also jederzeit abbrech- und wiederaufnehmbar.
Ortssuche wie die Pipeline (supabase/functions/_shared/wikipedia.ts); Artikeltexte gebündelt (20 je Anfrage)
als Wikitext, grob in Klartext umgewandelt. Fehler einzelner Zellen/Texte brechen den Lauf nicht ab.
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


SECTION_END = re.compile(r"\n=+\s*(Literatur|Weblinks|Einzelnachweise|Anmerkungen|Quellen|Siehe auch)\s*=+", re.I)


def wikitext_to_text(w: str) -> str:
    """Grobe Umwandlung Wikitext -> Klartext (für das Lesen durch Claude genügt das)."""
    w = re.sub(r"<!--.*?-->", "", w, flags=re.S)
    w = re.sub(r"<ref[^>/]*/>", "", w)
    w = re.sub(r"<ref[^>]*>.*?</ref>", "", w, flags=re.S)
    m = SECTION_END.search(w)
    if m:
        w = w[:m.start()]
    for _ in range(20):  # Vorlagen von innen nach außen
        w2 = re.sub(r"\{\{[^{}]*\}\}", "", w)
        if w2 == w:
            break
        w = w2
    w = re.sub(r"\{\|.*?\|\}", "", w, flags=re.S)
    for _ in range(10):
        w2 = re.sub(r"\[\[(?:Datei|Bild|File|Image|Kategorie|Category):[^\[\]]*\]\]", "", w, flags=re.I)
        w2 = re.sub(r"\[\[[^\[\]|]*\|([^\[\]]*)\]\]", r"\1", w2)
        w2 = re.sub(r"\[\[([^\[\]|]*)\]\]", r"\1", w2)
        if w2 == w:
            break
        w = w2
    w = re.sub(r"\[https?://\S+\s([^\]]*)\]", r"\1", w)
    w = re.sub(r"\[https?://\S+\]", "", w)
    w = re.sub(r"<[^>]+>", "", w)
    w = re.sub(r"'{2,}", "", w)
    w = re.sub(r"^(=+)\s*(.*?)\s*\1\s*$", r"\n\2", w, flags=re.M)
    w = re.sub(r"^__\w+__$", "", w, flags=re.M)
    w = re.sub(r"\n{3,}", "\n\n", w).strip()
    if len(w) > MAX_CHARS:
        w = w[:MAX_CHARS] + "\n[… Artikel hier gekürzt]"
    return w


def articles(pageids: list) -> dict:
    """Artikeltexte für bis zu 20 Seiten in einer Anfrage (Wikitext, grob in Klartext umgewandelt)."""
    out = {}
    try:
        data = call({"action": "query", "pageids": "|".join(map(str, pageids)), "prop": "revisions|info",
                     "rvprop": "content", "rvslots": "main", "inprop": "url"})
    except Exception as e:  # noqa: BLE001  Paket trotzdem weiterführen, diese Texte fehlen dann
        print(f"  Texte fehlen ({len(pageids)} Seiten): {e}", flush=True)
        return out
    for p in (data.get("query") or {}).get("pages", []):
        revs = p.get("revisions") or []
        if not revs:
            continue
        wt = ((revs[0].get("slots") or {}).get("main") or {}).get("content", "")
        out[p["pageid"]] = {"text": wikitext_to_text(wt),
                            "url": p.get("fullurl") or f"https://de.wikipedia.org/?curid={p['pageid']}"}
    return out


def safe_places(cell: str) -> list:
    try:
        return places_in_cell(cell)
    except Exception as e:  # noqa: BLE001
        print(f"  Zelle {cell} übersprungen: {e}", flush=True)
        return None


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
            cells = list(pool.map(safe_places, pk["cells"]))
            if any(c is None for c in cells):
                print(f"  {pk['id']}: Zelle fehlgeschlagen, Paket später erneut", flush=True)
                continue
            need = [p["pageid"] for places in cells for p in places if p["length"] >= args.min_bytes]
            texts = {}
            for part in pool.map(articles, [need[i:i + 20] for i in range(0, len(need), 20)]):
                texts.update(part)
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
