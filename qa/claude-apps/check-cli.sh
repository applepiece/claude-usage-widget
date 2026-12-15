#!/bin/bash
# Lightweight console test harness. No NSApplication, GUI, real profiles, or server.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
CHECK="$ROOT/.build/claude-apps-cli-check"
MODULE="$ROOT/Packages/UsageKit/.build/out/Products/Debug"
mkdir -p "$CHECK/Fonts"
cp Resources/Fonts/remixicon.ttf "$CHECK/Fonts/remixicon.ttf"
xcrun swiftc -target arm64-apple-macosx14.0 -swift-version 6 \
  -strict-concurrency=complete -warnings-as-errors \
  -Xfrontend -disable-sandbox \
  -module-cache-path "$ROOT/.build/clang-cache" \
  -I "$MODULE" -L "$MODULE" -lUsageKit \
  Sources/ClaudeUsage/Services/ClaudeAppIcon.swift \
  Sources/ClaudeUsage/Services/ClaudeAppSigningIdentity.swift \
  Sources/ClaudeUsage/Services/ClaudeAppPermissions.swift \
  Sources/ClaudeUsage/Services/ClaudeAppInstaller.swift \
  Sources/ClaudeUsage/Services/ClaudeAppRuntime.swift \
  Sources/ClaudeUsage/Services/ClaudeAppCLI.swift \
  qa/claude-apps/cli-main.swift -o "$CHECK/claude-apps-check"
"$CHECK/claude-apps-check" render --glyph star-fill --color FF8A00 --out "$CHECK/star.png"
file "$CHECK/star.png"
"$CHECK/claude-apps-check" render --letters PH --color 3E63DD --out "$CHECK/ph.png"
file "$CHECK/ph.png"
"$CHECK/claude-apps-check" list > "$CHECK/list.json"
python3 qa/claude-apps/check-cli.py "$CHECK"
