#!/usr/bin/env bash
# Alerts via Telegram when the external trigger (cron-job.org calling
# workflow_dispatch every 10 minutes) stops working, e.g. because the
# GitHub token expired or the service is down.
#
# Runs from GitHub's own (slow, best-effort) schedule, so it is independent
# of the trigger it watches. Notifies only on transitions (ok <-> stale).
#
# Env:
#   GH_TOKEN, GITHUB_REPOSITORY            (to query workflow runs)
#   TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID   (if unset, prints instead of sending)
#   MAX_AGE_MINUTES  threshold (default: 30)
#   LAST_DISPATCH    ISO timestamp override, for testing without the API
#   STATE_FILE       last status (default: watchdog.txt)
set -euo pipefail

MAX_AGE_MINUTES="${MAX_AGE_MINUTES:-30}"
STATE_FILE="${STATE_FILE:-watchdog.txt}"

notify() {
  local text="$1"
  if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
    echo "[notify] $text"
    return
  fi
  curl -sS --fail -o /dev/null \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=${text}"
}

last="${LAST_DISPATCH:-}"
if [[ -z "$last" ]]; then
  last="$(gh api "repos/${GITHUB_REPOSITORY}/actions/workflows/check.yml/runs?event=workflow_dispatch&per_page=1" \
    -q '.workflow_runs[0].created_at // empty')"
fi

now="$(date -u +%s)"
if [[ -n "$last" ]]; then
  last_epoch="$(date -u -d "$last" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$last" +%s)"
  age_min=$(( (now - last_epoch) / 60 ))
else
  age_min=999999
fi

status="ok"
(( age_min > MAX_AGE_MINUTES )) && status="stale"

previous="$(cat "$STATE_FILE" 2>/dev/null || echo "ok")"
echo "status=$status previous=$previous last_dispatch=${last:-none} age_min=$age_min"

if [[ "$status" != "$previous" ]]; then
  case "$status" in
    stale) notify "⏰ Consulate monitor: no external trigger for ${age_min} min (last: ${last:-never}). Check cron-job.org and the GitHub token (expires 2027-04-30). Checks now depend on GitHub's slow schedule." ;;
    ok)    notify "✅ Consulate monitor: external trigger is running again." ;;
  esac
fi

echo "$status" > "$STATE_FILE"
