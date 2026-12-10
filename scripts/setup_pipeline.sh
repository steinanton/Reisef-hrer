#!/usr/bin/env bash
# Richtet die Geschichten-Pipeline auf Supabase ein: Datenbank-Erweiterung, Secrets, Edge Function.
# Aufruf (im Repo-Ordner): scripts/setup_pipeline.sh /Pfad/zur/.env-mit-ElevenLabs-Schlüssel
# Gibt keine Schlüssel aus. Der Anthropic-Schlüssel wird separat mit scripts/set_anthropic_key.sh gesetzt.
set -euo pipefail
cd "$(dirname "$0")/.."
REF="xrhuxvfkikynaawvjoij"
ENV_FILE="${1:?Pfad zur .env mit dem ElevenLabs-Schlüssel angeben}"

[ -f supabase/config.toml ] || [ -f supabase/config.jsonc ] || supabase init --force >/dev/null
supabase link --project-ref "$REF" >/dev/null

echo "→ Datenbank-Erweiterung"
supabase db push --linked

# Pipeline-Token: einmal erzeugen, dann wiederverwenden (steht in der lokalen Xcode-Konfiguration).
touch ios/Config/Local.xcconfig
TOKEN=$(sed -n 's/^PIPELINE_TOKEN *= *//p' ios/Config/Local.xcconfig | tail -1)
if [ -z "$TOKEN" ]; then
  TOKEN=$(openssl rand -hex 24)
  echo "PIPELINE_TOKEN = $TOKEN" >> ios/Config/Local.xcconfig
fi

# ElevenLabs-Schlüssel aus der .env lesen, ohne ihn anzuzeigen.
EL_KEY=$( set -a; . "$ENV_FILE" >/dev/null 2>&1; printf '%s' "${ELEVENLABS_API_KEY:-${ELEVEN_API_KEY:-${XI_API_KEY:-}}}" )
[ -n "$EL_KEY" ] || { echo "Kein ElevenLabs-Schlüssel in $ENV_FILE gefunden (ELEVENLABS_API_KEY)"; exit 1; }

TMP=$(mktemp); chmod 600 "$TMP"; trap 'rm -f "$TMP"' EXIT
printf 'PIPELINE_TOKEN=%s\nELEVENLABS_API_KEY=%s\n' "$TOKEN" "$EL_KEY" > "$TMP"
echo "→ Secrets setzen (PIPELINE_TOKEN, ELEVENLABS_API_KEY)"
supabase secrets set --project-ref "$REF" --env-file "$TMP" >/dev/null

echo "→ Edge Function deployen"
supabase functions deploy generate-ahead --project-ref "$REF" --no-verify-jwt

echo "Fertig. Anthropic-Schlüssel gesetzt? $(supabase secrets list --project-ref "$REF" 2>/dev/null | grep -q ANTHROPIC_API_KEY && echo ja || echo 'nein → scripts/set_anthropic_key.sh')"
