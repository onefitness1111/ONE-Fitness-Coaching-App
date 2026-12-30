#!/bin/bash
# Capture watch screenshots from paired simulators.
# Usage: capture_screenshots.sh [out-dir] [SAMPLE_DATA|TEST_ACCOUNT_DATA]
set -euo pipefail
OUT="${1:-/tmp/watch-shots}"
MODE="${2:-TEST_ACCOUNT_DATA}"
mkdir -p "$OUT"

if [[ "$MODE" == "TEST_ACCOUNT_DATA" ]]; then
  FLAG="-TEST_ACCOUNT_DATA"
  LABEL_SUFFIX="TEST-ACCOUNT-DATA"
else
  FLAG="-SAMPLE_DATA"
  LABEL_SUFFIX="SAMPLE-DATA"
fi

scenes=(
  home resume choose exercise edit-weight superset
  unilateral-first unilateral-other rest metrics pause
  finish summary sync-local sync-pending sync-synced handoff
  boxing help
  tip-home tip-swipe tip-crown tip-hold tip-log tip-rest
  tip-superset tip-metrics tip-offline tip-synced
)

boot_named() {
  local name="$1"
  local udid
  udid=$(xcrun simctl list devices available | awk -v n="$name" -F '[()]' '$0 ~ n {print $2; exit}')
  if [[ -z "${udid}" ]]; then
    echo "No simulator named $name" >&2
    xcrun simctl list devices available
    return 1
  fi
  xcrun simctl boot "$udid" >/dev/null 2>&1 || true
  echo "$udid"
}

capture_watch() {
  local label="$1"
  local name="$2"
  local app="$3"
  local udid
  udid=$(boot_named "$name")
  xcrun simctl install "$udid" "$app"
  for scene in "${scenes[@]}"; do
    xcrun simctl terminate "$udid" com.onefitness.onefitness.watchkitapp >/dev/null 2>&1 || true
    xcrun simctl launch "$udid" com.onefitness.onefitness.watchkitapp "$FLAG" -screenshot "$scene" >/dev/null
    sleep 2
    xcrun simctl io "$udid" screenshot "$OUT/${label}-${scene}-${LABEL_SUFFIX}.png"
  done
}

echo "Available devices:"
xcrun simctl list devices available
echo "Call capture_watch <size-label> <simulator-name> <built-app-path>"
