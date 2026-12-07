#!/usr/bin/env python3
"""Erzeugt aus data/a8-stories.json die Seed-Migration und die Upload-Liste.

Audio-Schlüssel (inhaltsadressiert):
    hash = sha256(f"{model}|{voice_id}|{text}")  (UTF-8, Text ohne Rand-Leerzeichen)
Die Datei liegt im Bucket "audio" unter "<hash>.mp3".

Aufruf:  python3 scripts/build_seed.py
Ausgabe: supabase/migrations/20261207140100_seed_a8_stories.sql
         data/a8-audio-uploads.tsv   (lokale Datei  ->  Bucket-Pfad)
"""
import hashlib, json, re, unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
data = json.loads((ROOT / "data/a8-stories.json").read_text(encoding="utf-8"))
model, voice = data["voice"]["model"], data["voice"]["voice_id"]

def q(s):  # SQL-String
    return "'" + str(s).replace("'", "''") + "'"

def slugify(s):
    s = unicodedata.normalize("NFKD", s.replace("ß", "ss")).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")

def audio_hash(text):
    return hashlib.sha256(f"{model}|{voice}|{text.strip()}".encode("utf-8")).hexdigest()

sql = ["-- Startdaten: 30 Probegeschichten A8 München → Salzburg (Stimme Leon Stern, eleven_v4).",
       "-- Erzeugt von scripts/build_seed.py, nicht von Hand ändern.", ""]
uploads = []
seen_places = {}
for s in data["stories"]:
    pslug = slugify(s["place"])
    if pslug not in seen_places:
        seen_places[pslug] = True
        sql.append(f"insert into public.places (slug, name, location) values ({q(pslug)}, {q(s['place'])}, "
                   f"extensions.st_setsrid(extensions.st_makepoint({s['poi']['lon']}, {s['poi']['lat']}), 4326)::extensions.geography) "
                   f"on conflict (slug) do nothing;")
    h = audio_hash(s["text"])
    sql.append(
        f"insert into public.stories (place_id, slug, title, body, tags, tone, source_number) "
        f"select id, {q('a8-' + s['slug'])}, {q(s['title'])}, {q(s['text'].strip())}, "
        f"array[{', '.join(q(t) for t in s['tags'])}]::text[], {q(s['tone'])}, {s['number']} "
        f"from public.places where slug = {q(pslug)} on conflict (slug) do nothing;")
    sql.append(
        f"insert into public.audio_assets (hash, story_id, model, voice_id, storage_path) "
        f"select {q(h)}, id, {q(model)}, {q(voice)}, {q(h + '.mp3')} from public.stories where slug = {q('a8-' + s['slug'])} "
        f"on conflict (hash) do nothing;")
    t = s["trigger"]
    sql.append(
        f"insert into public.story_triggers (story_id, location, bearing_deg, route_ref, route_km) "
        f"select id, extensions.st_setsrid(extensions.st_makepoint({t['lon']}, {t['lat']}), 4326)::extensions.geography, "
        f"{t['bearing_deg']}, {q(data['route'])}, {t['route_km']} from public.stories where slug = {q('a8-' + s['slug'])};")
    sql.append("")
    uploads.append(f"{s['audio_file']}\t{h}.mp3")

(ROOT / "supabase/migrations/20261207140100_seed_a8_stories.sql").write_text("\n".join(sql), encoding="utf-8")
(ROOT / "data/a8-audio-uploads.tsv").write_text("\n".join(uploads) + "\n", encoding="utf-8")
print(f"{len(data['stories'])} Geschichten, {len(seen_places)} Orte")
