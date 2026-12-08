#!/bin/bash
# Run outside the Codex sandbox after building the app through the build queue.
set -euo pipefail
app=${1:?Pass the full path to Claude Usage.app/Contents/MacOS/ClaudeUsage}
if [[ ! -x "$app" ]]; then
    echo "App executable not found: $app" >&2
    exit 1
fi
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$repo/.build/qa/accounts-3.5.0"
mkdir -p "$out"
for appearance in light dark; do
    for view in settings-accounts add-account-claude add-credit account-shortname; do
        rm -f "$out/$view-$appearance.png"
        CLAUDE_USAGE_QA_SNAPSHOT="$out/$view-$appearance.png" \
            "$app" --qa --qa-open "$view" --qa-appearance "$appearance" --qa-quit-after 5 \
            | tee "$out/$view-$appearance.log"
        test -s "$out/$view-$appearance.png"
    done
done
echo "Snapshots written to $out. Review layout, keyboard navigation, the short-name popover, and the Claude token validation error."
