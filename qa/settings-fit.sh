#!/bin/bash
# Run outside the sandbox after building, when GUI launches are authorized.
# Runs only isolated Claude Usage QA; it exits itself. No signals or notifications.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" == --check-only && $# == 2 ]]; then
  exec python3 qa/settings-fit.py "$2"
fi
if [[ $# != 0 ]]; then
  echo 'Usage: bash qa/settings-fit.sh [--check-only SNAPSHOT_DIRECTORY]' >&2
  exit 2
fi

app_executable="${SETTINGS_FIT_APP:-$PWD/.build/xcode/Build/Products/Debug/Claude Usage.app/Contents/MacOS/ClaudeUsage}"
if [[ ! -x "$app_executable" ]]; then
  echo "Build the app first: $app_executable" >&2
  exit 1
fi
language="${SETTINGS_FIT_LANGUAGE:-en}"
case "$language" in
  en) locale=en_US ;;
  th) locale=th_TH ;;
  *) echo 'SETTINGS_FIT_LANGUAGE must be en or th.' >&2; exit 2 ;;
esac
mkdir -p "$PWD/.build/settings-fit"
output="$(mktemp -d "$PWD/.build/settings-fit/$language-XXXXXX")"
echo "Snapshots and logs: $output"
routes="$(python3 qa/settings-fit.py --routes)"
# Each launch is isolated, so both appearances can run side by side.
for appearance in light dark; do
  (
  for route in $routes; do
    stem="$output/$route-$appearance"
    if ! CLAUDE_USAGE_QA_SNAPSHOT="$stem.png" "$app_executable" \
      --qa --qa-open "$route" --qa-appearance "$appearance" --qa-quit-after 8 \
      -AppleLanguages "($language)" -AppleLocale "$locale" > "$stem.log" 2>&1; then
      echo "$appearance/$route: QA executable failed; see $stem.log" >&2
    fi
  done
  ) &
done
wait
exec python3 qa/settings-fit.py "$output"
