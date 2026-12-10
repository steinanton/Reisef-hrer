# Reiseführer – Roadtrip-Geschichten fürs Auto

Prototyp einer iPhone-App, die beim Fahren automatisch kurze Geschichten zu den Orten erzählt,
an denen man gerade vorbeikommt. Startdaten: 30 Geschichten entlang der A8 München → Salzburg,
vertont mit ElevenLabs `eleven_v4`, Stimme Leon Stern.

## Aufbau

```
ios/                    iPhone-App (SwiftUI, iOS 17+), Projekt wird mit XcodeGen erzeugt
  Reisefuehrer/Services
    TripController      zentrale Steuerung (Standort → Auslösung → Audio); später auch für CarPlay
    TriggerEngine       entscheidet, wann eine Geschichte startet (reine Logik, getestet)
    LocationService     Standort im Hintergrund (CLBackgroundActivitySession)
    StoryPlayer         Warteschlange, Audio-Session duckt Musik/Navigation, Sperrbildschirm-Steuerung
    AudioCache          lädt MP3s einmal und hält sie offline (Dateiname = Inhalts-Hash)
    SupabaseAPI         REST-Aufruf `triggers_near`
    SimulatedDrive      „Testfahrt A8“ am Schreibtisch im Zeitraffer
  Simulation/*.gpx      Strecke für Xcode → Debug → Simulate Location
supabase/migrations     Schema (PostGIS) + Startdaten
data/a8-stories.json    Quelle der Startdaten (Texte, Orte, Auslösepunkte)
scripts/                Seed/GPX erzeugen, Supabase einrichten
```

### Datenmodell (Supabase / Postgres + PostGIS)

| Tabelle | Inhalt |
|---|---|
| `places` | Ort mit Koordinate |
| `stories` | Geschichte (Text, Themen-Tags, Tonlage), mehrere je Ort möglich |
| `audio_assets` | Vertonung, Schlüssel `sha256(model + "|" + voice_id + "|" + text)`; Datei im Bucket `audio` als `<hash>.mp3` |
| `story_triggers` | Auslösepunkt auf der Straße mit Radius und Fahrtrichtung |

`triggers_near(p_lat, p_lon, p_radius_m)` liefert der App alles für die Umgebung in einem Aufruf.
Lesen dürfen alle (Publishable Key), schreiben nur die Service-Rolle (spätere Pipeline).

### Auslösung

Jede Geschichte hat einen Punkt *auf der Autobahn*, nicht am Ort selbst (die Kampenwand ist 6 km weg).
Der Punkt liegt etwa 1,2 km vor der Stelle, an der man dem Ort am nächsten ist, bei „Gleich …“-Geschichten
kürzer. Geschichten am selben Ort sind mindestens 2 km auseinandergezogen. Die App startet eine Geschichte,
wenn sie den Punkt (250 m Radius) in Fahrtrichtung Salzburg (±70°) passiert, auch wenn zwischen zwei
GPS-Messungen eine Lücke ist. Was gerade läuft, wird zu Ende gespielt; die nächste wartet, verfällt aber nach 4 Minuten.

Die Auslösepunkte sind aus einer OSRM-Route berechnet und **nicht vor Ort geprüft** (`checked_on_site: false`).

## Einrichten

1. `brew install supabase/tap/supabase xcodegen`
2. `supabase login`
3. `scripts/setup_supabase.sh ~/Programming/Reiseführer/hoerproben/leon-v4`
4. In `ios/Config/Local.xcconfig` die Apple-Team-ID als `DEVELOPMENT_TEAM` eintragen (Vorlage: `Local.example.xcconfig`).
5. `cd ios && xcodegen && open Reisefuehrer.xcodeproj`

Startdaten ändern: `data/a8-stories.json` bearbeiten, dann `python3 scripts/build_seed.py` und `python3 scripts/build_gpx.py`.

## App-Funktionen

- **Automatisch unterwegs:** Geschichten starten an ihren Auslösepunkten, die Pipeline schreibt voraus neue.
- **Was ist hier?** erzählt sofort die passendste noch nicht gehörte Geschichte im Umkreis von 25 km.
- **Frage stellen:** Sprachchat zur laufenden oder letzten Geschichte (Spracherkennung auf dem iPhone,
  Antwort über die Edge Function `ask`, vorgelesen mit Leons Stimme über `eleven_flash_v2_5`).
  Modell per Secret `CHAT_MODEL` (Standard `claude-opus-5-5`, Aufwand niedrig).
- **Themen:** zwölf Themen an- und abwählen; Daumen hoch/runter lernt Vorlieben (lokal) und landet in
  `story_feedback` (nur über `submit_feedback()`; Auswertung `story_feedback_summary`).
- **CarPlay (Audio):** Liste mit „Was ist hier?“, „Frage stellen“, Fahrt starten und Geschichten in der Nähe;
  „Läuft gerade“ mit Daumen und Mikrofon. Im Simulator: I/O → External Displays → CarPlay.
  Für echte Autos braucht es die CarPlay-Berechtigung von Apple (bezahltes Developer-Konto),
  dann `Reisefuehrer-Simulator.entitlements` auch für Geräte-Builds eintragen.

Einrichten der Server-Teile: `scripts/setup_app_features.sh`.

## Nächste Schritte

3. Geschichten-Pipeline: Orte vor dem Fahrzeug finden, Text + Vertonung erzeugen, in `audio_assets` cachen.
4. CarPlay („Was ist hier?“) und Sprachchat: neue `CPTemplateApplicationScene`, die `TripController.shared` nutzt.
