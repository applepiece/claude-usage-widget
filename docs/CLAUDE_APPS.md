# Claude Apps · 3.8.0 (383)

Settings → **Claude Apps**, after Accounts, manages independent copies of Claude
Desktop. Add an app, choose a name/profile ID, a Remixicon symbol or one or two
uppercase characters, and one of eight colours. The preview uses the same icon
renderer as installation. Each clone has a distinct Dock icon and sign-in folder.
An existing sign-in folder is reused. Changing an icon does not rename a profile.

The main Claude appears first with its original icon in the native grouped **Apps** section. Rows show only attention or running status: **Running**, **Update ready**, **Needs permissions**, or **Old launcher**. The **Menu bar** column labels each switch; **Open** becomes **Show** while running. The **…** menu contains secondary actions. Select a stopped clone and use **− Remove**, or use **+ New App…** below the list. The main app cannot be removed. Legacy conversion happens in its row; there is no banner or repeated page title.

**New App…** opens a two-column editor with a live 96 pt icon, a Dock-size comparison, an eight-column symbol grid, letters and
colour controls. Arrow keys navigate the symbol grid; Return saves and Escape
cancels. Names can change; the slug and sign-in folder remain fixed. New apps
start with their Claude menu-bar icon off and **Open when ready** on. Details and
Advanced are collapsed by default; file paths stay in Details and confirmations.

The editor reports Copying Claude → Applying icon → Signing → Registering, with
inline errors and Copy details. Editing a running app offers **Quit and apply**;
rebuild and removal refuse while it runs. Switch changes expose **Restart to apply** in the row’s **…** menu;
restart waits up to 15 seconds for graceful exit and applies pending repairs or
updates before reopening. Timeouts never force-quit a normal restart.

Claude Usage’s menu has a **Claude Apps** section whenever clones exist: main and
clones have their own icons and a green running dot. Click to open/activate, or
choose **Manage Claude Apps…** to reach the tab. The per-row switch controls
Claude’s own tray icon, not visibility in this section.

Old AppleScript launchers appear as **Old launcher**. **Convert** decompiles the
launcher to recover its `--user-data-dir`, derives the slug after `Claude-`, and
preserves that exact directory. Nonstandard directories are reported without
conversion. Running profiles cannot be converted, replaced, or removed.
Removal confirms the archive location and explicitly says the sign-in folder stays.

## macOS permissions

Choose **Permissions…** in a clone’s actions menu. The sheet opens automatically
once after creation and after a rebuild changes its code signature. A subtle
**Permissions** link remains in the row until the sheet has actually appeared.
The last displayed signature revision is saved per profile; ordinary refreshes
and app restarts do not repeatedly show it. Multiple pending sheets appear one
at a time, after any editor has closed. Background repairs bring up the Claude
Apps tab when a permissions sheet is due.

The sheet shows the installed app’s actual icon and a large draggable app tile.
Drag it into a System Settings privacy list, or click **+** and select the bundle.
**Copy app path** copies its full path. Each **Open Settings** button reveals the
bundle in Finder and opens the matching pane:

- Accessibility: let Claude click and type.
- Screen & System Audio Recording: let Claude see the screen and hear system audio.
- Microphone: let Claude hear speech.
- Full Disk Access: optional access to protected files.

After returning from Settings, **Restart Claude (<name>)** uses the existing
15-second graceful restart flow, including pending repair before reopening.
The app never grants permissions itself or edits the TCC database. Ad-hoc clones
show the note that they must be added again after Claude updates.

### Bundle identifiers and signing

Each clone now uses `com.anthropic.claudefordesktop.account.<slug>`. The official
app keeps `com.anthropic.claudefordesktop`. Sharing its identifier with a differently
signed clone caused macOS privacy entries to collide. The account suffix gives
each clone a distinct entry while retaining the prefix Claude checks internally.
Executable names and version keys remain untouched. URL and document handlers
are still removed so authentication links and documents go to the main app.

The `claudeAppsSigning` preference in `com.heng.claude-usage-widget` supports:

- `auto` (default): choose the first valid code-signing identity whose leaf
  certificate OU is `FP62793T7J`, or use ad-hoc if none is available.
- `adhoc`: always use ad-hoc signing, without querying keychains.
- A full 40-character SHA-1: choose that valid identity explicitly; the auto team
  restriction does not apply to an explicit choice.

For example, `defaults write com.heng.claude-usage-widget claudeAppsSigning -string auto`
sets automatic selection. Selection reads `security find-identity -v -p codesigning`
(valid identities only), then `security find-certificate -a -c <name> -p` for auto
selection. It matches the exact SHA-1 leaf fingerprint before checking its subject
OU with Security.framework, so duplicate certificate names cannot select another
team’s certificate. Names and the parenthesized strings in them are never used as
team evidence. Missing/unavailable explicit identities fall back to ad-hoc with a
recorded reason; malformed preferences produce an error.

Certificate signing provides a stable designated requirement across rebuilds.
Ad-hoc signing ties the requirement to the code hash, which changes on updates.
If identity signing or verification fails (including inaccessible keychain keys
under SSH), installation retries ad-hoc signing and verifies it before publishing.
The stamp records the actual `signingMode` (`identity:<12 uppercase SHA-1 digits>`
or `adhoc`) and any `signingFallback` reason, also logged locally. The next repair
cycle retries the preferred identity if it remains available; it does not treat
an ad-hoc fallback as a successful identity migration.

Existing stamps are decoded compatibly. Repair rebuilds stopped clones when the
recorded bundle identifier or signing mode differs from the current selection,
including identity addition/removal/rotation and preference changes. Running
clones wait until termination. No profile or sign-in data is migrated or deleted.

## Files and installation

- Original: `/Applications/Claude.app`, required to identify as
  `com.anthropic.claudefordesktop`. It is only read; it is never changed or signed.
- Clone: `~/Applications/Claude (<name>).app`.
- Profile data: `~/Library/Application Support/Claude-<slug>`.
- Main data: `~/Library/Application Support/Claude`.
- Profile store: `~/Library/Application Support/ClaudeUsage/claude-apps.json`.
- Stamp: `~/Library/Application Support/ClaudeUsage/claude-apps/<slug>.json`, with
  `sourceVersion`, `icnsSHA256`, `signedAt`, `entitlementsSHA256`,
  `bundleIdentifier`, `signingMode`, `signatureHash` (CDHash), and optional `signingFallback`.
- Archived apps and resources: `~/Library/Application Support/ClaudeUsage/removed/`.

Slugs have 1–24 lowercase ASCII letters, numbers, or hyphens, begin with a letter
or number, and cannot be `main`. Names cannot contain path separators, colons, or
control characters. Duplicate slugs and case-insensitive names are refused.
Profiles are JSON-encoded atomically; badge examples are `{"glyph":{"_0":"star-fill"}}`
and `{"letters":{"_0":"PH"}}`. Profile records contain `id`, `name`, `badge`, and
`colorHex` (including the `#`). A shared nonblocking file lock serializes the UI,
repair, and CLI mutations. Symlink destinations are refused.

Installation, badge changes, renames, conversion, and repair all use one pipeline:

1. `/bin/cp -cR` stages a fresh APFS clone in `~/Applications/.Claude (<name>).app.tmp-<uuid>`.
2. Archive `Assets.car` and the original `electron.icns`, then write the badge icon.
3. Set `CFBundleDisplayName` to `Claude (<name>)` and remove `CFBundleURLTypes` and
   `CFBundleDocumentTypes`. Set the account-specific bundle identifier; preserve
   the executable and versions.
   Authentication URLs and document handlers stay with the official main app.
4. Read the original entitlements with `codesign -d --entitlements :- --xml`.
   Remove `com.apple.application-identifier`, all `com.apple.developer.*` keys,
   and `keychain-access-groups`; set `com.apple.security.cs.disable-library-validation`
   to true. Write a temporary plist and record its SHA-256 hash.
5. Resolve the signing preference, then sign **only the outer clone** with
   `codesign --force --sign <sha1-or-minus> --options runtime
   --entitlements <plist> <stage>`, then require `codesign -v --strict` to pass.
   There is no `--deep`; nested helpers/frameworks keep Anthropic’s signatures.
6. Recheck that both old and new paths are stopped, archive the old bundle,
   publish the stage and atomically save metadata, then `touch` and `lsregister -f`.

Failure of both the selected signing mode and its ad-hoc fallback archives the
stage without publishing it. Replacement failures
restore the old bundle/stamp where possible. Renames move the old path to
`removed/`, retaining the same sign-in directory. Incomplete stages and replaced
resources are retained; nothing is recursively deleted.

At startup, every ten minutes, and after a managed clone terminates, repair
rebuilds stopped clones if the source version changed, signature verification
fails, an old stamp needs migration, the expected signing mode or identifier
changed, a bundle is missing, `Assets.car` returned,
or the icon hash differs. Running clones show **Update ready · applies when you
quit**. **Update now** processes stopped clones. Claude Usage refreshes clones
from the main app because re-signed clones cannot use Claude’s own Squirrel updater.

Advanced shows **Old copies: N · X GB** only for archived `.app` directories.
The size is the logical file size (APFS shared blocks mean actual space recovered
may differ). **Move to Trash…** lists the exact copies in a confirmation before
calling `NSWorkspace.recycle`. This is the sole Trash path; resources and sign-in
folders are excluded. Remove itself always archives to `removed/`.

`preferences.menuBarEnabled` in `claude_desktop_config.json` defaults to true when
the file or key is absent. Updates preserve unknown JSON keys, write atomically,
and preserve the original bytes once per local calendar day in
`claude_desktop_config.json.bak-YYYYMMDD`. Empty, malformed, non-object configs or
invalid `preferences` objects are refused without writing anything. Sign-in folders
are never removed. Configuration changes can be made while Claude is running.

## Launching from the Dock or Finder

Open activates an already-running instance; otherwise it uses `NSWorkspace.openApplication` with `createsNewApplicationInstance = true`
and `arguments = ["--user-data-dir=<directory>"]`. Running detection compares each
application's actual `KERN_PROCARGS2` arguments with the directory, including
instances started by legacy launchers. The main row matches the original bundle
with no user-data-dir switch.

The footer watchdog is on by default and persists as `claudeAppsWatchdog` in
Claude Usage preferences. It observes launch notifications for exact managed
bundle paths. If the switch is missing, it force-terminates that newly launched
instance, waits up to three seconds for exit, then reopens it with the proper
arguments. It relaunches even when Claude's single-instance lock already caused
an early exit. It redirects at most once per ten seconds per profile. Unreadable
argv for a still-running process is reported without terminating it.

**Claude Usage must remain running for this protection.** The watchdog reacts
after launch; it cannot guarantee that the initial process never briefly opens
the default profile. Turning it off makes Dock/Finder launches use Claude's normal
default-profile behavior. Open in Settings always supplies the correct arguments.

## Measured platform constraints

The brief records these observations on 15 December 2026, macOS 27.2.1,
Claude 19.9903.1; they are not newly established by this implementation:

- AppleScript applets run the original executable, so all instances share its
  Dock icon. Separate app clones solve the executable-path distinction.
- Clones with modified resources and a broken Anthropic signature were moved to
  Trash by CoreServicesUIAgent about ten seconds after launch, even after moving
  the bundle or clearing extended attributes. Brief 2 supersedes the earlier
  resource-only approach.
- Filtering restricted entitlements and ad-hoc signing the outer bundle survived
  a 70-second empty-profile test and passed strict verification. The badge appeared
  on the running Dock icon. Info.plist changes are supported once the seal is fixed.
- Brief 3 records Claude prefix checks for `com.anthropic.claudefordesktop`.
  Account suffixes replace Brief 2’s shared identifier to avoid privacy collisions.
- Brief 3 reports a signed-in pho clone launching without a Keychain prompt.
  Keychain behavior after certificate migration still needs live verification.
- Identity signing works from the GUI app on mini but can fail over SSH with
  `errSecInternalComponent`; automatic ad-hoc fallback handles that case.
- APFS `cp -cR` of the measured 741 MB app initially used no extra free disk space.
  Later updates and modified blocks can consume space.
- On macOS 26+, transparent margins produce a grey squircle. The renderer selects
  the largest original ICNS representation, crops to alpha > 250, samples the
  background 4% inside its left edge at mid-height, and fills an opaque 1024 square.
  It adds a 16 pt white ring around a 360 pt badge at AppKit `(544, 120)`. The system
  supplies the final mask. CoreText glyph ink bounds provide optical centering.
- A temporary iconset contains standard 16–512 point @1x/@2x PNG representations;
  `/usr/bin/iconutil` creates ICNS. No runtime Xcode dependency is needed.
- IconServices caches by bundle path; `touch` and `lsregister -f` refresh the cache.
  Modifying/renaming a stopped previously launched clone worked without an App
  Management block.
- Signed Claude ignores `CLAUDE_USER_DATA_DIR`; only its argv switch works.
- Menu-bar config changes survived Claude quitting; live application was not
  established, hence the explicit Restart action.

The palette contains exactly the 24 `-fill` Remixicon names in the brief and eight
sRGB colours: `#FF8A00 #E5484D #D6409F #8E4EC6 #3E63DD #0090FF #12A594 #46A758`.
The font is registered from the bundled `Fonts` folder. Letters use SF Pro Rounded
Bold; badge symbols never use SF Symbols.

### Font notice discrepancy

The supplied Remixicon 4.9.1 package declares `Apache-2.0` in `package.json`, but
its actual `License` and README specify Remix Icon License v1.0. The upstream
[v4.9.1 notice](https://raw.githubusercontent.com/Remix-Design/RemixIcon/v4.9.1/License)
also contains that notice. `Resources/Fonts/REMIXICON-LICENSE.txt` preserves the
supplied license verbatim. There was no Apache-2.0 notice in the supplied package
to copy; this discrepancy with the brief is recorded rather than relabeling the
asset's license.

## CLI

CLI dispatch runs before NSApplication, the app delegate, preferences setup, or
the usage server. Commands exit with status 0 on success, or a nonzero status and
one stderr line on failure. `list` prints `main`, `profiles`, and `legacyLaunchers`,
including paths, `menuBarEnabled`, `running`, `version`, `signedIn`, `signature`,
`sourceVersion`, `updateReady`, `bundleIdentifier`, and `signingMode`. Clone
signatures are `adhoc-ok`, `identity-ok`, `broken`, or
`missing`; the original’s `signature` is null because it retains its official
signature. `sourceVersion` is the clone’s stamp version (null without a stamp).
Signed-in detection reads only the presence of the top-level `oauth:tokenCacheV2`
or `oauth:tokenCache` key in `config.json`. Token values are never returned or logged. Unreadable row
configs are included with an `error` field, so other rows remain inspectable.

```sh
APP=".build/xcode/Build/Products/Debug/Claude Usage.app/Contents/MacOS/ClaudeUsage"
"$APP" --claude-app list
"$APP" --claude-app install work --name Work --glyph star-fill --color FF8A00
"$APP" --claude-app install personal --name Personal --letters PH --color 3E63DD
"$APP" --claude-app convert 'Work'
"$APP" --claude-app rebuild work
"$APP" --claude-app open work
"$APP" --claude-app permissions work
"$APP" --claude-app repair
"$APP" --claude-app menubar work off
"$APP" --claude-app menubar main on
"$APP" --claude-app render --glyph star-fill --color FF8A00 --out /tmp/claude-app-star.png
"$APP" --claude-app render --letters PH --color 3E63DD --out /tmp/claude-app-ph.png
```

`permissions <slug>` opens Accessibility (the sheet’s first pane) and reveals
the installed bundle in Finder. It exits without starting the usage server or
Claude. It does not mark the permissions sheet as seen.

Install with an existing slug rebuilds (and can rename) a stopped clone and keeps its
sign-in. Render only reads the original icon and writes the requested PNG; it does
not install, register, launch, or quit an app. Profile IDs remain stable when an
icon is changed.

## Verification and QA isolation

```sh
(cd Packages/UsageKit && swift test 2>&1 | tail -5)
xcodegen generate --quiet
heavy --name usage-widget-claude-apps -- xcodebuild \
  -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug \
  -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -3
```

In a filesystem-restricted environment, UsageKit tests can use workspace caches:

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache" \
swift test --package-path Packages/UsageKit --disable-sandbox
python3 qa/claude-apps/typecheck.py
bash qa/claude-apps/check-cli.sh
python3 qa/claude-apps/static-check.py
bash qa/claude-apps/check-signing.sh
bash qa/claude-apps/check-iconset.sh
```

The last commands only type-check, build a small console test harness, and test
sample data. They do not replace the required queued app build. The harness uses
the production CLI/services, with QA unconditionally on and an in-memory sample
base icon. It checks PNG dimensions, output colours/opacity, JSON output, invalid
arguments, and refusal of mutating/external-UI commands including `permissions`.
The signing check uses temporary generated certificates and injected command
output, without reading a real keychain or invoking codesign. It verifies exact
leaf fingerprints and OUs, first valid selection, explicit pinning, and fallback. The separate iconset check exercises
`iconutil` and verifies the largest ICNS representation; an environment that rejects
icon conversion must rerun that check outside its restrictions. It never opens NSApplication.

QA routes with `--qa`: `settings-claude-apps`, `settings-claude-apps-empty`,
`add-claude-app`, `edit-claude-app`, `add-claude-app-progress`,
`claude-app-permissions`, and `menu`. Their model uses only sample profiles at `/ClaudeApps-QA`; all actions
short-circuit filesystem/process operations. Permissions links, Finder, clipboard
copying, dragging, and restart have no external effects in QA; clicking a sample
Settings button exposes the restart control for review. No route reads/writes
`~/Applications` or any real profile directory. The headless CLI likewise supports
`--qa --claude-app list` and `--qa --claude-app render …`; it rejects mutating CLI
commands in QA. `CLAUDE_USAGE_APPS_QA=1` is the equivalent CLI-only environment flag.
QA renders use sample artwork, not Claude's installed original.

**Run window QA outside the sandbox, only when app launches are authorized:**

```sh
bash qa/claude-apps/window-check.sh
```

This script uses the existing QA snapshot hooks for all six settings/sheet routes and both
appearances. A separate menu readiness pass checks the `menu` route. It starts only the built Claude Usage in QA mode, waits for its normal
QA exit, and does not launch a browser or Claude Desktop. Window/layout QA was not
run during this restricted implementation session.


## Native Settings QA (Brief 5)

All six tabs use grouped forms at 640 pt wide. Each Accounts and Layout list occupies one Form row, with a zero-spacing stack of 24 pt entries and inset 1 px separators inside a native-style border. Hidden-account disclosure headers and restore entries use the same height. The + / − controls sit directly below the list in the same Section. There is no inner scroll view or row cap. Claude Apps retains its single-line section rows. Click a row to select it, click it again or empty form space to clear selection, or press Escape. Selection fills the row with 5 pt corners, white text and the system accent colour; an inactive window uses system unemphasized selection colours. Provider and expiry columns use secondary colour at the same text size; balances align right with monospaced digits. Section headers retain native styling.

The form is measured at its natural height before being placed in the window's available height. The whole window is limited to the screen's visible height minus 80 pt, including its toolbar. Only the outer form scrolls when content exceeds that limit. Layout drag/drop preserves the existing insertion-offset persistence helper and Move Up/Down actions. The API credit sheet remains 520 pt wide with three grouped sections, an inline field-style expiry picker, and a monthly amount row only when renewal is on.

`qa/settings-fit.sh` covers 20 routes in light and dark, including `settings-accounts-selected` with the second usage row selected. Each Accounts route has seven visible usage accounts (three Claude, two Codex, two Gemini), four credit accounts (three Anthropic, one OpenAI), one fake Auto tag, one hidden usage account, and one archived credit. The hidden route expands both disclosures. All identities are fixtures. QA mode has no Admin key store and performs no key reads, writes, or management requests.

The snapshot protocol requires build 383, exact sample counts, native viewport and screen-limit metadata, and zero unexpected overflow. Accounts and Accounts Selected must be at most 640 pt tall; Accounts Hidden must be at most 680 pt. Outer scrolling passes only when the screen limit is reached and the route stays within its height limit; nested scrolling, horizontal overflow and clipped viewports fail. Other sample tabs retain the 640 × 560 pt check, API credit sheets the 520 × 460 pt check, and other sheets the 600 × 480 pt check. `qa/settings-native.py` validates source/localization contracts, and `qa/test-settings-fit.py` tests the snapshot checker with synthetic fixtures, without launching an app.

Run outside the sandbox, once GUI launches are authorized:

```sh
bash qa/settings-fit.sh
SETTINGS_FIT_LANGUAGE=th bash qa/settings-fit.sh
```

No new screenshots are supplied from the restricted implementation session; dimensions, focus behavior, drag reorder, contrast, and Thai fit still require these rendered checks. Existing screenshots describe earlier layouts.
