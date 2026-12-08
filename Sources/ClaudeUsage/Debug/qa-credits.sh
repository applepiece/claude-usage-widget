#!/bin/bash
# Run outside the sandbox, after regenerating and building the XcodeGen app.
set -euo pipefail
qa_app=${1:-.build/xcode/Build/Products/Debug/Claude Usage.app/Contents/MacOS/ClaudeUsage}
qa_output=${2:-.build/qa-credits}
mkdir -p "$qa_output"

for appearance in light dark; do
    for kind in credits-card credits-update; do
        log="$qa_output/$kind-$appearance.log"
        "$qa_app" --qa --qa-open "$kind" --qa-appearance "$appearance" --qa-quit-after 6 > "$log" 2>&1 &
        app_pid=$!
        ready=false
        for ((attempt=0; attempt<50; attempt++)); do
            if grep -q "^QA-READY $app_pid $kind" "$log"; then
                ready=true
                break
            fi
            sleep 0.1
        done
        if [ "$ready" = true ]; then
            /usr/sbin/screencapture -x "$qa_output/$kind-$appearance.png"
        fi
        wait "$app_pid"
        cat "$log"
        if [ "$ready" != true ]; then
            printf 'Missing QA-READY: %s %s\n' "$kind" "$appearance" >&2
            exit 1
        fi
    done
done
