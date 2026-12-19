#!/usr/bin/env bash
# Checks whether the Spanish Consulate in Buenos Aires has opened appointments
# for "Registro de Matrícula Consular - Altas" and notifies via Telegram.
#
# Detection rule: the page shows a known "no appointments" message while closed.
# If that message disappears, something changed -> notify.
#
# Usage:
#   ./check.sh                 # fetch the live page
#   ./check.sh path/to/page    # use a local HTML file (for testing)
#
# Env:
#   TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID  (if unset, prints instead of sending)
#   STATE_FILE   file holding the last notified status (default: state.txt)
#
# Output: writes the current status (closed | open | error) to $STATE_FILE.
set -euo pipefail

URL="https://www.cgeonline.com.ar/tramites/citas/varios/cita-varios.html?t=4"
CLOSED_MARKER="no hay citas disponibles"
STATE_FILE="${STATE_FILE:-state.txt}"

notify() {
  local text="$1"
  if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
    echo "[notify] $text"
    return
  fi
  curl -sS --fail -o /dev/null \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=${text}" \
    --data-urlencode "disable_web_page_preview=true"
}

fetch_page() {
  if [[ $# -gt 0 ]]; then
    cat "$1"
  else
    curl -sSL --fail --max-time 30 -A "Mozilla/5.0 (Macintosh)" "$URL"
  fi
}

status="error"
if html="$(fetch_page "$@" 2>/dev/null)" && [[ -n "$html" ]]; then
  if grep -qi "$CLOSED_MARKER" <<<"$html"; then
    status="closed"
  elif grep -qi "cgeonline\|consulado" <<<"$html"; then
    status="open"
  fi
fi

previous="$(cat "$STATE_FILE" 2>/dev/null || echo "closed")"
echo "status=$status previous=$previous"

# Notify only on transitions, so the same alert is not repeated every run.
if [[ "$status" != "$previous" ]]; then
  case "$status" in
    open)   notify "🚨 It looks like there are appointments for Alta en Matrícula! Book now: $URL" ;;
    error)  notify "⚠️ Consulate monitor: could not read the page. Check manually: $URL" ;;
    closed) [[ "$previous" == "open" ]] && notify "Appointments closed again. Monitor still running." ;;
  esac
fi

echo "$status" > "$STATE_FILE"
