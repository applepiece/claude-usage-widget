# Brief 2 · Claude Apps: ad-hoc signing, updates, and a world-class redesign (still 3.7.0 · build 371)

[Role] Same as `docs/CLAUDE_APPS_BRIEF.md`: senior macOS Swift 6 / SwiftUI + AppKit engineer and product designer in this repo. You already implemented Brief 1 (see `RESULT-claude-apps-3.7.0.md`). This brief changes it.

[Task] Two parts, in this order: (A) make installed clones survive macOS, (B) redesign the Claude Apps UI into a minimal, clean, world-class experience and connect it to the menu-bar menu.

## Context · measured on mini 15 Dec 2026 16:03–16:15 (macOS 27.2.1)

- A clone with `Assets.car` removed and `electron.icns` replaced but the Anthropic signature left broken **is moved to the Trash by `CoreServicesUIAgent` about 10 s after launch** (traced with `fs_usage`: `rename … ~/.Trash` by CoreServicesUIAgent). Same result in `~/Applications`, in `~/Library/Application Support/ClaudeUsage/apps/`, and after `xattr -cr`. The real mahidol clone made by `--claude-app convert mahidol` was trashed this way.
- A clone **re-signed ad-hoc** survives (tested 70 s, running, no Keychain prompt with an empty profile), and its running Dock icon shows the badge:
  `codesign --force --sign - --options runtime --entitlements <filtered.plist> <bundle>` on the **outer bundle only** (no `--deep`; the nested helper apps and frameworks keep Anthropic's valid signatures). `codesign -v --strict` passes.
- Filtered entitlements = the original app's entitlements (`codesign -d --entitlements :- --xml /Applications/Claude.app`) **minus** every restricted key (`com.apple.application-identifier`, `com.apple.developer.*`, `keychain-access-groups`, `com.apple.developer.team-identifier`) **plus** `com.apple.security.cs.disable-library-validation = true` (an ad-hoc main executable with hardened runtime must load Anthropic-signed frameworks). Working example: `docs/claude-apps-prototype/adhoc-entitlements.plist`.
- Because the clone is re-signed, Info.plist edits are now allowed (they were fatal before only because of the broken seal). Claude's code hard-codes the bundle id `com.anthropic.claudefordesktop` (ShipIt cache, managed-preferences domain, computer-use host), so **keep CFBundleIdentifier unchanged**.
- Claude's own updater (Squirrel/ShipIt) validates updates against the running app's designated requirement; an ad-hoc clone cannot self-update. The Claude Usage app must refresh clones from `/Applications/Claude.app`.
- The first launch of each newly signed clone may show a macOS Keychain prompt for "Claude Safe Storage" on a signed-in profile; "Always Allow" once per rebuild. Not yet measured on a signed-in profile; the main session will measure it.

## Part A · Installer changes (pass/fail)

A1. Build pipeline for install, rebuild and badge change: `cp -cR` from `/Applications/Claude.app` into a staging path → move `Assets.car` out (to `removed/` as today) → write `electron.icns` → edit `Contents/Info.plist`: set `CFBundleDisplayName` = `Claude (<name>)`, **delete `CFBundleURLTypes` and `CFBundleDocumentTypes`** (so `claude://`, `msauth…://` links and `.dxt`/skill files always go to the main app and can never land in another account) → write filtered entitlements to a temp plist → `codesign --force --sign - --options runtime --entitlements <tmp> <staging bundle>` → `codesign -v --strict` must pass or the install fails and the staging bundle goes to `removed/` → swap into place as today → `touch` + `lsregister -f`.
A2. A badge-only change on an existing clone also re-signs (icns is sealed). Refuse while running, as today; offer "Quit and apply".
A3. Updates: when `/Applications/Claude.app` CFBundleShortVersionString differs from a clone's stamp `sourceVersion`: if the clone is not running, rebuild it automatically (repair cycle); if it is running, mark it "Update ready · applies when you quit" and rebuild on its termination notification. The old clone goes to `removed/` (never deleted). Stamp gains `signedAt` and `entitlementsSHA256`.
A4. Removed-items housekeeping: the tab shows "Old copies: N · X GB" only when `removed/` holds `.app` bundles, with a button "Move to Trash…" behind a confirmation that lists them. Use `NSWorkspace.recycle` (Trash, not delete). This is the only path that sends anything to the Trash.
A5. `--claude-app` CLI: `install` and `convert` and `repair` use the new pipeline; add `--claude-app rebuild <slug>` and `--claude-app open <slug>` (same as the Open button). `list` adds `signedIn` (see B4), `signature` (`adhoc-ok` | `broken` | `missing`), `sourceVersion`, `updateReady`.
A6. Repair also fixes a clone whose `codesign -v --strict` fails (rebuild when not running).
A7. Unit tests for the entitlement filter (pure function in UsageKit: input plist dict → output dict) and the Info.plist transform (pure: drops the two keys, sets display name, never touches CFBundleIdentifier/CFBundleExecutable/version keys).

## Part B · Redesign (pass/fail)

Design direction: Apple-grade minimal and clean, like System Settings › Accounts and the Raycast / Linear settings windows: generous spacing, one accent colour, no visible file paths in the main view, one primary action per screen, details one click away. English strings with Thai translations, as today. Icons in UI chrome: Remixicon (font already bundled) for custom glyphs; standard AppKit controls are fine.

B1. Tab layout (top to bottom):
   - Header: title "Claude Apps", one-line subtitle "One Claude for each account, each with its own icon.", primary button "New App" (plus glyph) top-right.
   - Banner area (only when relevant, max one at a time, priority order): legacy launchers found ("1 old launcher found · Convert") · updates ready ("Claude 19.x ready for 2 apps · Update now", rebuilds the stopped ones) · problems (signature broken).
   - App list as a single rounded group: the main Claude first (its real original icon, label "Claude", caption "Main app"), then each clone. Row = 40 pt rendered icon · name in body weight · status line in secondary: a small dot (green running / grey stopped) + "Running" / "Not running" + " · Signed in" or " · Not signed in yet" · on the right: a compact switch with a Remixicon menu-bar glyph and tooltip "Show in menu bar" · button "Open" (or "Show" when running, which activates the app) · `…` menu: Edit…, Show in Finder, Open Sign-in Folder, Rebuild, Remove…
   - Empty state (no clones): centred 64 pt preview of a sample badged icon, "Add a Claude for another account", button "New App".
   - Footer disclosure "Advanced", collapsed by default: watchdog switch with its explanation, old copies line (A4), "Open apps folder".
B2. New/Edit sheet, 2 columns:
   - Left: preview card on a soft background showing the icon at 128 pt and, below it, a mini Dock strip (the main Claude icon at 40 pt next to this icon at 40 pt) so the difference is visible at Dock size.
   - Right: Name field (placeholder "Work, Personal, pho…", autofocus) · Badge: segmented Symbol | Letters · Symbol grid 8 columns of 34 pt cells with accent ring on the selected one · Letters field (max 2, auto uppercase) · Colour row of 8 swatches · checkbox "Show Claude in the menu bar" (default **off** for new apps, to keep the menu bar clean) · checkbox "Open when ready" (default on) · disclosure "Details" collapsed: slug and the two paths, "Existing sign-in found" note.
   - Footer: Cancel · primary default button (Return key) "Create" / "Save". While working: the primary area turns into a determinate step list with a spinner: Copying Claude → Applying icon → Signing → Registering; on success the sheet closes and the new row highlights briefly; on failure an inline error with "Copy details".
   - Edit mode can also rename: name change rebuilds the bundle at the new path and moves the old bundle to `removed/`; the sign-in folder (slug) never changes.
B3. Menu-bar menu integration (`Menu/MenuBuilder.swift`): a section "Claude Apps" listing main + each clone with its 16 pt icon and a green dot when running; clicking opens/activates it; an item "Manage Claude Apps…" opens the tab. Hidden when there are no clones.
B4. Signed-in detection: true when `<dataDir>/config.json` exists and contains a top-level key `oauth:tokenCacheV2` or `oauth:tokenCache` (read keys only, never log values). Pure helper in UsageKit with tests.
B5. Accessibility: every icon-only control has an accessibility label; the switch tooltip and label say "Show in menu bar"; keyboard: Return = primary, Esc = cancel, arrow keys move within the glyph grid.
B6. Dark and light both look right; no hard-coded greys except the badge palette.
B7. QA routes keep working and stay isolated: `--qa-open settings-claude-apps`, `settings-claude-apps-empty`, `add-claude-app`, `edit-claude-app`, `add-claude-app-progress`, `menu` (shows the Claude Apps section with sample data).

## Constraints
Same as Brief 1: do not launch, quit or kill apps; do not touch `/Applications/Claude.app`, `~/Applications`, `~/Library/Application Support/Claude*`, `~/.Trash`; no commits; no browser; never delete files. Do not send LINE messages or any other outbound notification. Do not run agents/line-bot/scripts/push-hq.mjs. Never read, print or modify agents/line-bot/.env. CURRENT_PROJECT_VERSION 371.

## Verification you must run
```bash
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache" swift test --package-path Packages/UsageKit --disable-sandbox 2>&1 | tail -3
python3 qa/claude-apps/typecheck.py   # or your strict type-check harness
python3 qa/claude-apps/localizations.py
test -L Sources/ClaudeUsage/Localizable.xcstrings && echo symlink-ok
```
The app build and live install are run by the main session outside your sandbox. Make sure `xcodegen generate` includes any new files.

## Format
Append a section "Brief 2" to `RESULT-claude-apps-3.7.0.md`: files changed, design decisions, verification output tails, open items.
