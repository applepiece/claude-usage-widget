# Brief 4 · Settings that fit: no scrolling, measured sizes (3.7.2 · build 373)

[Role] Senior macOS SwiftUI designer-engineer in this repo (same as Briefs 1–3). Apple-grade, minimal, clean.

[Task] Re-lay-out every Settings tab and every sheet so each fits its window without scrolling, with one consistent window width.

## Context · measured 15 Dec 2026 from QA snapshots (content size in points)
| screen | now | problem |
|---|---|---|
| settings-general | 480 × 231 | width differs from Claude Apps (640) so the window jumps |
| settings-menubar | 480 × 286 | same |
| settings-layout | 480 × 660 | too tall |
| settings-accounts | 480 × 922 | far too tall |
| settings-claude-apps | 640 × 597 | slightly too tall |
| settings-claude-apps-empty | 640 × 496 | ok |
| add-claude-app / edit-claude-app sheet | 680 × 527 | wider than its 640 parent window |
| claude-app-permissions sheet | 560 × 737 | a sheet cannot exceed its parent; in the real app only the first row shows and the rest is cut off (user screenshot). Brief 3's `ScrollView` + `.frame(minHeight: 560, maxHeight: 620)` is a stopgap: remove it |
| add-account-claude | 460 × 229 | ok |
| add-credit | 460 × 355 | ok |
| settings-about | 480 × 226 | width |
Smallest fleet screen: MacBook Air 13" (1470 × 956 pt, about 860 pt usable). Width is set in `Settings/SettingsWindowController.swift:80` (`tab == .claudeApps ? 640 : 480`).

## Specification (pass/fail · measured by the main session with `CLAUDE_USAGE_QA_SNAPSHOT` at 2×)
S1. Every tab content is exactly **640 pt wide** and **≤ 560 pt tall** with the QA sample data. Height may differ per tab (Apple-style), width may not.
S2. No `ScrollView` anywhere in Settings except a list region that only scrolls when the user has more items than the sample data (accounts beyond 8, Claude Apps beyond 5). With sample data nothing scrolls.
S3. Every sheet is **≤ 600 pt wide and ≤ 480 pt tall**, so it always fits inside the 640-wide window.
S4. Permissions sheet (target about 520 × 420): no ScrollView. Header row = the draggable app tile itself (64 pt icon in a rounded tile that is the `NSView` drag source) + title "Let Claude (<name>) use your Mac" + caption "Drag the icon into the list, or click + and choose it." Then the four rows (Accessibility, Screen & System Audio Recording, Microphone, Full Disk Access · optional) each a single 44 pt row: title, one-line secondary caption, compact "Open Settings". Then the ad-hoc note (only when relevant), then footer: Copy App Path · Restart Claude (<name>) (only after Open Settings was used) · Done (default).
S5. New/Edit Claude App sheet (≤ 600 × 480): preview column 180 pt wide (96 pt icon + the Dock strip below at 32 pt); form column: Name, Badge segmented, glyph grid 8 columns of 30 pt cells (24 glyphs = 3 rows), letters field, 8 colour swatches 22 pt, two checkboxes, Details disclosure collapsed; footer Cancel · Create.
S6. Claude Apps tab (≤ 560 tall with 3 apps + 1 legacy + banner): row height 52 pt, 36 pt icons, name and a single status line, controls right-aligned; header title + subtitle on the left, "New App" on the right on the same baseline.
S7. Accounts tab (≤ 560 tall with sample data): compact rows (one line each: tag, name, status, actions), credit providers in their own section collapsed into one summary row that expands inline; any explanatory paragraphs become a single caption or a help (?) popover.
S8. Layout tab (≤ 560): two-column arrangement where it saves height; the preview stays visible.
S9. General, Menu Bar, About: widen to 640 using a `Form` with `.formStyle(.grouped)` or the existing style, centred, no stretched controls.
S10. Light and dark both correct. All existing QA routes still work. Strings unchanged unless shortened (then update Thai too).
S11. Version 3.7.2 / build 373, `SERVER_VERSION` "3.7.2".

## Constraints
Do not launch, quit or kill apps; do not touch `/Applications/Claude.app`, `~/Applications`, `~/Library/Application Support/Claude*`, `~/.Trash`; no codesign outside `.build/`; no commits; no browser; never delete files. Do not send LINE messages or any other outbound notification. Do not run agents/line-bot/scripts/push-hq.mjs. Never read, print or modify agents/line-bot/.env.

## Verification you must run
```bash
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache" swift test --package-path Packages/UsageKit --disable-sandbox 2>&1 | tail -3
python3 qa/claude-apps/typecheck.py
python3 qa/claude-apps/localizations.py
xcodegen generate --quiet && test -L Sources/ClaudeUsage/Localizable.xcstrings && echo symlink-ok
grep -rn "ScrollView" Sources/ClaudeUsage/Settings
```
For the last line, report each remaining ScrollView and why it is allowed under S2. Also add `qa/settings-fit.sh` that renders every route above in light and dark with `CLAUDE_USAGE_QA_SNAPSHOT` and prints `route width height PASS|FAIL` against S1/S3 (the main session runs it).

## Format
Append "Brief 4" to `RESULT-claude-apps-3.7.0.md`.
