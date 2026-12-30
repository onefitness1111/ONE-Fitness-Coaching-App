#!/bin/bash
# Capture SAMPLE DATA watch screenshots from paired simulators.
set -euo pipefail
OUT="${1:-/tmp/watch-shots}"
mkdir -p "$OUT"

scenes=(
  home resume choose exercise edit-weight superset
  unilateral-first unilateral-other rest metrics pause
  finish summary sync-local sync-pending sync-synced handoff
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
    xcrun simctl launch "$udid" com.onefitness.onefitness.watchkitapp -SAMPLE_DATA -screenshot "$scene" >/dev/null
    sleep 2
    xcrun simctl io "$udid" screenshot "$OUT/${label}-${scene}-SAMPLE-DATA.png"
  done
}

echo "Available devices:"
xcrun simctl list devices available
