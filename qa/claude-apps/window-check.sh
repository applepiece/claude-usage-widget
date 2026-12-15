#!/bin/bash
# Run only outside the sandbox, after the queued build, when GUI launch is authorized.
# No browser or Claude Desktop is opened. QA exits itself; this script sends no signals.
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="$PWD/.build/xcode/Build/Products/Debug/Claude Usage.app/Contents/MacOS/ClaudeUsage"
OUTPUT="$PWD/.build/claude-apps-window-qa"
mkdir -p "$OUTPUT"
for target in settings-claude-apps settings-claude-apps-empty add-claude-app edit-claude-app add-claude-app-progress claude-app-permissions; do
  for appearance in light dark; do
    png="$OUTPUT/$target-$appearance.png"
    CLAUDE_USAGE_QA_SNAPSHOT="$png" "$APP" --qa --qa-open "$target" \
      --qa-appearance "$appearance" --qa-quit-after 8 > "$OUTPUT/$target-$appearance.log" 2>&1
    rg 'QA-READY' "$OUTPUT/$target-$appearance.log"
    test -s "$png"
    file "$png"
  done
done

# Native menus use a readiness check; the existing snapshot hook captures windows.
for appearance in light dark; do
  "$APP" --qa --qa-open menu --qa-appearance "$appearance" --qa-quit-after 8 \
    > "$OUTPUT/menu-$appearance.log" 2>&1
  rg 'QA-READY .* menu' "$OUTPUT/menu-$appearance.log"
done
