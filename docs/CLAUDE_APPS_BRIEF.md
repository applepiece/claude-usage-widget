# Brief · Claude Apps (3.7.0 · build 370)

[Role] You are a senior macOS Swift 6 / SwiftUI + AppKit engineer working in this repo (Claude Usage, a menu-bar app; XcodeGen `project.yml`, app target `Sources/ClaudeUsage`, testable logic in `Packages/UsageKit`). Strict concurrency and warnings-as-errors are on. Match the existing code style.

[Task] Add one feature: a **Claude Apps** settings tab that installs extra copies of the Claude desktop app, one per account, each with its own Dock icon (the Claude icon with a round badge in the bottom-right corner holding a Remixicon glyph or 1–2 letters), and a per-app switch that hides or shows Claude's own menu-bar (tray) icon.

## Context (measured on this Mac, 15 Dec 2026, macOS 27.2.1, Claude 19.9903.1)

- Today each extra account is an AppleScript applet at `~/Applications/Claude (<name>).app` running `open -n -a /Applications/Claude.app --args '--user-data-dir=<dir>'` (made by `agents/infra/fleet/claude-profiles/install.sh`). The running process is `/Applications/Claude.app`, so every instance shows the same Dock icon. That is the problem.
- `/Applications/Claude.app` is signed by Anthropic (team Q6L2SF6YDW) with restricted entitlements (`com.apple.application-identifier`, associated-domains), so it **cannot be re-signed**. Experiments:
  - `cp -cR` (APFS clone) costs no disk space (741 MB app, free space unchanged).
  - Editing the clone's `Contents/Info.plist` ⇒ launch fails: `RBSRequestErrorDomain Code=5 … NSPOSIXErrorDomain Code=163`. **Never touch Info.plist, Contents/MacOS, Contents/Frameworks, `_CodeSignature`.**
  - Deleting `Contents/Resources/Assets.car` and replacing `Contents/Resources/electron.icns` ⇒ the clone launches, no Keychain prompt, cookies get written, and `NSRunningApplication.icon` of the running clone shows the new icon. (Info.plist has `CFBundleIconName = Claude` but with Assets.car gone the system falls back to `CFBundleIconFile = electron.icns`.) This needs only `iconutil`, which every Mac has; air has no Xcode, so **no actool at runtime**.
  - macOS 26+ puts a non-full-bleed icon inside a grey squircle. The icon must be a **full-bleed opaque 1024×1024 square**; the system masks it. A badge drawn at rect x 544, y 120, 360×360 (AppKit bottom-left origin) stays inside the mask.
  - IconServices caches by path: after changing the icon run `touch <bundle>` and `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f <bundle>`.
  - Modifying and renaming a clone after it has been launched works (no App Management block) when the clone is not running.
  - Claude ignores `CLAUDE_USER_DATA_DIR` in signed builds; only the `--user-data-dir=<dir>` switch works. A clone clicked from the Dock or Finder gets no arguments and would open the default profile `~/Library/Application Support/Claude`.
  - Menu bar icon = `preferences.menuBarEnabled` (bool, missing = true) in `<userDataDir>/claude_desktop_config.json`. A value written while Claude runs is kept when Claude quits (it does not overwrite it). Whether it applies live is unknown ⇒ offer restart.
- A working prototype of the icon renderer is in `docs/claude-apps-prototype/` (badge.swift / full.swift). Use it as reference only.
- Remixicon 4.9.1 (Apache-2.0) is at `/Users/heng/opt/pulse/node_modules/remixicon/fonts/remixicon.ttf` and `remixicon.css` (code points). Copy the ttf to `Resources/Fonts/remixicon.ttf` and the Apache-2.0 notice to `Resources/Fonts/REMIXICON-LICENSE.txt`. Register it like `Widget/PixelFont.swift` does. Fleet rule: icons are Remixicon only, no SF Symbols for the badge glyphs.
- `Sources/ClaudeUsage/Localizable.xcstrings` is a **symlink** to `../../Resources/Localizable.xcstrings`. Edit the target, never replace the symlink with a copy.
- Settings tabs: `SettingsTab` enum in `Settings/SettingsWindowController.swift`, views in `Settings/SettingsViews.swift`, sheets in `Settings/AccountManagementSheets.swift`. QA flags in `Debug/QAOptions.swift` (`--qa`, `--qa-open <target>`, `CLAUDE_USAGE_QA_SNAPSHOT=<png>` draws the window to a file).
- The app is not sandboxed (hardened runtime, apple-events entitlement only).

## Specification (pass/fail)

Data
1. `Packages/UsageKit/Sources/UsageKit/ClaudeApps.swift` (pure, tested): `ClaudeAppProfile { id: String (slug), name: String, badge: Badge, colorHex: String }`, `Badge = .glyph(String remixName) | .letters(String)`. Slug rule `^[a-z0-9][a-z0-9-]{0,23}$`, `main` reserved. Paths: bundle `~/Applications/Claude (<name>).app`, data dir `~/Library/Application Support/Claude-<slug>`. Store `~/Library/Application Support/ClaudeUsage/claude-apps.json` (atomic write). Letters: 1–2 characters after trimming, uppercase.
2. Config helper: read `menuBarEnabled` (missing file or key ⇒ true); write it preserving every other key; once-a-day backup `claude_desktop_config.json.bak-YYYYMMDD`; if the file exists but fails to parse or reads 0 bytes, **do not write**, return an error.
3. argv helper: parse a `KERN_PROCARGS2` buffer and return the `--user-data-dir=` value or nil (unit-tested with a fixture buffer).
4. Crop helper: given an RGBA bitmap, return the bounding box of pixels with alpha > 250 (the squircle without its soft shadow).

Icon renderer (app target, `Services/ClaudeAppIcon.swift`)
5. Source = the largest rep of `/Applications/Claude.app/Contents/Resources/electron.icns` (the clone's own copy is replaced, so always read the original). Fill a 1024 canvas with the colour sampled at (box.minX + 4% width, box.midY); draw the crop box scaled to fill 1024×1024; white ring 16 pt then a filled circle of the chosen colour at x 544, y 120, 360×360; glyph from the Remixicon font at ~190 pt or letters in SF Pro Rounded Bold, white, optically centred. Output `.icns` via a temp `.iconset` (16…512 @1x/@2x) and `/usr/bin/iconutil`.
6. Curated glyphs (exactly 24, `-fill` variants, names as in remixicon.css): star, heart, flashlight, leaf, fire, moon, sun, briefcase, home, flask, graduation-cap, code-s-slash, rocket, shield, user, building, music, camera, gamepad, cup, flag, key, plant, earth. Colours (exactly 8): #FF8A00 #E5484D #D6409F #8E4EC6 #3E63DD #0090FF #12A594 #46A758.

Installer (app target, `Services/ClaudeAppInstaller.swift`)
7. Install/rebuild: require `/Applications/Claude.app` with `CFBundleIdentifier == com.anthropic.claudefordesktop`. `cp -cR` it to `~/Applications/.Claude (<name>).app.tmp-<uuid>`; delete `Contents/Resources/Assets.car`; write the rendered `electron.icns`; nothing else in the bundle changes. If the target path holds something: refuse when it is running; otherwise move it (never delete) to `~/Library/Application Support/ClaudeUsage/removed/<name>-<yyyyMMdd-HHmmss>.app`. Then rename the tmp into place, `touch`, `lsregister -f`. Create the data dir if missing (keep it if present: an existing sign-in is reused). Write a stamp `claude-apps/<slug>.json` with `{sourceVersion, icnsSHA256}`.
8. Change badge on an existing clone: re-render and replace only `electron.icns` (delete Assets.car if back), touch, lsregister. If the clone runs, label "New icon shows after the next launch".
9. Repair: at launch, every 10 minutes, and on `NSWorkspace.didTerminateApplicationNotification` of a managed clone: if the clone is not running and (Assets.car exists or icns hash ≠ stamp) ⇒ re-apply the icon (Claude's own updater replaces the bundle). Log one line per repair.
10. Legacy migration: an existing `~/Applications/Claude (<x>).app` whose `Contents/MacOS/applet` exists is a legacy launcher. Read its data dir from `osadecompile Contents/Resources/Scripts/main.scpt` (`--user-data-dir=…`). Show it in the list as "Launcher (old)" with a **Convert** button that installs a clone for that name and data dir (slug from the dir suffix after `Claude-`) and moves the applet to `removed/`.
11. Remove: confirmation alert saying exactly that the app moves to `removed/` and that the sign-in folder `<dir>` stays. Refuse while running. Never delete the data dir.

Launching and watchdog
12. **Open** = `NSWorkspace.openApplication(at: clone, configuration)` with `createsNewApplicationInstance = true`, `arguments = ["--user-data-dir=<dir>"]`.
13. Watchdog (default on, toggle in the tab footer): on `didLaunchApplicationNotification` whose `bundleURL` is a managed clone, read its argv (sysctl `KERN_PROCARGS2`). If there is no `--user-data-dir=`, `forceTerminate()` it, wait until it is gone (≤ 3 s; it may already exit by itself because of Claude's single-instance lock — relaunch anyway), then Open as in 12. At most once per 10 s per profile.

Menu bar switch
14. Rows: "Claude (main)" = `/Applications/Claude.app` with data dir `~/Library/Application Support/Claude` (switch only, no badge, no remove), then each profile. Switch "Menu bar icon" writes per item 2. If that instance is running, show "Restart to apply" + **Restart** button: `terminate()`, wait ≤ 15 s for exit, relaunch (main: `open -a /Applications/Claude.app`; profile: item 12). Running detection: main = a process at `/Applications/Claude.app` whose argv has no `--user-data-dir`; profile = argv `--user-data-dir` equals its dir (match any bundle, so legacy launchers count).

UI (`Settings/ClaudeAppsSettings.swift`, `Settings/ClaudeAppSheet.swift`)
15. New `SettingsTab.claudeApps` titled "Claude Apps", placed after Accounts. List rows like an app-icon list: 32 pt rendered icon · name · status line (running / not running · version · data dir in secondary text) · Menu bar switch · Open · ⋯ menu (Change Icon…, Show in Finder, Remove…). One primary action at the bottom: **Add Claude App…**.
16. Sheet (add and edit): Name field with live slug and the path it will create; a 128 pt live preview of the real rendered icon; segmented "Symbol | Letters"; a 6-column glyph grid (selected cell has an accent ring); a letters field (max 2); 8 colour swatches; primary button "Create App" / "Save Icon". Validation messages inline. Shows "Existing sign-in found" when the data dir already exists.
17. Every user-visible string goes through `String(localized:)` and gets an entry in `Resources/Localizable.xcstrings` with a Thai translation.
18. QA: `--qa-open settings-claude-apps` and `--qa-open add-claude-app` render with sample profiles and **must not read or write `~/Applications` or any real data dir** in `--qa` mode.

CLI (for fleet scripts and verification; process exits after the command, no UI, no server)
19. `ClaudeUsage --claude-app list` (JSON: profiles + legacy launchers + menuBarEnabled + running) · `--claude-app install <slug> --name <Name> (--glyph <remix-name> | --letters <XY>) --color <hex>` · `--claude-app convert <legacy-name>` · `--claude-app repair` · `--claude-app menubar <slug|main> on|off` · `--claude-app render --glyph star-fill --color FF8A00 --out <png>` (1024 PNG, no install). Non-zero exit and one-line error on failure.

Version
20. `Config/Shared.xcconfig` MARKETING_VERSION 3.7.0, CURRENT_PROJECT_VERSION 370; `server.py` SERVER_VERSION "3.7.0". Add `docs/CLAUDE_APPS.md` (how it works, the measured constraints above, the CLI). Add a line to README.

## Constraints
- Do not modify `/Applications/Claude.app` in any way, ever. Do not run Claude, do not launch, quit or kill any app, do not touch `~/Applications` or `~/Library/Application Support/Claude*` while you work: only code and tests. The main session does the live install test.
- Never delete files: move to a `removed/` folder. No SF Symbols for badge glyphs.
- Do not open a browser. Do not send LINE messages or any other outbound notification. Do not run agents/line-bot/scripts/push-hq.mjs. Never read, print or modify agents/line-bot/.env.
- Do not commit. Do not edit `server.py` beyond the version string.
- Heavy builds on this Mac go through the queue: prefix with `heavy --name usage-widget-claude-apps --` (the shim may already do it).

## Verification you must run yourself
```bash
cd Packages/UsageKit && swift test 2>&1 | tail -5
cd ../.. && xcodegen generate --quiet && heavy --name usage-widget-claude-apps -- xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -3
APP=".build/xcode/Build/Products/Debug/Claude Usage.app/Contents/MacOS/ClaudeUsage"
"$APP" --claude-app render --glyph star-fill --color FF8A00 --out /tmp/claude-app-star.png && file /tmp/claude-app-star.png
"$APP" --claude-app render --letters PH --color 3E63DD --out /tmp/claude-app-ph.png && file /tmp/claude-app-ph.png
"$APP" --claude-app list
test -L Sources/ClaudeUsage/Localizable.xcstrings && echo symlink-ok
```
All must pass (tests green, BUILD SUCCEEDED, two 1024×1024 PNGs, `list` prints JSON, symlink-ok). If `/tmp` is not writable in your sandbox, write the PNGs under `.build/`.

## Format
Write `RESULT-claude-apps-3.7.0.md`: files changed, design notes, the exact output tails of every verification command, anything you could not do and why.
