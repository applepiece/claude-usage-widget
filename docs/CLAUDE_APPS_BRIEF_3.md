# Brief 3 · Claude Apps: macOS permissions (3.7.1 · build 372)

[Role] Same engineer as Briefs 1–2 (`docs/CLAUDE_APPS_BRIEF.md`, `docs/CLAUDE_APPS_BRIEF_2.md`, report `RESULT-claude-apps-3.7.0.md`).

[Task] Make macOS privacy permissions (Accessibility, Screen & System Audio Recording, etc.) work for Claude Apps clones and make granting them effortless.

## Context · measured 15 Dec 2026 on mini
- Live now: clones pho and mahidol on mini, pho+mahidol on neo and air. Ad-hoc signed, `CFBundleIdentifier` unchanged (`com.anthropic.claudefordesktop`). A signed-in profile (pho) launched without any Keychain prompt.
- Problem reported by the user: Claude (pho) asks for "Let Claude click and type" (Accessibility) and "Screen & System Audio Recording". In System Settings the user cannot find or add the clone. Causes: (1) TCC keys clients by bundle identifier + designated requirement; the clone shares the main app's bundle id with a different signature, so it collides with the main Claude entry; (2) an ad-hoc signature's designated requirement is its cdhash, which changes on every rebuild, so any grant is lost at each Claude update.
- Code-signing identities on mini: `9434FD685D361234288F079BAD9B2BDD17E40027 "Apple Development: … (M6W8MTA32Y)"` is valid, team `FP62793T7J`; `23EB8CEF…` is revoked. neo has only revoked ones; air none. `codesign` with a keychain identity fails over ssh (`errSecInternalComponent`) but works from the GUI app.
- Claude's code checks `bundleId.startsWith("com.anthropic.claudefordesktop")` in places, so a suffix keeps it recognised as Claude.

## Specification (pass/fail)
P1. Info.plist transform (UsageKit pure function + tests): set `CFBundleIdentifier` = `com.anthropic.claudefordesktop.account.<slug>`. Still never touch `CFBundleExecutable` or version keys.
P2. Signing identity: preference `claudeAppsSigning` = `auto` (default) | `adhoc` | `<sha1>`. `auto` picks the first **valid** (non-revoked, unexpired) codesigning identity whose certificate OU is `FP62793T7J` (parse `security find-identity -v -p codesigning` and check the leaf with `security find-certificate -c … -p` + `SecCertificate` OU, or equivalent), else ad-hoc. If signing with the identity fails (e.g. no keychain access under ssh), fall back to ad-hoc and record it. Stamp gains `signingMode` (`identity:<sha1-prefix>` | `adhoc`) and `bundleIdentifier`.
P3. Migration: the repair cycle rebuilds a clone (when not running; otherwise on its termination) whenever its stamp `bundleIdentifier` or `signingMode` differs from what P1/P2 would produce now. This moves existing clones to the new id and identity automatically.
P4. Permissions sheet ("Permissions…" in each row's `…` menu, and shown once automatically after a clone is first created or after a rebuild that changed its signature). Content, minimal and clean like the rest of the tab:
   - Header with the app's real icon and "Let Claude (<name>) use your Mac".
   - A large draggable tile of the app (icon + name): an `NSView` drag source that provides the bundle's file URL, so the user can drag it straight into a System Settings privacy list. Caption: "Drag this into the list, or click + and choose it."
   - Rows, each with a short plain-language line and an "Open Settings" button deep-linking to the right pane: Accessibility (`x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`), Screen & System Audio Recording (`…?Privacy_ScreenCapture`), Microphone (`…?Privacy_Microphone`), Full Disk Access (`…?Privacy_AllFiles`, marked optional). Clicking also reveals the bundle in Finder (`NSWorkspace.activateFileViewerSelecting`) so it is ready to drag.
   - "Copy app path" button; footer note when the clone is ad-hoc signed: "This Mac has no signing certificate, so you will need to add it again after Claude updates."
   - After the user returns, a "Restart Claude (<name>)" button (permissions often need a relaunch) using the existing restart flow.
P5. Row status line gains a subtle "Permissions" link when the clone was rebuilt with a changed signature since the sheet was last shown.
P6. CLI: `--claude-app permissions <slug>` opens the sheet's first pane and reveals the bundle (for scripts); `list` adds `bundleIdentifier` and `signingMode`.
P7. Strings localised (English + Thai). QA route `--qa-open claude-app-permissions` with sample data, isolated as before.
P8. Version 3.7.1 / build 372; `SERVER_VERSION` "3.7.1"; update `docs/CLAUDE_APPS.md` (permissions section, signing modes, why the bundle id changed).

## Constraints
Same as before: do not launch, quit or kill apps; do not touch `/Applications/Claude.app`, `~/Applications`, `~/Library/Application Support/Claude*`, `~/.Trash`; do not run `codesign` on anything outside `.build/`; no commits; no browser; never delete files. Do not send LINE messages or any other outbound notification. Do not run agents/line-bot/scripts/push-hq.mjs. Never read, print or modify agents/line-bot/.env.

## Verification you must run
```bash
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache" swift test --package-path Packages/UsageKit --disable-sandbox 2>&1 | tail -3
python3 qa/claude-apps/typecheck.py
python3 qa/claude-apps/localizations.py
xcodegen generate --quiet && test -L Sources/ClaudeUsage/Localizable.xcstrings && echo symlink-ok
```

## Format
Append "Brief 3" to `RESULT-claude-apps-3.7.0.md`.
