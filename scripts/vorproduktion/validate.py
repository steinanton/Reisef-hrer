#!/usr/bin/env python3
"""Prüft Ergebnisdateien der Vorproduktion gegen das Importformat und die Regeln der App.

  python3 validate.py ergebnisse/T1-0001.json [...]      Fehler je Datei, Exit-Code 1 bei Fehlern
  python3 validate.py --all ERGEBNIS_ORDNER [--pakete PAKET_ORDNER]   alle prüfen, doppelte pageids über Dateien finden
"""
import glob, gzip, json, math, os, re, sys

TAGS = {"geschichte", "menschen-schicksale", "kriminalfaelle-raetsel", "sagen-legenden", "katastrophe",
        "was-fast-passiert-waere", "technik", "natur", "kultur", "essen-trinken", "sport", "kinder"}
SIG = {"ort", "region", "wahrzeichen"}
FORBIDDEN = re.compile(r"\b(links|rechts|linker hand|rechter hand|zur linken|zur rechten|gleich siehst|gleich taucht|"
                       r"gleich kommt|in wenigen sekunden|in ein paar sekunden|vor dir auf der|hinter dir|"
                       r"du bist noch in|du verlässt|fahrtrichtung|in kürze siehst)\b", re.I)
PKG_DIR = os.environ.get("PAKETE", "/mnt/project-files/vorproduktion/pakete")


def package_places(pkg_id, pkg_dir):
    f = os.path.join(pkg_dir, f"{pkg_id}.json.gz")
    if not os.path.exists(f):
        return None
    d = json.load(gzip.open(f, "rt"))
    return {p["pageid"]: p for c in d["cells"] for p in c["places"]}, [c["cell"] for c in d["cells"]]


def check(path, pkg_dir=PKG_DIR):
    errs = []
    try:
        d = json.load(open(path))
    except Exception as e:  # noqa: BLE001
        return [f"kein gültiges JSON: {e}"], []
    for k in ("package", "stories", "rejected", "cells"):
        if k not in d:
            errs.append(f"Feld {k} fehlt")
    pk = package_places(d.get("package", ""), pkg_dir)
    places, cells = pk if pk else ({}, [])
    if pk and sorted(d.get("cells", [])) != sorted(cells):
        errs.append("cells stimmt nicht mit den Zellen des Pakets überein")
    seen = set()
    for i, s in enumerate(d.get("stories", [])):
        w = f"Geschichte {i + 1} ({s.get('title', '?')})"
        for k, t in (("pageid", int), ("title", str), ("place_name", str), ("lat", (int, float)), ("lon", (int, float)),
                     ("radius_km", (int, float)), ("tags", list), ("tone", str), ("hook", str), ("score", int),
                     ("source_url", str), ("text", str), ("significance", str)):
            if not isinstance(s.get(k), t) or s.get(k) in ("", []):
                errs.append(f"{w}: Feld {k} fehlt oder falscher Typ")
        if s.get("pageid") in seen:
            errs.append(f"{w}: pageid doppelt")
        seen.add(s.get("pageid"))
        if places:
            p = places.get(s.get("pageid"))
            if not p:
                errs.append(f"{w}: pageid nicht im Paket")
            elif abs(p["lat"] - s.get("lat", 0)) > 0.002 or abs(p["lon"] - s.get("lon", 0)) > 0.002:
                errs.append(f"{w}: lat/lon weicht von der Artikelkoordinate ab ({p['lat']}, {p['lon']})")
        r = s.get("radius_km")
        if isinstance(r, (int, float)) and not 1.5 <= r <= 15:
            errs.append(f"{w}: radius_km {r} außerhalb 1,5–15")
        if s.get("significance") not in SIG:
            errs.append(f"{w}: significance muss ort/region/wahrzeichen sein")
        bad = [t for t in s.get("tags", []) if t not in TAGS]
        if bad or not 1 <= len(s.get("tags", [])) <= 2:
            errs.append(f"{w}: tags ungültig {bad or s.get('tags')}")
        if isinstance(s.get("score"), int) and s["score"] < 7:
            errs.append(f"{w}: score unter 7, dann lieber weglassen")
        text = s.get("text", "")
        if not 380 <= len(text) <= 900:
            errs.append(f"{w}: Text hat {len(text)} Zeichen (Ziel 450–750)")
        m = FORBIDDEN.search(text)
        if m:
            errs.append(f"{w}: Richtungsangabe im Text: „{m.group(0)}“")
        if re.search(r"[\[\]()]", text):
            errs.append(f"{w}: Klammern im Text")
    return errs, [s.get("pageid") for s in d.get("stories", [])]


def main():
    args = sys.argv[1:]
    pkg_dir = PKG_DIR
    if "--pakete" in args:
        i = args.index("--pakete"); pkg_dir = args[i + 1]; del args[i:i + 2]
    files = sorted(glob.glob(os.path.join(args[1], "*.json"))) if args and args[0] == "--all" else args
    bad, ids = 0, {}
    for f in files:
        errs, pids = check(f, pkg_dir)
        for p in pids:
            ids.setdefault(p, []).append(os.path.basename(f))
        if errs:
            bad += 1
            print(f"✗ {f}"); [print("   -", e) for e in errs]
        else:
            print(f"✓ {f}")
    dup = {p: fs for p, fs in ids.items() if len(fs) > 1}
    for p, fs in dup.items():
        print(f"✗ pageid {p} in mehreren Dateien: {fs}")
    sys.exit(1 if bad or dup else 0)


if __name__ == "__main__":
    main()
