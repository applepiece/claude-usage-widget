# Brief 5 · Native, quiet Settings + API credit accounts you can add and remove (3.8.0 · build 380)

[Role] Senior macOS designer-engineer (SwiftUI + AppKit) in this repo. You have built Briefs 1–4 (`docs/CLAUDE_APPS_BRIEF*.md`, `docs/SETTINGS_FIT_BRIEF.md`, report `RESULT-claude-apps-3.7.0.md`). Your taste reference is macOS System Settings itself (Users & Groups, Internet Accounts, Network) and Apple's HIG, not web dashboards.

[Task] (A) In the Accounts tab, make API credit accounts first-class: list, add, edit balance, set an Admin API key, remove, restore. (B) Re-do every Settings tab in the native grouped-form idiom so nothing looks generated.

## Context
Current problems (from QA snapshots, 15 Dec 2026):
- Every section is a custom floating rounded card with its own padding; widths and control columns do not line up (e.g. Menu Bar's "Show" and "Value" popups start at different x).
- Three different explanation styles: "Tip: …" lines, inline grey text beside checkboxes, (?) popovers.
- Layout tab uses iOS-style red/green circle +/− buttons and a coloured dot on every item; the API credits card floats alone in a half-width column.
- Accounts: letter chips ("P", "W", "›W"), a green dot + "Up to date" on every healthy row, API credits hidden behind a collapsed disclosure, two loose links at the bottom.
- Claude Apps: an in-page title repeating the toolbar tab name, a tagline subtitle, a blue banner with an (!) icon, an unlabeled menu-bar glyph beside each switch.
- About: a marketing-style sentence.
- API credit plumbing already exists in `server.py`: `POST /api/credits/providers` (add), `/api/credits/providers/archive`, `/api/credits/providers/restore`, `/api/credits/anchor` (record balance); per-Mac hiding of envoy-managed rows via UserDefaults `hiddenCreditIDs`; app-added rows carry `ledger_account: "widget:<id>"` (must stay: envoy reads `ledger_account || 'anthropic'`). Optional Admin API key for automatic balance is read from `~/.secrets/api-credits/<ledger_account>-admin.key` (see `docs/CREDIT_AUTO_REFRESH.md`). Never write envoy's own files.

## Design rules (each is pass/fail)
D1. Every tab is a `Form { Section … }.formStyle(.grouped)` (or an exact equivalent): system section backgrounds, labels on the left, controls in one right-aligned column. No custom card backgrounds, shadows or extra corner radii.
D2. No in-page title or tagline; the toolbar names the tab. Section headers use the native Section header only.
D3. Explanations: at most one plain sentence as a Section footer, only where a choice needs it. No "Tip:", no (?) buttons, no grey text beside a control.
D4. Colour carries meaning only: no decorative dots or chips. Show a status only when it needs attention (error, stale, signed out, running for Claude Apps). Healthy rows show nothing extra. Accent colour is the system accent.
D5. Lists use native list rows inside a Section with the standard macOS **+ / −** buttons under the list (like Users & Groups / Network), plus a `…` menu per row for secondary actions. Removal always asks in a standard alert that says exactly what happens and whether it can be undone.
D6. One primary action per sheet (default button). Text buttons are verbs ("Add", "Remove", "Update Balance…"). No icon-only controls without a visible label or a column header.
D7. System text styles only (body, callout, footnote); no custom sizes or extra bold.
D8. Copy is short, plain, specific. No marketing tone. Thai translations updated for every changed string.
D9. Keep Brief 4 limits: content 640 pt wide, ≤ 560 pt tall with QA sample data, sheets ≤ 600 × 480, nothing scrolls with sample data. `qa/settings-fit.sh` must still pass in light, dark and Thai.

## Specification
### Accounts tab (A)
A1. Section "Menu bar shows": Primary and Secondary account popups.
A2. Section "Usage accounts": rows = name · provider (Claude / Codex / Gemini) · status only when not healthy. **+** opens a small menu (Claude… / Codex… / Gemini…) into the existing add sheets; **−** removes the selected row: app-added ⇒ existing remove flow (token moved to `removed/`), envoy-managed ⇒ hide on this Mac (alert explains it is managed by envoy and only hidden here). Row `…`: Short Name…, Open Usage Page, Hide/Remove. The old bottom links move here.
A3. Section "API credit accounts": rows = label · provider (Anthropic / OpenAI) · balance (`$123.45`, `≈` when estimated) · expiry or "Renews <date>" · a small "Auto" text tag only when an Admin API key file exists. **+** opens "Add API Credit Account" (existing fields: provider, label, organization, balance, expiry, monthly renewal, console URL) plus an optional **Admin API key** `SecureField` with a one-line footer "Lets the app read the balance by itself. Not available for Team plans." On save, write the key to `~/.secrets/api-credits/<ledger_account>-admin.key` with mode 600 (create the folder 700 if missing), never log or display it, and never send it to the server or anywhere else. **−** on an app-added row ⇒ archive (alert: "You can restore it from Hidden and Archived."); on an envoy-managed row ⇒ hide on this Mac. Row `…`: Update Balance… (existing anchor sheet), Set Admin Key… / Remove Admin Key… (remove = move the file to `~/.secrets/api-credits/removed/<name>-<timestamp>`), Open Billing Console, Archive/Hide.
A4. A disclosure row "Hidden and archived (N)" at the end of the API credit Section (only when N > 0) listing those rows with **Restore**.
A5. Section "This Mac's Claude Code login": email · Switch Account… · Sign Out… (existing behaviour).
A6. Pure helpers in UsageKit with tests: admin-key path from ledger account (reject path separators and `..`), row status → attention/none mapping, balance formatting.

### Other tabs (B)
B1. General: Section "Startup" (Launch at login) · Section "Desktop widget" (Show Claw'd on the desktop · Show popup) with one footer sentence about tucking it into the menu bar.
B2. Menu Bar: Section "Preview" (the live status-item preview, centred) · Section "Status item" (Show · Value · Show percentage · Keep icon in the menu bar) with aligned controls; one footer sentence for the last toggle.
B3. Layout: Section "Bars (2 of 3)" as a reorderable list (drag to reorder, standard + / − under it; + offers the remaining bar types in a menu) · Section "Preview" (Claw'd with bars) · Section "API credits" (Display · Warn before expiry).
B4. Claude Apps: no title or tagline; Section "Apps" list with column-like alignment: icon · name · status (only "Running", "Update ready", "Needs permissions", "Old launcher") · "Menu bar" switch (with a column header label on the Section) · Open/Show button · `…`. **+ / −** under the list (+ = New App…, − = Remove… for the selected clone; disabled for the main app). Legacy launchers are rows with a Convert button, not a banner. Section "Advanced" collapsed as before.
B5. About: app icon, name, version, "Source code" link, and one factual line: "Reads usage limits from Anthropic, OpenAI and Google. Sends nothing anywhere else."
B6. QA routes keep working: all routes in `qa/settings-fit.sh`, plus new `add-api-credit`, `api-credit-remove-alert`, `settings-accounts-hidden` (with hidden/archived rows). QA never reads or writes `~/.secrets`.
B7. Version 3.8.0 / build 380; `SERVER_VERSION` "3.8.0". Update README and `docs/CLAUDE_APPS.md` where screenshots or wording changed.

## Constraints
Do not launch, quit or kill apps; do not touch `/Applications/Claude.app`, `~/Applications`, `~/Library/Application Support/Claude*`, `~/.Trash`, or `~/.secrets` (tests use temp dirs); no codesign outside `.build/`; no commits; no browser; never delete files. Do not change envoy files or `agents/infra/fleet/api-credits/credits.json` format. Do not send LINE messages or any other outbound notification. Do not run agents/line-bot/scripts/push-hq.mjs. Never read, print or modify agents/line-bot/.env.

## Verification you must run
```bash
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache" swift test --package-path Packages/UsageKit --disable-sandbox 2>&1 | tail -3
python3 qa/claude-apps/typecheck.py
python3 qa/claude-apps/localizations.py
python3 -m pytest -q tests 2>&1 | tail -3   # if server.py changed
xcodegen generate --quiet && test -L Sources/ClaudeUsage/Localizable.xcstrings && echo symlink-ok
grep -rnE "Tip:|cornerRadius|shadow\(" Sources/ClaudeUsage/Settings | grep -v ClaudeAppIcon
```
Explain every line the last grep still prints.

## Format
Append "Brief 5" to `RESULT-claude-apps-3.7.0.md`.

## Round 2 fixes (main-session QA of build 380, 15 Dec 2026)
`SETTINGS_FIT_APP=dist/.../ClaudeUsage bash qa/settings-fit.sh` result: FAIL on settings-general (overflow 1 at 640×260), settings-menubar (overflow 1 at 640×330), settings-accounts and settings-accounts-hidden (overflow 1, capped at 560, "This Mac's Claude Code login" section cut off), add-credit and add-api-credit (560×538).
F1. Grouped `Form` reports overflow even when it visually fits (General): size each tab to the Form's real content height (measure the inner NSScrollView documentView or use `.scrollDisabled(true)` + `.fixedSize(horizontal:false, vertical:true)`), so overflow is 0 and no blank band remains under the content (Layout currently shows ~100 pt of empty space at the bottom).
F2. Row actions: replace the bordered "… Actions" button with a borderless `Menu` showing only the `ellipsis.circle`-style glyph (accessibility label "Actions"), as in System Settings. Applies to Accounts, API credit accounts and Layout bars.
F3. Accounts must fit ≤ 560 with sample data including the Claude Code login section: tighter list rows (system list row height, no extra vertical padding), the "Hidden accounts (N)" / "Hidden and archived (N)" disclosure as the last row of its list without extra spacing, and Section headers at native size (currently look larger than System Settings).
F4. Add/Edit API Credit Account sheet is broken: labels are right-aligned and clipped on the left, text fields are ~40 pt wide, the expiry date picker leaves a ~200 pt gap, "Renews monthly" overflows left. Rebuild as a `Form` `.formStyle(.grouped)` 520 pt wide, ≤ 460 tall: Section 1 Provider (popup), Label, Organization; Section 2 Available balance, Expires (toggle) + date with `.datePickerStyle(.field)` on the same row, Renews monthly (toggle) + Monthly amount shown only when on; Section 3 Billing console URL, Admin API key (SecureField) with the one-line footer. Footer buttons Cancel · Add (default). Text fields fill the control column.
F5. Layout bars: support drag-to-reorder in the list (`.onMove`), keep + / − under the list.
Re-run the full verification list and the fit script logic (you cannot launch the app; the main session will run it).
