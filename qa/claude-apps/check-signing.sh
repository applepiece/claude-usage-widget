#!/bin/bash
# Console-only certificate fixtures; no real keychains, apps, codesign, or deletion.
set -euo pipefail
cd "$(dirname "$0")/../.."
BINARY="${1:-$PWD/.build/claude-apps-cli-check/claude-apps-check}"
FIXTURE="$(mktemp -d "$PWD/.build/claude-apps-signing.XXXXXX")"
for name in wrong-team first second; do
  team=FP62793T7J
  if [[ "$name" == wrong-team ]]; then team=OTHERTEAM1; fi
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
    -subj "/CN=Claude Apps QA (FP62793T7J)/OU=$team" \
    -keyout "$FIXTURE/$name.key" -out "$FIXTURE/$name.pem" \
    > "$FIXTURE/$name.log" 2>&1
  /usr/bin/openssl x509 -in "$FIXTURE/$name.pem" -outform DER -out "$FIXTURE/$name.der"
done
"$BINARY" check-signing "$FIXTURE"
