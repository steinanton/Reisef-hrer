#!/usr/bin/env bash
# Fragt den Anthropic-API-Schlüssel verdeckt ab und speichert ihn als Supabase-Secret.
# Der Schlüssel landet weder im Terminal-Verlauf noch in einer Datei im Repo.
set -euo pipefail
REF="xrhuxvfkikynaawvjoij"
printf "Anthropic-API-Schlüssel einfügen (wird nicht angezeigt): "
read -rs KEY; echo
case "$KEY" in sk-ant-*) ;; *) echo "Das sieht nicht wie ein Anthropic-Schlüssel aus (sk-ant-…). Abbruch."; exit 1;; esac
TMP=$(mktemp); chmod 600 "$TMP"; trap 'rm -f "$TMP"' EXIT
printf 'ANTHROPIC_API_KEY=%s\n' "$KEY" > "$TMP"
# --yes: neuere Supabase-CLI fragt sonst nach und bricht ab, ohne etwas zu setzen.
if supabase secrets set --project-ref "$REF" --env-file "$TMP" --yes; then
  if supabase secrets list --project-ref "$REF" 2>/dev/null | grep -q ANTHROPIC_API_KEY; then
    echo "Gespeichert. Rückfragen, „Erzähl mir mehr“ und neue Geschichten sind jetzt aktiv."
  else
    echo "Achtung: Der Schlüssel taucht in der Secret-Liste nicht auf. Bitte Claude Bescheid geben."; exit 1
  fi
else
  echo "Setzen fehlgeschlagen, nichts geändert."; exit 1
fi
