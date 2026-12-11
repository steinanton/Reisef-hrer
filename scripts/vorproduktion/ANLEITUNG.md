# Anleitung für schreibende Agenten (Vorproduktion)

Du bearbeitest ein oder mehrere **Pakete** (je ~10 Suchzellen) und schreibst Geschichten für den Audio-Reiseführer.
Nur Texte, keine Vertonung. Kein Netz nötig: Alles steht im Paket.

## Eingabe

`/mnt/project-files/vorproduktion/pakete/<ID>.json.gz` (gzip-JSON; IDs T… = Bayern/Österreich/Schweiz, D… = übriges Deutschland):
`{id, tier, cells: [{cell, lat, lon, region, refs, places: [{pageid, title, description, lat, lon, length, text?, url?}]}]}`
`text` ist der Wikipedia-Artikel als Klartext (nur bei Artikeln ab ~2.500 Bytes).

Lesen: `python3 -c "import gzip,json;d=json.load(gzip.open('PFAD','rt'))"` und dir Listen ausgeben lassen.
Nicht ganze Pakete auf einmal ausgeben, sondern erst Titel/Beschreibung/Länge, dann gezielt Artikeltexte.

## Maßstab

Lies vor dem ersten Paket (Kopien in `/mnt/project-files/vorproduktion/maßstab/`):
- `writer.ts`: `TRIAGE_SYSTEM` (Auswahl) und `WRITER_SYSTEM` (Schreiben). Halte dich genau daran.
- `stilbuch.ts`: die 30 Beispielgeschichten. Ton, Länge (450–750 Zeichen), Dramaturgie treffen.

Kurz: eine einzige packende Geschichte pro Ort, Einstieg mitten hinein, gesprochene kurze Sätze, Pointe am Ende.
Nur Tatsachen aus dem Artikel. Nie „links/rechts/gleich siehst du“ (Auslöser ist ein Kreis ohne Fahrtrichtung).
Mindestens Punktzahl 7, sonst schweigen. Die meisten Orte haben keine Geschichte, das ist in Ordnung.

Rechtlich wichtig (Wikipedia steht unter CC BY-SA): Übernimm nur Tatsachen, nie Formulierungen.
Keine Sätze oder Satzteile aus dem Artikel abschreiben oder eng umformulieren; erzähle frei in eigenen Worten,
mit eigener Dramaturgie. Wörtliche Zitate nur, wenn sie im Artikel als Zitat einer historischen Person stehen und kurz sind.
`source_url` immer angeben (für die Quellenangabe in der App).

## Ablauf je Zelle

1. Triage über alle Orte der Zelle (Titel, Beschreibung, Länge), streng, höchstens 5 Kandidaten.
   Kandidaten ohne `text` nur, wenn der Titel stark ist; dann darfst du den Artikel per WebFetch auf de.wikipedia lesen.
2. Je Kandidat den Artikeltext lesen, urteilen, ggf. schreiben.
3. Keine Doppelungen: nicht dieselbe Geschichte zweimal (auch nicht über einen Personen- und einen Ortsartikel),
   und nichts, was schon in `maßstab/a8-stories.json`, `maßstab/a95-stories.json` oder
   `/mnt/project-files/a8-ns/a8-ns-stories.json` erzählt ist.

## Ausgabe

Pro Paket eine Datei `/mnt/project-files/vorproduktion/ergebnisse/<ID>.json`, erst schreiben, wenn das Paket fertig ist
(zuerst als `<ID>.json.tmp`, dann umbenennen):

```json
{
  "package": "T2-0042",
  "stories": [
    {"pageid": 123, "title": "…", "place_name": "…", "lat": 47.1, "lon": 11.2, "radius_km": 2.5,
     "tags": ["geschichte"], "tone": "staunend", "hook": "…", "score": 8,
     "source_url": "https://de.wikipedia.org/wiki/…", "text": "…"}
  ],
  "rejected": [{"pageid": 456, "title": "…", "score": 5, "reason": "nur Baugeschichte"}],
  "cells": ["796:133", "…"]
}
```

- `lat`/`lon` aus dem Paket übernehmen (Koordinate des Artikels). `pageid` immer angeben.
- `tags`: 1–2 aus geschichte, menschen-schicksale, kriminalfaelle-raetsel, sagen-legenden, katastrophe,
  was-fast-passiert-waere, technik, natur, kultur, essen-trinken, sport, kinder.
- `rejected`: nur Kandidaten, deren Artikel du gelesen und verworfen hast. Alle anderen gelten als übersprungen.
- `cells`: alle Zellen des Pakets (auch ohne Geschichte), damit sie als abgesucht gelten.

Melde am Ende kurz: Paket-IDs, Anzahl Geschichten, Anzahl gelesener Artikel. Keine Texte in die Antwort.
