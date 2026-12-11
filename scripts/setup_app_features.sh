#!/usr/bin/env bash
# Spielt die Erweiterung für Bewertungen ein und deployt die Chat-Funktion „ask“.
# Voraussetzung: scripts/setup_pipeline.sh lief schon (Secrets PIPELINE_TOKEN, ELEVENLABS_API_KEY).
# Gibt keine Schlüssel aus.
set -euo pipefail
cd "$(dirname "$0")/.."
REF="xrhuxvfkikynaawvjoij"
supabase link --project-ref "$REF" >/dev/null
echo "→ Datenbank (Tabelle story_feedback, Funktion submit_feedback)"
supabase db push --linked
echo "→ Edge Function ask"
supabase functions deploy ask --project-ref "$REF" --no-verify-jwt
echo "→ Edge Function cues (Richtungsansagen)"
supabase functions deploy cues --project-ref "$REF" --no-verify-jwt
# Ansagen einmalig erzeugen (nur fehlende). Token aus der lokalen App-Konfiguration, nicht ausgegeben.
TOKEN="$(sed -n 's/^PIPELINE_TOKEN *= *//p' ios/Config/Local.xcconfig | head -1)"
if [ -n "$TOKEN" ]; then
  curl -sS -X POST "https://$REF.supabase.co/functions/v1/cues" -H "x-pipeline-token: $TOKEN" \
    -H "Content-Type: application/json" -d '{}' | head -c 600; echo
else
  echo "PIPELINE_TOKEN nicht in ios/Config/Local.xcconfig gefunden, Ansagen nicht erzeugt."
fi
echo "Fertig. Für den Chat muss ANTHROPIC_API_KEY gesetzt sein: $(supabase secrets list --project-ref "$REF" 2>/dev/null | grep -q ANTHROPIC_API_KEY && echo ja || echo 'nein → scripts/set_anthropic_key.sh')"
