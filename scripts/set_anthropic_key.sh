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
supabase secrets set --project-ref "$REF" --env-file "$TMP" >/dev/null
echo "Gespeichert. Die Pipeline schreibt ab jetzt selbst Geschichten."
