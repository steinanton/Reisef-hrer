#!/bin/bash
# Auf dem Mac: Korridor-Zellen bestimmen und Wikipedia vorladen. Läuft im Hintergrund, wach gehalten.
#   bash run_prefetch.sh ~/Programming/Reiseführer/vorproduktion
set -e
OUT="${1:-$HOME/Programming/Reiseführer/vorproduktion}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"
nohup caffeinate -i bash -c "python3 '$HERE/corridors.py' '$OUT' && python3 '$HERE/prefetch.py' '$OUT' --workers 4" \
  >> "$OUT/run.log" 2>&1 &
echo "gestartet (PID $!), Fortschritt: tail -f '$OUT/run.log'"
