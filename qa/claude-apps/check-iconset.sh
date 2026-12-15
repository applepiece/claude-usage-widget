#!/bin/bash
# Requires check-cli.sh first. Only converts sample artwork in temporary folders.
set -euo pipefail
cd "$(dirname "$0")/../.."
CHECK="$PWD/.build/claude-apps-cli-check"
"$CHECK/claude-apps-check" check-iconset "$CHECK/star.icns"
file "$CHECK/star.icns"
