#!/bin/bash
#
# gitlabsync-run.sh
#
# Startet gitlab_sync.py sync (uv) und schreibt am Ende eine Statuszeile im Format
#   <ISO-Zeitstempel> gitlabsync: OK|FAIL ...
# damit doctor.sh den letzten Lauf erkennen kann.
# Wird stuendlich von launchd aufgerufen (Label com.guido.gitlabsync).

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

HERE="$(cd "$(dirname "$0")" && pwd)"
PY_SCRIPT="$HERE/gitlab_sync.py"
LOG="$HOME/Library/Logs/gitlabsync.out.log"
LOCKDIR="${TMPDIR:-/tmp}/com.guido.gitlabsync.lock"

stamp() { date '+%Y-%m-%dT%H:%M:%S%z'; }

# Log nicht endlos wachsen lassen (letzte 2000 Zeilen behalten)
if [[ -f "$LOG" ]] && (( $(wc -l < "$LOG") > 4000 )); then
  tail -n 2000 "$LOG" > "$LOG.tmp" && cat "$LOG.tmp" > "$LOG" && rm -f "$LOG.tmp"
fi

# Nicht zwei Laeufe gleichzeitig
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  echo "$(stamp) gitlabsync: SKIP (laeuft bereits)"
  exit 0
fi
trap 'rmdir "$LOCKDIR" 2>/dev/null' EXIT

UV_BIN="$(command -v uv)"
if [[ -z "$UV_BIN" ]]; then
  echo "$(stamp) gitlabsync: FAIL (uv nicht gefunden - brew install uv)"
  exit 1
fi
if [[ ! -f "$PY_SCRIPT" ]]; then
  echo "$(stamp) gitlabsync: FAIL (Skript fehlt: $PY_SCRIPT)"
  exit 1
fi

OUT="$("$UV_BIN" run --script "$PY_SCRIPT" sync 2>&1)"
RC=$?

echo "$OUT"

SUMMARY="$(printf '%s\n' "$OUT" | grep -E '^Zusammenfassung:' | tail -n 1)"
# Bei Fehlern zusaetzlich die erste Fehlerzeile (z. B. abgelaufenes Token) zeigen
ERRLINE="$(printf '%s\n' "$OUT" | grep -E '^Kein Zugriff|^Kein Token|^Liste |^GitLab-Fehler|^gitlab_url|^Fehler|FEHLER' | head -n 1)"

if (( RC == 0 )); then
  echo "$(stamp) gitlabsync: OK ${SUMMARY}"
else
  echo "$(stamp) gitlabsync: FAIL (rc=$RC) ${ERRLINE} ${SUMMARY}"
fi
exit $RC
