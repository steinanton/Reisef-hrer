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
echo "Fertig. Für den Chat muss ANTHROPIC_API_KEY gesetzt sein: $(supabase secrets list --project-ref "$REF" 2>/dev/null | grep -q ANTHROPIC_API_KEY && echo ja || echo 'nein → scripts/set_anthropic_key.sh')"
