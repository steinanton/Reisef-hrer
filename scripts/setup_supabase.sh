#!/usr/bin/env bash
# Richtet das Supabase-Projekt ein und lädt die 30 A8-Geschichten hoch.
# Voraussetzung: `supabase login` (Browser) ist erledigt.
# Aufruf: scripts/setup_supabase.sh /Pfad/zu/hoerproben/leon-v4
# Gibt keine Schlüssel aus.
set -euo pipefail
cd "$(dirname "$0")/.."
REF="xrhuxvfkikynaawvjoij"
AUDIO_DIR="${1:?Pfad zum Ordner mit 01-neubiberg.mp3 … angeben}"

[ -f supabase/config.toml ] || supabase init --force >/dev/null
supabase link --project-ref "$REF"
supabase db push --linked

while IFS=$'\t' read -r src dst; do
  [ -n "$src" ] || continue
  echo "→ $src"
  supabase storage cp "$AUDIO_DIR/$src" "ss:///audio/$dst" --linked --experimental
done < data/a8-audio-uploads.tsv

# Publishable Key (öffentlich, für Apps gedacht) in die lokale, nicht eingecheckte Xcode-Konfiguration.
KEY=$(supabase projects api-keys --project-ref "$REF" -o json \
  | python3 -c 'import json,sys; ks=json.load(sys.stdin); print(next((k["api_key"] for k in ks if str(k.get("api_key","")).startswith("sb_publishable_")), next(k["api_key"] for k in ks if k.get("name")=="anon")))')
touch ios/Config/Local.xcconfig
grep -v '^SUPABASE_PUBLISHABLE_KEY' ios/Config/Local.xcconfig > ios/Config/Local.xcconfig.tmp || true
echo "SUPABASE_PUBLISHABLE_KEY = $KEY" >> ios/Config/Local.xcconfig.tmp
mv ios/Config/Local.xcconfig.tmp ios/Config/Local.xcconfig
echo "Fertig: Schema, Daten und $(wc -l < data/a8-audio-uploads.tsv | tr -d ' ') Audiodateien."
