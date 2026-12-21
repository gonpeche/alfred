#!/usr/bin/env bash
# Checks whether the Spanish Consulate in Buenos Aires has opened appointments
# for "Registro de Matrícula Consular - Altas" and notifies via Telegram.
#
# Detection rule: the page shows a known "no appointments" message while closed.
# If that message disappears, something changed -> notify, attaching a
# screenshot and the exact HTML that was downloaded, as evidence.
#
# Usage:
#   ./check.sh                 # fetch the live page
#   ./check.sh path/to/page    # use a local HTML file (for testing)
#
# Env:
#   TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID  (if unset, prints instead of sending)
#   STATE_FILE   file holding the last notified status (default: state.txt)
#   EVIDENCE_DIR where page.html / page.png are written (default: evidence)
#   CHROME       Chrome/Chromium binary for screenshots (auto-detected)
#
# Output: writes the current status (closed | open | error) to $STATE_FILE.
# An unrecognized page (e.g. an anti-bot challenge) leaves it unchanged.
set -euo pipefail

URL="https://www.cgeonline.com.ar/tramites/citas/varios/cita-varios.html?t=4"
BASE_HREF="https://www.cgeonline.com.ar/tramites/citas/varios/"
CLOSED_MARKER="no hay citas disponibles"
# Title/heading of the real appointment page (accent-free prefix on purpose).
PAGE_MARKER="Solicitar cita para alta en matr"
ATTEMPTS="${ATTEMPTS:-3}"
RETRY_DELAY="${RETRY_DELAY:-15}"
STATE_FILE="${STATE_FILE:-state.txt}"
EVIDENCE_DIR="${EVIDENCE_DIR:-evidence}"

telegram_enabled() {
  [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]]
}

notify() {
  local text="$1"
  if ! telegram_enabled; then
    echo "[notify] $text"
    return
  fi
  curl -sS --fail -o /dev/null \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=${text}" \
    --data-urlencode "disable_web_page_preview=true"
}

# send_file <sendPhoto|sendDocument> <photo|document> <path> <caption>
# Failures are logged but never abort the run: the text alert matters most.
send_file() {
  local method="$1" field="$2" path="$3" caption="$4"
  if ! telegram_enabled; then
    echo "[notify:$method] $path ($caption)"
    return
  fi
  curl -sS --fail -o /dev/null \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/${method}" \
    --form-string "chat_id=${TELEGRAM_CHAT_ID}" \
    --form-string "caption=${caption}" \
    -F "${field}=@${path}" \
    || echo "warning: $method failed for $path" >&2
}

find_chrome() {
  if [[ -n "${CHROME:-}" ]]; then echo "$CHROME"; return; fi
  local candidate
  for candidate in google-chrome google-chrome-stable chromium chromium-browser \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; do
    if command -v "$candidate" >/dev/null 2>&1 || [[ -x "$candidate" ]]; then
      echo "$candidate"
      return
    fi
  done
}

# Renders the downloaded HTML (not a fresh load) so the image shows exactly
# what the check saw. A <base> tag keeps the site's CSS and images working.
screenshot() {
  local html_file="$1" png_file="$2" chrome dir
  chrome="$(find_chrome)"
  if [[ -z "$chrome" ]]; then
    echo "warning: no Chrome found, skipping screenshot" >&2
    return 1
  fi
  dir="$(cd "$(dirname "$html_file")" && pwd)"
  # Scripts are stripped: the page content is static HTML, and scripts (e.g.
  # an auto-reload) would make the render differ from what was downloaded.
  # (Chrome's scriptEnabled=false setting breaks headless screenshots.)
  perl -0pe "s|<script\b.*?</script>||gis; s|<head([^>]*)>|<head\$1><base href=\"${BASE_HREF}\">|i" \
    "$html_file" > "$dir/render.html"
  if ! "$chrome" --headless=new --disable-gpu --no-sandbox --hide-scrollbars \
    --window-size=1280,1800 --virtual-time-budget=3000 \
    --screenshot="$png_file" "file://$dir/render.html" >/dev/null 2>"$dir/chrome.log" \
    || [[ ! -s "$png_file" ]]; then
    echo "warning: screenshot failed, see $dir/chrome.log" >&2
    tail -5 "$dir/chrome.log" >&2 || true
    return 1
  fi
}

# Text of the page's alert boxes, to quote it in the Telegram message.
alert_text() {
  perl -0ne 'while (/<div[^>]*class="[^"]*alert[^"]*"[^>]*>(.*?)<\/div>/gsi) {
    my $t = $1; $t =~ s/<[^>]+>//g; $t =~ s/\s+/ /g; $t =~ s/^ | $//g;
    print "$t\n" if length $t }' <<<"$1" | head -c 600
}

fetch_page() {
  if [[ $# -gt 0 ]]; then
    cat "$1"
  else
    curl -sSL --fail --max-time 30 -A "Mozilla/5.0 (Macintosh)" "$URL"
  fi
}

# closed  : the real page, showing the "no appointments" message
# open    : the real page, without that message
# unknown : anything else (anti-bot "One moment, please..." challenge,
#           maintenance page...). Never treated as open.
# error   : the page could not be downloaded at all
classify() {
  local html="$1"
  if [[ -z "$html" ]]; then
    echo "error"
  elif ! grep -qi "$PAGE_MARKER" <<<"$html"; then
    echo "unknown"
  elif grep -qi "$CLOSED_MARKER" <<<"$html"; then
    echo "closed"
  else
    echo "open"
  fi
}

# The anti-bot challenge is intermittent: retry a few times before giving up.
status="error"
html=""
for attempt in $(seq 1 "$ATTEMPTS"); do
  html="$(fetch_page "$@" 2>/dev/null || true)"
  status="$(classify "$html")"
  [[ "$status" == "open" || "$status" == "closed" ]] && break
  echo "attempt $attempt: got '$status' page" >&2
  [[ $# -eq 0 && $attempt -lt $ATTEMPTS ]] && sleep "$RETRY_DELAY"
done

previous="$(cat "$STATE_FILE" 2>/dev/null || echo "closed")"
echo "status=$status previous=$previous"

if [[ "$status" == "open" || "$status" == "unknown" ]]; then
  mkdir -p "$EVIDENCE_DIR"
  printf '%s' "$html" > "$EVIDENCE_DIR/page.html"
fi

# An unreadable page says nothing about availability: keep the last known
# status so the next real reading is compared against it.
if [[ "$status" == "unknown" ]]; then
  echo "page not recognized, keeping status '$previous' (saved to $EVIDENCE_DIR/page.html)"
  exit 0
fi

# Notify only on transitions, so the same alert is not repeated every run.
if [[ "$status" != "$previous" ]]; then
  case "$status" in
    open)
      stamp="$(TZ=America/Argentina/Buenos_Aires date '+%d/%m %H:%M')"
      quote="$(alert_text "$html")"
      notify "🚨 It looks like there are appointments for Alta en Matrícula! (${stamp} ART)
Page message: ${quote:-<no alert box found>}
Book now: $URL"
      if screenshot "$EVIDENCE_DIR/page.html" "$EVIDENCE_DIR/page.png"; then
        send_file sendPhoto photo "$EVIDENCE_DIR/page.png" "What the monitor saw at ${stamp} ART"
      fi
      send_file sendDocument document "$EVIDENCE_DIR/page.html" "Exact HTML downloaded at ${stamp} ART"
      ;;
    error)  notify "⚠️ Consulate monitor: could not read the page. Check manually: $URL" ;;
    closed) [[ "$previous" == "open" ]] && notify "Appointments closed again. Monitor still running." ;;
  esac
fi

echo "$status" > "$STATE_FILE"
