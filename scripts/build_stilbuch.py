#!/usr/bin/env python3
"""Erzeugt supabase/functions/_shared/stilbuch.ts aus data/a8-stories.json.
Die gewählten Nummern sind die Stilvorlagen, die der Pipeline als Beispiele dienen."""
import json, pathlib
ROOT = pathlib.Path(__file__).resolve().parent.parent
PICK = [10, 15, 20, 21, 23, 28, 30, 19, 11, 24]
d = json.loads((ROOT / "data/a8-stories.json").read_text())
ex = [{"title": s["title"], "place": s["place"], "tags": s["tags"], "tone": s["tone"], "text": s["text"]}
      for s in (d["stories"][n - 1] for n in PICK)]
out = ("// Erzeugt aus data/a8-stories.json (Stilbuch, von Anton als Vorlage bestätigt). Nicht von Hand bearbeiten,\n"
       "// sondern mit `python3 scripts/build_stilbuch.py` neu erzeugen.\n"
       "export const STILBUCH: { title: string; place: string; tags: string[]; tone: string; text: string }[] = "
       + json.dumps(ex, ensure_ascii=False, indent=2) + ";\n")
(ROOT / "supabase/functions/_shared/stilbuch.ts").write_text(out)
print(f"{len(ex)} Beispiele geschrieben")
