# Accounts and menu, 3.9.0

Anyone can add, repair, remove and restore an account inside Claude Usage. No Terminal, no config files.
Two builders work from this file at the same time: SERVER owns `server.py` and `tests/test_server.py`;
APP owns `Sources/`, `Packages/`, `Resources/Localizable.xcstrings`, `qa/`. Neither edits the other's files.
The repo is public: no real emails, organization ids, hostnames, usernames or tokens anywhere.

## Terms

- Store. Per provider, `envoy` when that provider's bridge env file exists and has a non-empty
  `CLAUDE_BRIDGE_ACCOUNTS` / `CODEX_BRIDGE_ACCOUNTS` / `GEMINI_BRIDGE_ACCOUNTS`; otherwise `app`
  (the existing `accounts.json` + `tokens/`). Paths come from the env overrides server.py already has
  (`CLAUDE_USAGE_BRIDGE_ENV`, `CLAUDE_USAGE_ACCOUNTS_DIR`, `CLAUDE_USAGE_CODEX_ENV`, `CLAUDE_USAGE_GEMINI_ENV`, `CLAUDE_USAGE_APP_DIR`).
- Use mode, only for the envoy store: `automatic`, or `manual` (label listed in `<X>_BRIDGE_MANUAL_ACCOUNTS`,
  used only when a task names it).

## Hard rules

1. envoy rejects its whole config when `MANUAL` names a label missing from `ACCOUNTS`, or when every account is manual.
   No operation may ever leave either state. Changing or removing the last automatic account while others remain fails with
   "Set another account to Automatic first." Removing the only account of a provider is allowed and removes the `ACCOUNTS` and `MANUAL` lines.
2. Env files: rewrite only the lines concerned, keep every other byte and comment, keep `export` and quotes if present,
   write atomically with mode 600, and first copy to `env.bak-YYYY-MM-DD` if today's copy does not exist. Treat the file as data, never source it.
   Other per-account settings that name a removed label (for example `CODEX_BRIDGE_ACCOUNT_PATHS`, `GEMINI_BRIDGE_PLAN_ENDS`) must not make envoy fail:
   read `agents/envoy/src/providers/*/` for how each is validated, remove the label's entry, and save it in the manifest so Restore puts it back.
3. Credentials are never deleted, logged, returned over HTTP, put in argv, or put in an error message. Sign-in URLs are returned only by the sign-in endpoints.
4. Nothing calls `print` with subprocess output.

## HTTP contract

POSTs need the existing `X-Widget: 1` guard and a JSON body; errors are `{"ok":false,"error":"<sentence for the user>"}` with 400, 404 or 409.
GETs that expose sign-in state or sync hosts also require `X-Widget: 1`.

`GET /api/accounts` rows gain: `removable` (true for app and envoy origins, false for `this_mac`), `use_mode` (`automatic`|`manual`|null), `org_uuid` stays private as today.

`GET /api/accounts/setup` returns
`{"providers":{"claude":{"available":true,"store":"envoy"},"codex":{…},"gemini":{…}},"sync":{"hosts":[{"host":"studio","pending":0,"error":null}]}}`.
`available` means its CLI was found.

`POST /api/accounts/signin` body `{"provider":"claude","label":"team"}`, or `{"account_id":"…"}` to sign an existing account in again,
or `{"purpose":"this_mac"}` for this Mac's own Claude Code login. Returns `{"ok":true,"signin":S}`.
`GET /api/accounts/signin?id=…` returns `{"signin":S}`. `POST /api/accounts/signin/code` `{"id","code"}`.
`POST /api/accounts/signin/confirm` `{"id"}` accepts a duplicate. `POST /api/accounts/signin/cancel` `{"id"}`.

S = `{"id","provider","label","state","url","manual_url","needs_code","account_id","organization_new","same_as":[labels],"email","plan","expires_at","error"}`

States: `starting`, `waiting` (url ready), `verifying`, `duplicate` (nothing saved yet, `same_as` set), `ready` (saved), `failed`, `cancelled`.
`url` finishes by itself through a localhost callback. `manual_url` is the variant that shows a code to paste. `needs_code` is true when a code is the only way (Gemini).
One live sign-in at a time; starting another cancels the first. A sign-in times out after 10 minutes. Cancel, timeout and server shutdown kill the whole process group.

`POST /api/accounts/add` keeps working for a pasted Claude token or a chosen folder, and now saves to the provider's store.
`POST /api/accounts/remove` `{"id"}` returns `{"ok":true,"archive":"<name>"}`. `GET /api/accounts/removed` returns `{"removed":[{"archive","label","provider","removed_at"}]}`.
`POST /api/accounts/restore` `{"archive"}`. `POST /api/accounts/use` `{"id","mode"}`. `POST /api/accounts/order` `{"ids":[…]}`.
`POST /api/accounts/sync/hosts` `{"hosts":["studio"]}`; `POST /api/accounts/sync/apply` is the receiving side.

## Sign-in, measured on 22 Dec 2026

- Claude: `claude setup-token` in a pty (wide window, e.g. 600 columns, so nothing wraps). Remove `CLAUDE*` and `ANTHROPIC*` from its environment.
  It runs the program named in `BROWSER` with the localhost-callback URL as its argument, so pass a small private helper script that writes the URL to a file: that is `url`.
  The URL printed in the terminal uses the `platform.claude.com/oauth/code/callback` redirect: that is `manual_url`, and its code is typed at "Paste code here if prompted >".
  On success it prints the `sk-ant-oat01-…` token. `agents/envoy/scripts/claude/add-account.sh` shows the escape-code cleanup and wrap handling.
  Verify with a one-token `/v1/messages` call as `verify-token.mjs` does; the organization is the `anthropic-organization-id` response header.
  Inference scope only: there is no organization name and no email, so never claim one.
  The sidecar `<label>.json` has the same keys add-account.sh writes. Tokens last 365 days.
- `purpose: this_mac`: `claude auth login` through the same pty and BROWSER helper; done when it exits 0 and `claude auth status` agrees. `/api/login` stays for old clients.
- Codex: `codex app-server` over stdio with `CODEX_HOME` set to the new home. `account/login/start` `{"type":"chatgpt"}` returns `authUrl` and `loginId` and does NOT open a browser;
  the notification `account/login/completed` carries `success` and `error`; `account/login/cancel` cancels. It listens on port 1455, so report plainly when that port is busy.
  Email and plan come from the `id_token` claims in the new `auth.json` (never return the token). New home: `<app dir>/codex/<label>` (700).
  For the envoy store link `AGENTS.md`, `config.toml`, `rules`, `skills` from `~/.codex` when they exist and are absent in the new home.
- Gemini: `agy` in a pty with `HOME=<new home>`, `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`, and `SSH_CONNECTION`/`SSH_TTY` set so it prints the link instead of opening a browser.
  At "Select login method" press Return for Continue with Google, read the `https://accounts.google.com/…` link, then type the pasted code.
  Done when `.gemini/antigravity-cli/antigravity-oauth-token` is non-empty; then stop agy. New home: `<app dir>/gemini/<label>/home` (700).
- Signing in again archives the old Claude token first and only replaces it after the new one verifies. If the known organization (or Codex email) differs, fail with
  "That is a different account from before." and keep the old credential.
- CLI lookup: `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`; overrides `CLAUDE_USAGE_CLAUDE_BIN`, `CLAUDE_USAGE_CODEX_BIN`, and the existing `CLAUDE_USAGE_AGY`.

Names: the user may type spaces. For the envoy store turn them into a label envoy accepts (Claude and Codex `[A-Za-z0-9._-]`, Gemini `[a-z0-9-]`) and return the final label.
A new envoy account is `manual`, unless it would be the provider's only account.

## Remove, restore, order

Remove moves a Claude token and sidecar into `<app dir>/removed/<archive>/` (700) with a 600 `manifest.json` holding provider, label, store, position, use mode and any other entries taken out.
Codex and Gemini home folders are never moved; the manifest records the path. A failure half way rolls back. Restore refuses if the label is in use again.
Order is display only: ids stored under `order` in `accounts.json`, applied to `account_registry()` within the existing provider grouping, taking precedence over `CLAUDE_USAGE_ACCOUNT_ORDER`. Unknown ids are ignored, new accounts go last.

## Other Macs, optional

`accounts.json` key `sync_hosts` lists ssh host names (`[A-Za-z0-9._@-]+`, no leading `-`). Empty by default, and then nothing about it runs or shows.
After a successful local add, remove, restore, use change, order change or Claude/Gemini re-sign-in, queue the change for each host and deliver in the background:
`ssh -o BatchMode=yes -o ConnectTimeout=8 <host> curl -sS --max-time 60 -H 'X-Widget: 1' -H 'Content-Type: application/json' --data-binary @- http://127.0.0.1:8737/api/accounts/sync/apply`
with the JSON on stdin. The queue file (600, in the app dir) refers to accounts and never stores a credential; the credential is read at delivery.
Per host the order is kept; failures retry at start and every 5 minutes. A change that arrives through `sync/apply` is never forwarded.
Applying is idempotent: adding a label that exists with the same credential, or removing one that is gone, succeeds.
Codex sign-ins rotate and are never copied. For Codex, only remove, restore, use and order travel, and a host without that account ignores them.
Each Mac uses its own home path. Never send an absolute path from the sending Mac.

## App

Who opens it: someone whose account is missing or signed out, sometimes on a Mac they do not administer. They want it to work, then close the window.
Voice: sentence case for new strings except where the neighbouring menu already uses title case (match neighbours), short verbs, no middle dots or em dashes in new text, no "envoy" jargon beyond the word itself.

Menu, top to bottom:
1. Primary account header and bars, unchanged.
2. Account rows, unchanged, except a signed-out or rejected row says "Sign In Again…" on the right in the warning colour and clicking it opens the sign-in sheet for that account. Then "Add Account…" as the last row of this group, shown also when there are 0 or 1 accounts.
3. One "API credits" row: total on the right, provider rows in its submenu (this is the existing `total` display). Make `total` the default, and migrate a stored `providers` value once. A credit warning, when there is one, stays visible under the row.
4. One "Claude Apps" row with the number running on the right and today's app rows plus "Manage Claude Apps…" in its submenu.
5. Show Widget, Refresh ⌘R, Settings… ⌘, and Quit ⌘Q, separated from Quit as now.

Settings, Accounts, "Usage accounts" list: drag a row to reorder within its provider. When any provider uses the envoy store, a trailing column shows a borderless pop-up "Automatic" / "Only when named".
Attention rows show a "Sign In…" button in place of the state text. Row menu: Short Name…, Open Usage Page, Sign In Again…, Hide, Remove….
The minus button and Remove… ask: title "Remove “team”?"; body says what changes: for the envoy store "Envoy stops using it too." and, with sync hosts, "This also applies on 2 other Macs.", then "You can restore it from Removed and hidden."; buttons Cancel, Hide Only, Remove.
`this_mac` can only be hidden. Hidden accounts and removed accounts share one collapsed row "Removed and hidden (n)", each with Restore.
Right of + and −: only when hosts are set, "Also updates 2 Macs" and "Change…"; otherwise the choice lives in the + menu's last item "Other Macs…". The sheet has one text field per host, Add, remove, and shows each host's pending count or error.
"This Mac's Claude Code login" Sign In and Switch Account use the same sign-in sheet with purpose this_mac.

Add account sheet, one sheet whose content changes, fixed width 460:
- Form: provider segmented control (Claude, Codex, Gemini, API Credit), Name, "Sign in with" pop-up. API Credit opens today's credit form. The pop-up lists the default browser, then each Google Chrome profile by name when Chrome has more than one (read `~/Library/Application Support/Google/Chrome/Local State`, `profile.info_cache`), then "Copy link only". Remember the last choice. A quiet link keeps the old way: "Paste a token instead" for Claude, "Choose a folder instead" for Codex and Gemini.
- Waiting: "Finish signing in with Chrome, Work", spinner, "Check which account that page shows before you approve.", Copy Link, Open Again, and "Enter a code instead" (Claude) or the code field at once (Gemini). Cancel cancels the sign-in.
- Duplicate: "This is the same organization as personal." with Sign In Again and Add Anyway.
- Ready: "team is ready", email and plan when known, else "New organization, not used by your other accounts", expiry date, the use mode pop-up when the store is envoy, Done.
- Failed: the reason and Try Again. If the CLI is missing say so by product name, with a link to its install page.
Open a Chrome profile by running the Chrome binary with `--profile-directory=<dir> <url>`. Poll sign-in state once a second while the sheet is open. Closing the sheet cancels an unfinished sign-in.

QA: sample data has 8 usage accounts (4 Claude, 2 Codex, 2 Gemini, one of them signed out) and 4 credit accounts. New `--qa-open` routes:
`add-account`, `signin-waiting`, `signin-code`, `signin-duplicate`, `signin-ready`, `signin-failed`, `remove-account`, `other-macs`, `settings-accounts-sync`. Sample only, no server or network.
Every new string has English and Thai in `Resources/Localizable.xcstrings`. Thai reads as people speak, not word for word. `Sources/ClaudeUsage/Localizable.xcstrings` is a symlink and stays one.
