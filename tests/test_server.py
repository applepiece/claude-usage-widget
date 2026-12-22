"""Offline API, registry and cache contracts; no sockets or real credentials."""
import io
import builtins
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from datetime import datetime, timezone
from email.message import Message
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlparse
from urllib.response import addinfourl

import server


HEADERS = {
    "anthropic-organization-id": "org-pho",
    "anthropic-ratelimit-unified-5h-utilization": "0.15",
    "anthropic-ratelimit-unified-5h-reset": "1792466400",
    "anthropic-ratelimit-unified-5h-status": "allowed",
    "anthropic-ratelimit-unified-7d-utilization": "0.82",
    "anthropic-ratelimit-unified-7d-reset": "1792810800",
    "anthropic-ratelimit-unified-7d-status": "allowed_warning",
}
PUBLIC_KEYS = {"id", "label", "email", "plan", "source", "machine_login",
               "five_hour", "seven_day", "limits", "state", "fetched_at", "expires_at",
               "provider", "as_of", "quota_source", "removable", "origin", "use_mode"}
EMPTY_CHECKER = {"last_run": None, "age_hours": None, "stale": True, "results": {}}
GEMINI_USAGE = json.loads('''{"conversation_id":"","status":"SUCCESS","response":"Gemini Models\\tWeekly Limit Remaining\\t99%\\t2026-12-01T10:15:06Z\\n...","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"...","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, ...","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"...","window":"weekly","remaining_fraction":0.989983320236206,"reset_time":"2026-12-01T10:15:06Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","description":"...","window":"5h","remaining_fraction":0.9899333119392395,"reset_time":"2026-11-24T15:15:06Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-01T10:15:18Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-11-24T15:15:18Z"}]}]}}}''')


class Response(io.BytesIO):
    def __init__(self, data=None, headers=None):
        super().__init__(json.dumps(data or {}).encode())
        self.headers = headers if headers is not None else HEADERS


class ServerTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="claude-usage-test-"))
        self.directory = self.home / "accounts"
        self.directory.mkdir()
        self.envfile = self.home / "env"
        self.codex_env = self.home / "codex-env"
        self.gemini_env = self.home / "gemini-env"
        self.enter(patch.dict(os.environ, {
            "HOME": str(self.home),
            "CLAUDE_USAGE_ACCOUNTS_DIR": str(self.directory),
            "CLAUDE_USAGE_APP_DIR": str(self.home / "app"),
            "CLAUDE_USAGE_BRIDGE_ENV": str(self.envfile),
            "CLAUDE_USAGE_PROBE_SECONDS": "600",
            "CLAUDE_USAGE_PROBE_MODEL": "claude-haiku-4-5-20251001",
            "CLAUDE_USAGE_CODEX_ENV": str(self.codex_env),
            "CLAUDE_USAGE_CODEX_BIN": str(self.home / "missing-codex"),
            "CLAUDE_USAGE_CODEX_SECONDS": "300",
            "CLAUDE_USAGE_GEMINI_ENV": str(self.gemini_env),
            "CLAUDE_USAGE_AGY": str(self.home / "missing-agy"),
            "CLAUDE_USAGE_GEMINI_SECONDS": "600",
        }))
        self.enter(patch.object(Path, "home", return_value=self.home))
        self.keychain = self.enter(patch.object(server, "keychain_read", side_effect=server.SignedOut()))
        self.real_run = subprocess.run
        self.subprocess = self.enter(patch.object(server.subprocess, "run", side_effect=AssertionError("real subprocess forbidden")))
        self.real_popen = subprocess.Popen
        self.popen = self.enter(patch.object(server.subprocess, "Popen", side_effect=AssertionError("real codex forbidden")))
        self.urlopen = self.enter(patch.object(server.urllib.request, "urlopen", side_effect=AssertionError("unmocked network forbidden")))
        self.clock = self.enter(patch.object(server.time, "time", return_value=10000.0))
        server._account_states.clear()
        server.clear_caches()

    def enter(self, mock):
        value = mock.start()
        self.addCleanup(mock.stop)
        return value

    def token(self, label="pho", org="org-pho", **extra):
        # Synthetic fixture only. Tests never read a real token or Keychain.
        (self.directory / (label + ".token")).write_text("sk-ant-oat01-fixture-" + label + "\n")
        metadata = {"label": label, "email": label + "@example.com", "org_uuid": org,
                    "expires_at": "2027-10-20T00:00:00Z"}
        metadata.update(extra)
        (self.directory / (label + ".json")).write_text(json.dumps(metadata))
        return next(a for a in server.account_registry() if a["id"] == label)

    def login(self, org="org-pho", local_org="old-org"):
        self.keychain.side_effect = None
        self.keychain.return_value = {"claudeAiOauth": {"accessToken": "fixture-access", "refreshToken": "fixture-refresh",
                                                      "expiresAt": 9999999999999, "subscriptionType": "max"}}
        (self.home / ".claude.json").write_text(json.dumps({"oauthAccount": {
            "organizationUuid": local_org, "emailAddress": "old@example.com"}}))
        self.urlopen.side_effect = None
        self.urlopen.return_value = Response({"account": {"email": "live@example.com", "full_name": "Live"},
                                               "organization": {"uuid": org, "name": "Remote"}})

    def request(self, method, path, headers=None, body=b""):
        handler = object.__new__(server.Handler)
        handler.request_version = "HTTP/1.1"
        handler.command = method
        handler.path = path
        handler.requestline = method + " " + path + " HTTP/1.1"
        handler.headers = Message()
        for key, value in (headers or {"Host": "127.0.0.1:8737"}).items():
            handler.headers[key] = value
        handler.wfile = io.BytesIO()
        handler.rfile = io.BytesIO(body)
        getattr(handler, "do_" + method)()
        head, body = handler.wfile.getvalue().split(b"\r\n\r\n", 1)
        return int(head.split()[1]), body

    def post_json(self, path, update, headers=None):
        body = json.dumps(update).encode()
        if headers is None:
            headers = {"Host": "127.0.0.1:8737", "X-Widget": "1"}
        code, response = self.request("POST", path, {"Content-Length": str(len(body)), **headers}, body)
        return code, json.loads(response)

    def test_app_claude_add_private_storage_public_schema_and_probe(self):
        app = self.home / "app"
        self.assertFalse(app.exists())
        token = "sk-ant-oat01-fixture-widget"
        code, body = self.post_json("/api/accounts/add", {"provider": "claude", "label": "Work One", "token": token})
        self.assertEqual((code, body), (200, {"ok": True, "account": {
            "id": "app-work-one", "label": "Work One", "provider": "claude", "source": "app",
            "removable": True, "origin": "app"}}))
        config = json.loads((app / "accounts.json").read_text())
        self.assertEqual(config, {"accounts": [{"id": "app-work-one", "provider": "claude", "label": "Work One",
            "home": None, "added_at": datetime.fromtimestamp(10000, server.CREDITS_TIMEZONE).isoformat(timespec="seconds")}]})
        saved = app / "tokens/app-work-one.token"
        self.assertEqual(saved.read_text(), token)
        self.assertEqual(app.stat().st_mode & 0o777, 0o700)
        self.assertEqual(saved.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(token, (app / "accounts.json").read_text())
        self.probe_response()
        code, response = self.request("GET", "/api/accounts")
        row = json.loads(response)["accounts"][0]
        self.assertEqual(code, 200)
        self.assertEqual(set(row), PUBLIC_KEYS)
        self.assertEqual((row["source"], row["origin"], row["removable"]), ("app", "app", True))
        self.assertEqual((row["state"], row["quota_source"], row["five_hour"]["utilization"]), ("ok", "probe", 15))
        self.assertIsNone(row["email"])
        self.assertIsNone(row["plan"])
        self.assertNotIn(token.encode(), response)
        self.assertEqual([call.args[0].full_url for call in self.urlopen.call_args_list], [server.MESSAGES_URL])

    def test_app_registry_default_path_and_envoy_order_origin(self):
        self.token("bridge")
        self.login(org="unmatched")
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=outside:/fixture/codex\n")
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=outside:/fixture/gemini\n")
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_APP_DIR", None)
            self.assertEqual(server.app_accounts_dir(), self.home / "Library/Application Support/ClaudeUsage")
            self.assertEqual(self.post_json("/api/accounts/add", {
                "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture-widget"})[0], 200)
            accounts = server.account_registry()
            self.assertEqual([a["id"] for a in accounts],
                             ["bridge", "machine", "codex-outside", "gemini-outside", "app-widget"])
            self.assertEqual([a["origin"] for a in accounts], ["envoy", "this_mac", "envoy", "envoy", "app"])
            self.assertEqual([a["removable"] for a in accounts], [True, False, True, True, True])
            rows = json.loads(self.request("GET", "/api/accounts")[1])["accounts"]
            self.assertEqual([row["origin"] for row in rows], [a["origin"] for a in accounts])
            self.assertTrue((server.app_accounts_dir() / "accounts.json").is_file())

    def test_app_add_rejects_invalid_labels_providers_and_setup_tokens_without_writes(self):
        valid = {"provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture-widget"}
        invalid = [{**valid, "provider": value} for value in (None, "openai", [], 1)]
        invalid += [{**valid, "label": value} for value in (None, "", "x" * 25, "bad/name", "bad\nname", "é", "sk-ant-oat01-secret")]
        invalid += [{**valid, "token": value} for value in
                    (None, 42, "sk-test", "sk-ant-oat01-", "sk-ant-oat01-fixture\n", "sk-ant-oat01-fixture value")]
        for update in invalid:
            with self.subTest(field=next(key for key in update if update[key] != valid[key])):
                code, body = self.post_json("/api/accounts/add", update)
                self.assertEqual(code, 400)
                self.assertFalse(body["ok"])
                self.assertTrue(body["error"])
                self.assertNotIn("sk-ant-", body["error"])
        self.assertFalse((self.home / "app").exists())
        self.urlopen.assert_not_called()

    def test_app_add_duplicate_labels_across_envoy_app_and_machine_are_case_insensitive(self):
        self.token("Bridge")
        self.login(org="unmatched")
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=Work:/fixture/home\n")
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=Work:/fixture/home\n")
        codex = self.home / "codex"
        codex.mkdir()
        (codex / "auth.json").write_text("fixture auth")
        gemini = self.home / "gemini"
        token = gemini / ".gemini/antigravity-cli/antigravity-oauth-token"
        token.parent.mkdir(parents=True)
        token.write_text("fixture auth")
        for update in ({"provider": "claude", "label": "bridge", "token": "sk-ant-oat01-fixture"},
                       {"provider": "claude", "label": "this mac", "token": "sk-ant-oat01-fixture"},
                       {"provider": "codex", "label": "work", "home": str(codex)},
                       {"provider": "gemini", "label": "work", "home": str(gemini)}):
            self.assertEqual(self.post_json("/api/accounts/add", update)[0], 400)
        update = {"provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"}
        self.assertEqual(self.post_json("/api/accounts/add", update)[0], 200)
        before = (self.home / "app/accounts.json").read_bytes()
        self.assertEqual(self.post_json("/api/accounts/add", {**update, "label": "WIDGET"})[0], 400)
        self.assertEqual((self.home / "app/accounts.json").read_bytes(), before)
        # Labels may be shared by different providers; ids remain globally unique.
        self.assertEqual(self.post_json("/api/accounts/add", {"provider": "codex", "label": "Widget", "home": str(codex)})[1]["account"]["id"], "codex-Widget")

    def test_app_slug_collisions_are_deduplicated(self):
        ids = []
        for label in ("Work One", "Work.One", "Work_One"):
            code, body = self.post_json("/api/accounts/add", {
                "provider": "claude", "label": label, "token": "sk-ant-oat01-fixture"})
            self.assertEqual(code, 200)
            ids.append(body["account"]["id"])
        self.assertEqual(ids, ["app-work-one", "app-work-one-2", "app-work-one-3"])

    def test_app_add_rejects_duplicate_resolved_home(self):
        for provider, envfile in (("codex", self.codex_env), ("gemini", self.gemini_env)):
            home = self.home / provider
            home.mkdir()
            (home / "child").mkdir()
            auth = home / ("auth.json" if provider == "codex" else
                           ".gemini/antigravity-cli/antigravity-oauth-token")
            auth.parent.mkdir(parents=True, exist_ok=True)
            auth.write_text("fixture credential")
            alias = self.home / (provider + "-alias")
            alias.symlink_to(home, target_is_directory=True)
            key = provider.upper() + "_BRIDGE_ACCOUNTS"
            envfile.write_text(key + "=Envoy:~/" + provider + "/child/..\n")
            candidates = (str(home), "~/" + provider + "/.", str(alias))
            before = envfile.read_bytes()
            for value in candidates:
                with self.subTest(provider=provider, home=value, source="envoy"):
                    self.assertEqual(self.post_json("/api/accounts/add", {
                        "provider": provider, "label": "Alias", "home": value}),
                        (400, {"ok": False, "error": "That folder is already used by Envoy."}))
                    self.assertEqual(envfile.read_bytes(), before)
            envfile.write_text(key + "=\n")
            self.assertEqual(self.post_json("/api/accounts/add", {
                "provider": provider, "label": "Widget", "home": str(home)})[0], 200)
            registry = self.home / "app/accounts.json"
            before = registry.read_bytes()
            for value in candidates:
                with self.subTest(provider=provider, home=value, source="app"):
                    self.assertEqual(self.post_json("/api/accounts/add", {
                        "provider": provider, "label": "Alias", "home": value}),
                        (400, {"ok": False, "error": "That folder is already used by Widget."}))
                    self.assertEqual(registry.read_bytes(), before)
            self.assertEqual(auth.read_text(), "fixture credential")

    def test_app_add_reserves_ids_in_removed_filenames(self):
        removed = self.home / "app/removed"
        removed.mkdir(parents=True)
        for name in ("app-widget-old.token", "app-widget-2-20261208-090000.token"):
            (removed / name).write_text("fixture preserved credential")
        before = {p.name: p.read_bytes() for p in removed.iterdir()}
        ids = []
        with patch.object(Path, "unlink", side_effect=AssertionError("credentials must not be deleted")):
            for label in ("Widget", "Widget."):
                code, body = self.post_json("/api/accounts/add", {
                    "provider": "claude", "label": label, "token": "sk-ant-oat01-fixture"})
                self.assertEqual(code, 200)
                ids.append(body["account"]["id"])
        self.assertEqual(ids, ["app-widget-3", "app-widget-4"])
        self.assertEqual({p.name: p.read_bytes() for p in removed.iterdir()}, before)

    def test_app_add_snapshot_runs_before_write_lock(self):
        registry = server.account_registry
        def snapshot():
            acquired = server._app_accounts_lock.acquire(blocking=False)
            self.assertTrue(acquired, "registry discovery must not hold the app write lock")
            if acquired:
                server._app_accounts_lock.release()
            return registry()
        with patch.object(server, "account_registry", side_effect=snapshot) as read:
            self.assertEqual(self.post_json("/api/accounts/add", {
                "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"})[0], 200)
        read.assert_called_once_with()

    def test_app_remove_returns_archive_for_each_provider(self):
        for provider in ("claude", "codex", "gemini"):
            update = {"provider": provider, "label": "Widget"}
            auth = None
            if provider == "claude":
                update["token"] = "sk-ant-oat01-fixture"
            else:
                home = self.home / provider
                auth = home / ("auth.json" if provider == "codex" else
                               ".gemini/antigravity-cli/antigravity-oauth-token")
                auth.parent.mkdir(parents=True)
                auth.write_text("fixture credential")
                update["home"] = str(home)
            code, body = self.post_json("/api/accounts/add", update)
            self.assertEqual(code, 200)
            identifier = body["account"]["id"]
            code, body = self.post_json("/api/accounts/remove", {"id": identifier})
            self.assertEqual(code, 200)
            self.assertEqual(body, {"ok": True, "archive": body["archive"]})
            self.assertRegex(body["archive"], "^" + identifier + "-[a-f0-9]{32}$")
            folder = self.home / "app/removed" / body["archive"]
            self.assertTrue((folder / "manifest.json").is_file())
            if provider == "claude":
                self.assertEqual((folder / (identifier + ".token")).read_text(), "sk-ant-oat01-fixture")
            else:
                self.assertEqual(auth.read_text(), "fixture credential")
            self.assertNotIn("sk-ant-", json.dumps(body))

    def test_app_codex_and_gemini_home_validation_expansion_and_fetch(self):
        codex = self.home / "codex"
        codex.mkdir()
        gemini = self.home / "gemini"
        gemini.mkdir()
        for provider, home in (("codex", codex), ("gemini", gemini)):
            for value in (None, "", "relative", str(self.home / "missing"), str(home)):
                with self.subTest(provider=provider, home=value):
                    self.assertEqual(self.post_json("/api/accounts/add", {
                        "provider": provider, "label": "Widget", "home": value})[0], 400)
        auth = codex / "auth.json"
        auth.write_text("fixture auth must remain untouched")
        token = gemini / ".gemini/antigravity-cli/antigravity-oauth-token"
        token.parent.mkdir(parents=True)
        token.write_text(" \n")
        self.assertEqual(self.post_json("/api/accounts/add", {"provider": "gemini", "label": "Widget", "home": str(gemini)})[0], 400)
        token.write_text("fixture Gemini credential")
        for provider, home in (("codex", codex), ("gemini", gemini)):
            code, body = self.post_json("/api/accounts/add", {
                "provider": provider, "label": "Widget", "home": "~/" + home.name})
            self.assertEqual(code, 200)
            account = next(a for a in server.account_registry() if a["id"] == body["account"]["id"])
            self.assertEqual(account["_home"], str(home))
            self.assertEqual((account["source"], account["origin"], account["removable"]), ("app", "app", True))
            if provider == "codex":
                result = ({"account": {"email": "widget@example.com", "planType": "pro"}},
                          {"rateLimits": {"primary": {"usedPercent": 20, "windowDurationMins": 300}}})
                with patch.object(server, "codex_app_server_read", return_value=result) as read:
                    row = server.fetch_registered_account(account)
                self.assertEqual(row["five_hour"]["utilization"], 20)
                read.assert_called_once_with(str(home))
            else:
                self.subprocess.side_effect = None
                self.subprocess.return_value = subprocess.CompletedProcess([], 0, json.dumps(GEMINI_USAGE), "")
                row = server.fetch_registered_account(account)
                self.assertEqual(row["state"], "ok")
                self.assertEqual(row["quota_source"], "live")
                self.assertEqual(self.subprocess.call_args.kwargs["env"]["HOME"], str(home))
            code, removal = self.post_json("/api/accounts/remove", {"id": account["id"]})
            self.assertEqual((code, removal), (200, {"ok": True, "archive": removal["archive"]}))
            self.assertTrue((self.home / "app/removed" / removal["archive"] / "manifest.json").is_file())
            self.assertTrue(home.is_dir())
        self.assertEqual(auth.read_text(), "fixture auth must remain untouched")
        self.assertEqual(token.read_text(), "fixture Gemini credential")

    def test_app_remove_moves_token_and_preserves_envoy_files(self):
        self.token("outside")
        _, body = self.post_json("/api/accounts/add", {
            "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture-widget"})
        identifier = body["account"]["id"]
        app = self.home / "app"
        token = app / "tokens" / (identifier + ".token")
        original = token.read_bytes()
        # An app account stays in its original store if Envoy is configured later.
        self.envfile.write_text("CLAUDE_BRIDGE_ACCOUNTS=outside:/fixture\n")
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=outside:/fixture/codex\n")
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=outside:/fixture/gemini\n")
        before = {p: p.read_bytes() for p in self.directory.iterdir()}
        before.update({p: p.read_bytes() for p in (self.envfile, self.codex_env, self.gemini_env)})
        with patch.object(Path, "unlink", side_effect=AssertionError("removal must never delete")):
            code, body = self.post_json("/api/accounts/remove", {"id": identifier})
            self.assertEqual(code, 200)
            self.assertTrue(body["ok"])
        self.assertFalse(token.exists())
        moved, = (app / "removed").glob("*/*.token")
        self.assertRegex(moved.parent.name, r"^app-widget-[a-f0-9]{32}$")
        self.assertEqual(moved.read_bytes(), original)
        self.assertEqual(moved.stat().st_mode & 0o777, 0o600)
        self.assertEqual(body, {"ok": True, "archive": moved.parent.name})
        self.assertEqual(json.loads((app / "accounts.json").read_text()), {"accounts": []})
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        self.assertEqual(self.post_json("/api/accounts/remove", {"id": identifier}),
                         (400, {"ok": False, "error": "Unknown account"}))
        self.envfile.write_text("")
        # Reusing a label reserves a new id and preserves both removed tokens.
        _, added = self.post_json("/api/accounts/add", {"provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture-new"})
        self.assertEqual(added["account"]["id"], "app-widget-2")
        self.assertEqual(self.post_json("/api/accounts/remove", {"id": added["account"]["id"]})[0], 200)
        self.assertEqual(len(list((app / "removed").glob("*/*.token"))), 2)
        self.assertEqual(moved.read_bytes(), original)

    def test_app_remove_refuses_machine_and_unknown_but_accepts_envoy_ids(self):
        self.login(org="unmatched")
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=work:/fixture/home\n")
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=work:/fixture/home\n")
        for identifier in ("machine", "app-missing", "../outside", None):
            code, body = self.post_json("/api/accounts/remove", {"id": identifier})
            self.assertEqual(code, 400)
            self.assertFalse(body["ok"])
            self.assertEqual(body["error"], "This Mac is managed outside Claude Usage. Hide it instead."
                             if identifier == "machine" else "Unknown account")
        self.assertFalse((self.home / "app").exists())
        for identifier in ("codex-work", "gemini-work"):
            code, body = self.post_json("/api/accounts/remove", {"id": identifier})
            self.assertEqual((code, body), (200, {"ok": True, "archive": body["archive"]}))

    def test_app_remove_failed_registry_replace_restores_token(self):
        self.post_json("/api/accounts/add", {"provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"})
        app = self.home / "app"
        before = (app / "accounts.json").read_bytes()
        real_replace = os.replace
        def replace(source, target):
            if Path(target).name == "accounts.json":
                raise OSError("private failure")
            return real_replace(source, target)
        with patch.object(server.os, "replace", side_effect=replace):
            self.assertEqual(self.post_json("/api/accounts/remove", {"id": "app-widget"})[0], 400)
        self.assertEqual((app / "accounts.json").read_bytes(), before)
        self.assertEqual((app / "tokens/app-widget.token").read_text(), "sk-ant-oat01-fixture")

    def test_app_unreadable_registry_is_never_overwritten(self):
        app = self.home / "app"
        app.mkdir()
        registry = app / "accounts.json"
        for content in ("", "broken", "[]", '{"accounts":null}', '{"accounts":[{"id":"../outside"}]}'):
            registry.write_text(content)
            self.assertEqual(self.post_json("/api/accounts/add", {
                "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"})[0], 400)
            self.assertEqual(registry.read_text(), content)
        self.assertFalse((app / "tokens").exists())

    def test_app_concurrent_duplicate_adds_are_serialized(self):
        start = threading.Event()
        snapshots = threading.Barrier(2)
        results = []
        def snapshot():
            snapshots.wait(timeout=2)
            return []
        def add():
            start.wait(timeout=2)
            results.append(self.post_json("/api/accounts/add", {
                "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"}))
        threads = [threading.Thread(target=add, daemon=True) for _ in range(2)]
        with patch.object(server, "account_registry", side_effect=snapshot):
            for thread in threads:
                thread.start()
            start.set()
            for thread in threads:
                thread.join(timeout=5)
                self.assertFalse(thread.is_alive())
        self.assertEqual(sorted(code for code, _ in results), [200, 400])
        self.assertEqual(len(json.loads((self.home / "app/accounts.json").read_text())["accounts"]), 1)
        self.assertEqual(len(list((self.home / "app/tokens").glob("*.token"))), 1)

    def test_app_add_failed_replace_preserves_registry_and_recoverable_token(self):
        app = self.home / "app"
        app.mkdir()
        registry = app / "accounts.json"
        registry.write_text('{"accounts":[]}')
        before = registry.read_bytes()
        with patch.object(server.os, "replace", side_effect=OSError("private failure")):
            code, body = self.post_json("/api/accounts/add", {
                "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture"})
        self.assertEqual((code, body), (400, {"ok": False, "error": "Account registry is unwritable."}))
        self.assertEqual(registry.read_bytes(), before)
        self.assertEqual((app / "tokens/app-widget.token").read_text(), "sk-ant-oat01-fixture")
        # Retry reserves the orphan's id rather than overwriting its credential.
        code, body = self.post_json("/api/accounts/add", {
            "provider": "claude", "label": "Widget", "token": "sk-ant-oat01-fixture-new"})
        self.assertEqual((code, body["account"]["id"]), (200, "app-widget-2"))
        self.assertEqual((app / "tokens/app-widget.token").read_text(), "sk-ant-oat01-fixture")

    def test_app_posts_require_guard_and_bounded_json_objects(self):
        for path in ("/api/accounts/add", "/api/accounts/remove"):
            for headers in ({"Host": "localhost"}, {"Host": "outside.example", "X-Widget": "1"},
                            {"Host": "localhost", "X-Widget": "1", "Origin": "http://localhost"}):
                self.assertEqual(self.post_json(path, {}, headers), (403, {"ok": False, "error": "forbidden"}))
            for body, length in ((b"[]", "2"), (b"null", "4"), (b"broken", "6"), (b"\xff", "1"),
                                 (b"{}", "4097"), (b"{}", "-1"), (b"{}", "invalid"), (b"{}", "0"), (b"{}", "3")):
                headers = {"Host": "localhost", "X-Widget": "1", "Content-Length": length}
                self.assertEqual(self.request("POST", path, headers, body), (400, b'{"ok":false,"error":"invalid body"}'))
        self.assertFalse((self.home / "app").exists())

    def test_server_version_is_380(self):
        self.assertEqual(server.SERVER_VERSION, "3.9.1")
        self.assertEqual(json.loads(self.request("GET", "/api/ping")[1]), {"ok": True, "version": "3.9.1"})

    def probe_response(self, headers=None):
        self.urlopen.side_effect = lambda *a, **k: Response(headers=headers)

    def codex(self, label="pro"):
        home = self.home / ("codex-" + label)
        home.mkdir(exist_ok=True)
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=" + label + ":" + str(home) + "\n")
        return next(a for a in server.account_registry() if a["id"] == "codex-" + label)

    def codex_live(self, email="pro@example.com", plan="prolite", edu=False):
        primary = {"usedPercent": 1 if edu else 12, "windowDurationMins": 300 if edu else 10080,
                   "resetsAt": 1792479781 if edu else 1792883421}
        secondary = {"usedPercent": 0, "windowDurationMins": 10080, "resetsAt": 1793066581} if edu else None
        limits = {"limitId": "codex", "primary": primary, "secondary": secondary,
                  "credits": {"secret": "fixture-credits"}}
        return ({"account": {"type": "chatgpt", "email": email, "planType": plan},
                 "workspaceRouting": {"secret": "fixture-routing"}},
                {"rateLimits": limits, "rateLimitsByLimitId": {"codex": limits},
                 "accountId": "fixture-account-id", "rateLimitResetCredits": {"fixture-reset-id": 1},
                 "rateLimitUpsell": "fixture-upsell"})

    def rollout(self, account, as_of=9900, used=34, reset=20000, name="rollout-fixture.jsonl"):
        path = Path(account["_home"]) / "sessions/2026/10/20" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        event = {"timestamp": datetime.fromtimestamp(as_of, timezone.utc).isoformat().replace("+00:00", "Z"),
                 "type": "event_msg", "payload": {"type": "token_count", "rate_limits": {
                     "limit_id": "codex", "primary": {"used_percent": used, "window_minutes": 300,
                                                       "resets_at": reset},
                     "secondary": {"used_percent": 8, "window_minutes": 10080, "resets_at": 20000}}}}
        path.write_text(json.dumps(event) + "\n")
        return path

    def fake_codex(self, body):
        path = self.home / "fake-app-server"
        path.write_text("#!" + sys.executable + "\n" + body)
        path.chmod(0o700)
        return patch.dict(os.environ, {"CLAUDE_USAGE_CODEX_BIN": str(path)})

    def gemini(self, label="pho", token=True):
        home = self.home / ("gemini-" + label)
        home.mkdir(exist_ok=True)
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=" + label + ":" + str(home) + "\n")
        if token:
            path = home / ".gemini/antigravity-cli/antigravity-oauth-token"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("synthetic-gemini-token")
        return server.gemini_registry()[0]

    def fake_agy(self, result=None, exit_code=0):
        path = self.home / "fake-agy"
        marker = self.home / "agy-executed"
        path.write_text("#!" + sys.executable + "\n" +
                        "import os, sys\nfrom pathlib import Path\n" +
                        "Path(" + repr(str(marker)) + ").write_text('executed')\n" +
                        "assert sys.argv[1:] == ['-p', '/usage', '--output-format', 'json']\n" +
                        "assert Path.cwd() == Path(os.environ['HOME']).resolve()\n" +
                        "assert os.environ['AGY_CLI_FORCE_FILE_TOKEN_STORAGE'] == '1'\n" +
                        "assert sys.stdin.read() == ''\n" +
                        "print('https://fixture.invalid/oauth?secret=fixture-private')\n" +
                        "print('fixture-private-stderr', file=sys.stderr)\n" +
                        "print('[]')\n" +
                        "print(" + repr(json.dumps(GEMINI_USAGE if result is None else result)) + ")\n" +
                        "print('trailing non-json')\n" +
                        "sys.exit(" + str(exit_code) + ")\n")
        path.chmod(0o700)
        self.enter(patch.dict(os.environ, {"CLAUDE_USAGE_AGY": str(path)}))
        self.subprocess.side_effect = self.real_run
        self.popen.side_effect = self.real_popen
        return path

    def test_registry_order_from_bridge_env_then_alphabetical(self):
        for label in ("zebra", "mahidol", "kkpk", "pho", "apple"):
            self.token(label, "org-" + label)
        self.envfile.write_text("# order\nexport CLAUDE_BRIDGE_ACCOUNTS='pho:/x,kkpk:/y,missing:/z,mahidol:/q'\n")
        self.assertEqual([a["id"] for a in server.account_registry()], ["pho", "kkpk", "mahidol", "apple", "zebra"])

    def test_display_order_overrides_bridge_routing_order(self):
        for label in ("mahidol", "kkpk", "pho", "reru", "zebra"):
            self.token(label, "org-" + label)
        self.envfile.write_text("CLAUDE_USAGE_ACCOUNT_ORDER=kkpk, pho\nCLAUDE_BRIDGE_ACCOUNTS=mahidol:/q,kkpk:/y,pho:/x,reru:/r\n")
        self.assertEqual([a["id"] for a in server.account_registry()], ["kkpk", "pho", "mahidol", "reru", "zebra"])

    def test_registry_without_env_is_alphabetical(self):
        self.token("pho"); self.token("kkpk")
        self.assertEqual([a["id"] for a in server.account_registry()], ["kkpk", "pho"])

    def test_profile_uuid_merges_keychain_and_overrides_stale_local_uuid(self):
        self.token("pho"); self.token("kkpk", "org-kkpk")
        self.envfile.write_text("CLAUDE_BRIDGE_ACCOUNTS=pho:~/accounts/pho.token,kkpk:~/accounts/kkpk.token\n"
                                "CLAUDE_BRIDGE_MANUAL_ACCOUNTS=pho\n")
        self.login(local_org="org-kkpk")
        accounts = server.account_registry()
        self.assertEqual(len(accounts), 2)
        machine = next(a for a in accounts if a["machine_login"])
        self.assertEqual((machine["id"], machine["source"], machine["email"]), ("pho", "keychain", "live@example.com"))
        self.assertEqual(self.urlopen.call_args.args[0].full_url, server.PROFILE_URL)
        self.assertEqual((machine["origin"], machine["removable"], machine["use_mode"]), ("envoy", True, "manual"))
        self.assertEqual(self.post_json("/api/accounts/remove", {"id": "pho"})[0], 200)
        self.assertEqual([a["id"] for a in server.account_registry()], ["kkpk", "machine"])

    def test_app_match_keeps_store_and_machine_login(self):
        _, data = self.post_json("/api/accounts/add", {
            "provider": "claude", "label": "Work", "token": "sk-ant-oat01-fixture"})
        identifier = data["account"]["id"]
        (self.home / "app/tokens" / (identifier + ".json")).write_text(json.dumps({"org_uuid": "org-work"}))
        self.login(org="org-work")
        account, = server.account_registry()
        self.assertEqual((account["id"], account["origin"], account["removable"], account["use_mode"]),
                         (identifier, "app", True, None))
        self.assertTrue(account["machine_login"])
        self.assertEqual(account["source"], "keychain")
        self.assertEqual(self.post_json("/api/accounts/remove", {"id": identifier})[0], 200)
        self.assertEqual(server.account_registry()[0]["id"], "machine")

    def test_failed_profile_uses_local_org_and_sidecar_email(self):
        self.token()
        self.login(local_org="org-pho")
        self.urlopen.side_effect = URLError("offline")
        account = server.account_registry()[0]
        self.assertEqual(account["id"], "pho")
        self.assertTrue(account["machine_login"])
        self.assertEqual(account["email"], "pho@example.com")

    def test_unmatched_keychain_is_machine(self):
        self.token(); self.login(org="other-org")
        accounts = server.account_registry()
        self.assertEqual([a["id"] for a in accounts], ["pho", "machine"])
        self.assertTrue(accounts[-1]["machine_login"])
        self.assertEqual((accounts[-1]["origin"], accounts[-1]["removable"]), ("this_mac", False))

    def test_signed_out_keychain_contributes_nothing(self):
        self.assertEqual(server.account_registry(), [])
        self.keychain.side_effect = None
        self.keychain.return_value = {"claudeAiOauth": {}}
        self.assertEqual(server.account_registry(), [])
        self.urlopen.assert_not_called()

    def test_bad_or_missing_sidecar_does_not_hide_token(self):
        self.token()
        (self.directory / "pho.json").write_text("broken")
        account = server.account_registry()[0]
        self.assertIsNone(account["email"])
        self.assertEqual(account["id"], "pho")

    def test_probe_header_fractions_and_unix_resets(self):
        parsed = server.parse_probe_headers({k.upper(): v for k, v in HEADERS.items()})
        self.assertEqual(parsed["five_hour"], {"utilization": 15.0, "resets_at": "2026-10-20T03:20:00Z", "status": "allowed"})
        self.assertEqual(parsed["seven_day"]["utilization"], 82.0)
        self.assertNotIn("anthropic-organization-id", parsed)

    def test_team_has_no_weekly_window(self):
        parsed = server.parse_probe_headers({k: v for k, v in HEADERS.items() if "7d" not in k})
        self.assertIsNone(parsed["seven_day"])
        self.assertEqual(parsed["five_hour"]["utilization"], 15)

    def test_zero_is_real_data_but_invalid_numbers_are_missing(self):
        for value in ("nan", "inf", "-0.1", "1.01", "invalid"):
            with self.subTest(value=value):
                headers = dict(HEADERS)
                headers["anthropic-ratelimit-unified-7d-utilization"] = value
                self.assertIsNone(server.parse_probe_headers(headers)["seven_day"])
        headers = dict(HEADERS)
        headers["anthropic-ratelimit-unified-5h-utilization"] = "0"
        headers["anthropic-ratelimit-unified-5h-reset"] = "not-a-time"
        parsed = server.parse_probe_headers(headers)
        self.assertEqual(parsed["five_hour"]["utilization"], 0)
        self.assertIsNone(parsed["five_hour"]["resets_at"])
        with self.assertRaises(ValueError):
            server.parse_probe_headers({})

    def test_probe_request_body_headers_and_configurable_model(self):
        account = self.token()
        self.probe_response()
        with patch.dict(os.environ, {"CLAUDE_USAGE_PROBE_MODEL": "fixture-model"}):
            result = server.fetch_registered_account(account)
        request = self.urlopen.call_args.args[0]
        body = json.loads(request.data)
        self.assertEqual(request.full_url, server.MESSAGES_URL)
        self.assertEqual(body, {"model": "fixture-model", "max_tokens": 1,
                                "system": "You are Claude Code, Anthropic's official CLI for Claude.",
                                "messages": [{"role": "user", "content": "."}]})
        self.assertEqual(request.get_header("Anthropic-version"), "2023-06-01")
        self.assertEqual(request.get_header("Anthropic-beta"), "oauth-2025-04-20")
        self.assertEqual(result["state"], "ok")

    def test_429_with_headers_is_rejected_data(self):
        account = self.token()
        self.urlopen.side_effect = HTTPError(server.MESSAGES_URL, 429, "limited", HEADERS, io.BytesIO())
        result = server.fetch_registered_account(account)
        self.assertEqual(result["state"], "ok")
        self.assertEqual(result["five_hour"]["status"], "rejected")
        self.assertEqual(result["seven_day"]["utilization"], 82)

    def test_429_without_headers_is_error_and_backs_off(self):
        account = self.token()
        self.urlopen.side_effect = HTTPError(server.MESSAGES_URL, 429, "limited", {}, io.BytesIO())
        self.assertEqual(server.fetch_registered_account(account)["state"], "error")
        self.clock.return_value += 299
        server.fetch_registered_account(account, force=True)
        self.assertEqual(self.urlopen.call_count, 1)

    def test_401_and_403_are_token_rejected_without_snapshot(self):
        account = self.token()
        for code in (401, 403):
            with self.subTest(code=code):
                server._account_states.clear()
                self.urlopen.side_effect = HTTPError(server.MESSAGES_URL, code, "denied", {}, io.BytesIO())
                result = server.fetch_registered_account(account)
                self.assertEqual(result["state"], "token_rejected")
                self.assertIsNone(result["five_hour"])
                self.assertIsNone(result["fetched_at"])

    def test_rejected_token_clears_previous_snapshot(self):
        account = self.token(); self.probe_response()
        server.fetch_registered_account(account)
        self.clock.return_value += 600
        self.urlopen.side_effect = HTTPError(server.MESSAGES_URL, 401, "denied", {}, io.BytesIO())
        result = server.fetch_registered_account(account)
        self.assertEqual(result["state"], "token_rejected")
        self.assertIsNone(result["five_hour"])

    def test_stale_snapshot_has_five_minute_backoff_and_original_timestamp(self):
        account = self.token(); self.probe_response()
        good = server.fetch_registered_account(account)
        self.clock.return_value += 600
        self.urlopen.side_effect = URLError("offline")
        stale = server.fetch_registered_account(account)
        self.assertEqual(stale["state"], "stale")
        self.assertEqual(stale["five_hour"], good["five_hour"])
        self.assertEqual(stale["fetched_at"], good["fetched_at"])
        self.clock.return_value += 299
        server.fetch_registered_account(account, force=True)
        self.assertEqual(self.urlopen.call_count, 2)
        self.clock.return_value += 1
        self.probe_response()
        self.assertEqual(server.fetch_registered_account(account)["state"], "ok")
        self.assertEqual(self.urlopen.call_count, 3)

    def test_probe_cache_default_is_ten_minutes(self):
        account = self.token(); self.probe_response()
        first = server.fetch_registered_account(account)
        self.clock.return_value += 599
        self.assertEqual(server.fetch_registered_account(account), first)
        self.assertEqual(self.urlopen.call_count, 1)
        self.clock.return_value += 1
        server.fetch_registered_account(account)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_probe_interval_minimum_and_invalid_configuration(self):
        with patch.dict(os.environ, {"CLAUDE_USAGE_PROBE_SECONDS": "1"}):
            self.assertEqual(server.probe_seconds(), 120)
            account = self.token(); self.probe_response()
            server.fetch_registered_account(account)
            self.clock.return_value += 119
            server.fetch_registered_account(account)
            self.assertEqual(self.urlopen.call_count, 1)
            self.clock.return_value += 1
            server.fetch_registered_account(account)
            self.assertEqual(self.urlopen.call_count, 2)
        with patch.dict(os.environ, {"CLAUDE_USAGE_PROBE_SECONDS": "bad"}):
            self.assertEqual(server.probe_seconds(), 600)

    def test_refresh_does_not_probe_twice_within_sixty_seconds(self):
        account = self.token(); self.probe_response()
        server.fetch_registered_account(account)
        self.clock.return_value += 59
        server.fetch_registered_account(account, force=True)
        self.assertEqual(self.urlopen.call_count, 1)
        self.clock.return_value += 2
        server.fetch_registered_account(account, force=True)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_credential_replacement_never_reuses_old_snapshot(self):
        account = self.token(); self.probe_response()
        server.fetch_registered_account(account)
        account["_token"] = "sk-ant-oat01-fixture-replacement"
        self.urlopen.side_effect = URLError("offline")
        result = server.fetch_registered_account(account)
        self.assertEqual(result["state"], "error")
        self.assertIsNone(result["five_hour"])

    def test_one_lock_per_account_serializes_simultaneous_probes(self):
        account = self.token()
        entered = threading.Event(); release = threading.Event()
        def slow_probe(*args, **kwargs):
            entered.set()
            if not release.wait(3):
                raise AssertionError("probe was not released")
            return Response()
        self.urlopen.side_effect = slow_probe
        results = []
        threads = [threading.Thread(target=lambda: results.append(server.fetch_registered_account(account))) for _ in range(2)]
        threads[0].start()
        self.assertTrue(entered.wait(3))
        threads[1].start(); release.set()
        for thread in threads:
            thread.join(3)
            self.assertFalse(thread.is_alive())
        self.assertEqual(self.urlopen.call_count, 1)
        self.assertEqual(len(results), 2)
        self.assertEqual(results[0], results[1])

    def test_merged_account_prefers_official_usage(self):
        self.token(); self.login()
        account = server.account_registry()[0]
        self.urlopen.side_effect = lambda *a, **k: Response({"five_hour": {"utilization": 15, "resets_at": None},
                                                            "seven_day": {"utilization": 82}})
        self.urlopen.reset_mock()
        result = server.fetch_registered_account(account)
        self.assertEqual(result["source"], "keychain")
        self.assertEqual(result["five_hour"]["utilization"], 15)
        self.assertEqual(self.urlopen.call_args.args[0].full_url, server.USAGE_URL)

    def test_merged_account_falls_back_to_probe_and_caches_it(self):
        self.token(); self.login()
        account = server.account_registry()[0]
        self.urlopen.side_effect = [HTTPError(server.USAGE_URL, 429, "limited", {}, io.BytesIO()), Response()]
        self.urlopen.reset_mock()
        result = server.fetch_registered_account(account)
        self.assertEqual(result["state"], "ok")
        self.assertEqual(self.urlopen.call_args.args[0].full_url, server.MESSAGES_URL)
        self.clock.return_value += 599
        server.fetch_registered_account(account)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_official_401_refreshes_once_before_probe(self):
        self.token(); self.login()
        account = server.account_registry()[0]
        self.urlopen.side_effect = [HTTPError(server.USAGE_URL, 401, "expired", {}, io.BytesIO()),
                                   Response({"five_hour": {"utilization": 20}})]
        with patch.object(server, "refresh_token", return_value="fixture-rotated") as refresh:
            result = server.fetch_registered_account(account)
        refresh.assert_called_once()
        self.assertEqual(result["five_hour"]["utilization"], 20)

    def test_keychain_switch_in_flight_never_mislabels_usage(self):
        self.token(); self.login()
        account = server.account_registry()[0]
        before = server.local_account()
        after = dict(before, _fingerprint="replacement-login")
        self.urlopen.side_effect = [Response({"five_hour": {"utilization": 99}}), Response()]
        with patch.object(server, "local_account", side_effect=[before, after]):
            result = server.fetch_registered_account(account)
        # The 99 belongs to a changed Keychain login. Only the labelled bridge
        # account's own 15% probe may be shown for pho.
        self.assertEqual(result["five_hour"]["utilization"], 15)
        self.assertEqual(result["state"], "ok")

    def test_accounts_response_has_only_public_fields_and_never_tokens(self):
        self.token(); self.probe_response()
        code, body = self.request("GET", "/api/accounts")
        self.assertEqual(code, 200)
        data = json.loads(body)
        self.assertNotIn(b"sk-ant-", body)
        self.assertNotIn(b"fingerprint", body)
        self.assertNotIn(b"org-pho", body)
        self.assertEqual(set(data["accounts"][0]), PUBLIC_KEYS)
        self.assertEqual(set(data), {"accounts", "fetched_at"})

    def test_metadata_and_unknown_header_fields_cannot_leak_credentials(self):
        account = self.token(email="sk-ant-oat01-fixture-sensitive", plan="sk-ant-oat01-fixture-sensitive")
        headers = dict(HEADERS)
        headers["anthropic-ratelimit-unified-5h-status"] = "sk-ant-oat01-fixture-sensitive"
        self.probe_response(headers)
        result = server.fetch_registered_account(account)
        self.assertNotIn("sk-ant-", json.dumps(result))
        self.assertIsNone(result["five_hour"]["status"])

    def test_new_get_uses_existing_host_guard(self):
        self.token()
        code, _ = self.request("GET", "/api/accounts", {"Host": "attacker.example:8737"})
        self.assertEqual(code, 403)
        self.urlopen.assert_not_called()

    def test_refresh_post_guard_and_unknown_id(self):
        for headers in ({"Host": "127.0.0.1:8737"},
                        {"Host": "attacker.example", "X-Widget": "1"},
                        {"Host": "localhost:8737", "X-Widget": "1", "Origin": "http://localhost"}):
            with self.subTest(headers=headers):
                self.assertEqual(self.request("POST", "/api/refresh?account=pho", headers)[0], 403)
        headers = {"Host": "127.0.0.1:8737", "X-Widget": "1"}
        self.assertEqual(self.request("POST", "/api/refresh?account=unknown", headers)[0], 404)
        self.assertEqual(self.request("POST", "/api/refresh", headers)[0], 404)
        self.urlopen.assert_not_called()

    def test_refresh_post_returns_fresh_item(self):
        self.token(); self.probe_response()
        headers = {"Host": "localhost:8737", "X-Widget": "1"}
        code, body = self.request("POST", "/api/refresh?account=pho", headers)
        self.assertEqual(code, 200)
        self.assertEqual(set(json.loads(body)), PUBLIC_KEYS)
        self.clock.return_value += 61
        self.request("POST", "/api/refresh?account=pho", headers)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_gemini_registry_order_quotes_homes_plan_ends_and_public_fields(self):
        self.token("pho")
        self.codex()
        self.gemini_env.write_text(
            '# logins\nexport GEMINI_BRIDGE_ACCOUNTS="pho:~/pho,apple:~,pho:/ignored,sk-ant-bad:/bad,:/empty,bad,empty:"\n'
            "export GEMINI_BRIDGE_PLAN_ENDS='pho:2026-12-19,apple:2026-12-05'\n"
            'GEMINI_BRIDGE_MANUAL_ACCOUNTS=apple\n')
        accounts = server.account_registry()
        self.assertEqual([a["id"] for a in accounts], ["pho", "codex-pro", "gemini-pho", "gemini-apple"])
        self.assertEqual(accounts[2], {"id": "gemini-pho", "label": "pho", "provider": "gemini",
                                      "source": "gemini", "machine_login": False, "expires_at": "2026-12-19",
                                      "email": None, "plan": None, "_home": str(self.home / "pho"), "origin": "envoy", "removable": True, "use_mode": "automatic"})
        self.assertEqual(accounts[3]["_home"], str(self.home))
        self.assertEqual(accounts[3]["expires_at"], "2026-12-05")
        with patch.object(server, "fetch_registered_account", side_effect=lambda a: {"id": a["id"]}):
            code, body = self.request("GET", "/api/accounts")
        self.assertEqual(code, 200)
        self.assertEqual([a["id"] for a in json.loads(body)["accounts"]], [a["id"] for a in accounts])

    def test_gemini_registry_ignores_invalid_plan_dates_and_has_no_fallback(self):
        self.assertEqual(server.gemini_registry(), [])
        (self.home / ".gemini").mkdir()
        self.gemini_env.write_text("GEMINI_BRIDGE_MANUAL_ACCOUNTS=pho\nGEMINI_BRIDGE_PLAN_ENDS=pho:2026-12-19\n")
        self.assertEqual(server.gemini_registry(), [])
        for date in ("2026-02-30", "2026-13-01", "2026-2-01", "20261219", "2026-12-19T00:00:00Z", "bad"):
            with self.subTest(date=date):
                self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=pho:~/pho\nGEMINI_BRIDGE_PLAN_ENDS=pho:" + date + "\n")
                self.assertIsNone(server.gemini_registry()[0]["expires_at"])
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=\n")
        self.assertEqual(server.gemini_registry(), [])

    def test_gemini_default_registry_and_binary_use_real_home(self):
        default = self.home / ".config/gemini-bridge/env"
        default.parent.mkdir(parents=True)
        default.write_text("GEMINI_BRIDGE_ACCOUNTS=pho:~/pho\n")
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_GEMINI_ENV", None)
            self.assertEqual(server.gemini_registry()[0]["_home"], str(self.home / "pho"))
        account = self.gemini()
        binary = self.fake_agy()
        default_binary = self.home / ".local/bin/agy"
        default_binary.parent.mkdir(parents=True)
        binary.rename(default_binary)
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_AGY", None)
            self.assertEqual(server.fetch_registered_account(account)["state"], "ok")
        self.assertEqual(self.subprocess.call_args.args[0][0], str(default_binary))

    def test_gemini_fake_agy_maps_live_snapshot_and_never_reads_token(self):
        account = self.gemini()
        self.fake_agy(exit_code=17)  # agy's exit status is not its auth/quota status.
        with patch.object(Path, "read_text", side_effect=AssertionError("token contents forbidden")), \
                patch.object(Path, "read_bytes", side_effect=AssertionError("token contents forbidden")):
            result = server.fetch_registered_account(account)
        self.assertEqual(set(result), PUBLIC_KEYS)
        self.assertEqual(result["five_hour"], {"utilization": 1.0, "resets_at": "2026-11-24T15:15:06Z", "status": "allowed"})
        self.assertEqual(result["seven_day"], {"utilization": 1.0, "resets_at": "2026-12-01T10:15:06Z", "status": "allowed"})
        self.assertEqual(result["limits"], [
            {"kind": "session", "percent": 1.0, "resets_at": "2026-11-24T15:15:06Z", "status": "allowed"},
            {"kind": "weekly_all", "percent": 1.0, "resets_at": "2026-12-01T10:15:06Z", "status": "allowed"},
            {"percent": 0, "resets_at": "2026-12-01T10:15:18Z", "status": "allowed",
             "kind": "weekly_scoped", "group": "Claude and GPT models",
             "scope": {"model": {"display_name": "Claude and GPT models"}}},
        ])
        self.assertEqual((result["provider"], result["fetched_at"], result["as_of"], result["quota_source"], result["state"]),
                         ("gemini", 10000, 10000, "live", "ok"))
        self.assertEqual(server.account_state(account)["identity"], ("gemini", account["_home"]))
        self.assertEqual(self.subprocess.call_args.kwargs["timeout"], 45)
        self.assertEqual(self.subprocess.call_args.kwargs["stdin"], subprocess.DEVNULL)
        self.assertEqual(self.subprocess.call_args.kwargs["env"]["HOME"], account["_home"])
        self.assertEqual(self.subprocess.call_args.kwargs["cwd"], account["_home"])
        self.assertNotIn("fixture-private", json.dumps(result))
        self.assertNotIn("https://", json.dumps(result))
        self.clock.return_value += 599
        self.assertEqual(server.fetch_registered_account(account), result)
        self.assertEqual(self.subprocess.call_count, 1)
        self.clock.return_value += 1
        self.assertEqual(server.fetch_registered_account(account)["state"], "ok")
        self.assertEqual(self.subprocess.call_count, 2)

    def test_gemini_accounts_keep_independent_snapshots(self):
        pho = self.gemini()
        self.fake_agy()
        server.fetch_registered_account(pho)
        apple = self.gemini("apple")
        data = json.loads(json.dumps(GEMINI_USAGE))
        data["command"]["data"]["groups"][0]["buckets"][0]["remaining_fraction"] = 0.75
        self.fake_agy(data)
        server.fetch_registered_account(apple)
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=pho:" + pho["_home"] + ",apple:" + apple["_home"] + "\n")
        code, body = self.request("GET", "/api/accounts")
        self.assertEqual(code, 200)
        accounts = json.loads(body)["accounts"]
        self.assertEqual([a["id"] for a in accounts], ["gemini-pho", "gemini-apple"])
        self.assertEqual([a["seven_day"]["utilization"] for a in accounts], [1, 25])
        for account in accounts:
            self.assertEqual([limit["kind"] for limit in account["limits"]], ["session", "weekly_all", "weekly_scoped"])
        self.assertEqual(self.subprocess.call_count, 2)

    def test_gemini_limits_order_is_independent_of_group_order_and_missing_windows(self):
        data = json.loads(json.dumps(GEMINI_USAGE))
        groups = data["command"]["data"]["groups"]
        groups.reverse()
        result = server.gemini_live_snapshot(data)
        self.assertEqual([limit["kind"] for limit in result["limits"]], ["session", "weekly_all", "weekly_scoped"])
        groups[1]["buckets"] = [groups[1]["buckets"][0]]  # Only the Gemini weekly window is reported.
        result = server.gemini_live_snapshot(data)
        self.assertIsNone(result["five_hour"])
        self.assertEqual([limit["kind"] for limit in result["limits"]], ["weekly_all", "weekly_scoped"])
        self.assertEqual(result["limits"][0]["percent"], result["seven_day"]["utilization"])

    def test_gemini_missing_or_empty_token_never_executes_agy(self):
        account = self.gemini(token=False)
        self.fake_agy()
        self.assertEqual(server.fetch_registered_account(account)["state"], "token_rejected")
        token = Path(account["_home"]) / ".gemini/antigravity-cli/antigravity-oauth-token"
        token.parent.mkdir(parents=True)
        token.touch()
        self.clock.return_value += 301
        self.assertEqual(server.fetch_registered_account(account)["state"], "token_rejected")
        self.assertFalse((self.home / "agy-executed").exists())
        self.subprocess.assert_not_called()
        self.popen.assert_not_called()

    def test_gemini_auth_failure_clears_snapshot_and_backs_off(self):
        account = self.gemini()
        self.fake_agy()
        self.assertEqual(server.fetch_registered_account(account)["state"], "ok")
        self.clock.return_value += 600
        self.fake_agy({"status": "ERROR", "error": "Authentication failed or timed out https://fixture.invalid/oauth"})
        code, body = self.request("GET", "/api/accounts")
        self.assertEqual(code, 200)
        result = json.loads(body)["accounts"][0]
        self.assertEqual(result["state"], "token_rejected")
        self.assertIsNone(result["five_hour"])
        self.assertIsNone(result["as_of"])
        self.assertNotIn(b"https://", body)
        self.assertNotIn(b"fixture-private", body)
        self.assertEqual(server.account_state(account)["next_at"], self.clock.return_value + 300)
        calls = self.subprocess.call_count
        self.clock.return_value += 299
        server.fetch_registered_account(account, force=True)
        self.assertEqual(self.subprocess.call_count, calls)
        self.clock.return_value += 1
        server.fetch_registered_account(account)
        self.assertEqual(self.subprocess.call_count, calls + 1)

    def test_gemini_past_resets_expire_live_and_cached_windows_and_scoped_limits(self):
        account = self.gemini()
        data = json.loads(json.dumps(GEMINI_USAGE))
        for group in data["command"]["data"]["groups"]:
            for bucket in group["buckets"]:
                bucket.update(remaining_fraction=0, reset_time="1970-01-01T02:46:41Z")
        self.fake_agy(data)
        result = server.fetch_registered_account(account)
        self.assertEqual(result["five_hour"]["status"], "rejected")
        self.assertEqual([limit["kind"] for limit in result["limits"]], ["session", "weekly_all", "weekly_scoped"])
        for limit in result["limits"]:
            self.assertEqual((limit["percent"], limit["status"]), (100, "rejected"))
        self.clock.return_value += 2
        expired = server.fetch_registered_account(account)
        for window in [expired["five_hour"], expired["seven_day"]] + expired["limits"]:
            self.assertEqual((window.get("utilization", window.get("percent")), window["resets_at"], window["status"]),
                             (0, None, "allowed"))
        self.assertEqual(self.subprocess.call_count, 1)
        self.clock.return_value += 600
        refreshed = server.fetch_registered_account(account)
        self.assertEqual(refreshed["five_hour"]["utilization"], 0)
        for limit in refreshed["limits"]:
            self.assertEqual((limit["percent"], limit["resets_at"], limit["status"]), (0, None, "allowed"))

    def test_gemini_interval_minimum_default_and_invalid_configuration(self):
        account = self.gemini()
        self.fake_agy()
        with patch.dict(os.environ, {"CLAUDE_USAGE_GEMINI_SECONDS": "1"}):
            self.assertEqual(server.gemini_seconds(), 120)
            server.fetch_registered_account(account)
            self.clock.return_value += 119
            server.fetch_registered_account(account)
            self.assertEqual(self.subprocess.call_count, 1)
            self.clock.return_value += 1
            server.fetch_registered_account(account)
            self.assertEqual(self.subprocess.call_count, 2)
        with patch.dict(os.environ, {"CLAUDE_USAGE_GEMINI_SECONDS": "bad"}):
            self.assertEqual(server.gemini_seconds(), 600)
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_GEMINI_SECONDS", None)
            self.assertEqual(server.gemini_seconds(), 600)

    def test_gemini_failures_are_generic_and_preserve_only_old_snapshot(self):
        account = self.gemini()
        for failure in (FileNotFoundError("private-binary"), subprocess.TimeoutExpired("private-output", 45),
                        subprocess.CompletedProcess([], 0, "not-json https://fixture.invalid", "private-stderr"),
                        subprocess.CompletedProcess([], 0, '{"status":"ERROR","error":"private-failure"}', ""),
                        subprocess.CompletedProcess([], 0, '{"status":"SUCCESS"}', "")):
            for cached in (False, True):
                with self.subTest(failure=type(failure).__name__, cached=cached):
                    server._account_states.clear()
                    if cached:
                        self.fake_agy()
                        good = server.fetch_registered_account(account)
                        self.clock.return_value += 600
                    if isinstance(failure, Exception):
                        self.subprocess.side_effect = failure
                    else:
                        self.subprocess.side_effect = None
                        self.subprocess.return_value = failure
                    result = server.fetch_registered_account(account)
                    self.assertEqual(result["state"], "stale" if cached else "error")
                    self.assertNotIn("private", json.dumps(result))
                    self.assertNotIn("https://", json.dumps(result))
                    self.assertEqual(server.account_state(account)["next_at"], self.clock.return_value + 300)
                    if cached:
                        self.assertEqual(result["five_hour"], good["five_hour"])
                    calls = self.subprocess.call_count
                    self.clock.return_value += 299
                    server.fetch_registered_account(account, force=True)
                    self.assertEqual(self.subprocess.call_count, calls)

    def test_gemini_group_selection_validation_clamping_and_home_identity(self):
        data = json.loads(json.dumps(GEMINI_USAGE))
        group = data["command"]["data"]["groups"][0]
        group["name"] = "Renamed group"
        group["buckets"][0]["remaining_fraction"] = -0.1
        group["buckets"][1]["remaining_fraction"] = 1.1
        result = server.gemini_live_snapshot(data)
        self.assertEqual(result["seven_day"]["utilization"], 100)
        self.assertEqual(result["seven_day"]["status"], "rejected")
        self.assertEqual(result["five_hour"]["utilization"], 0)
        group.pop("name")
        self.assertIsNotNone(server.gemini_live_snapshot(data)["five_hour"])
        group["name"] = "Gemini Models"
        for bucket in group["buckets"]:
            bucket["id"] = "future-bucket"
        self.assertIsNotNone(server.gemini_live_snapshot(data)["five_hour"])
        for value in (True, None, "nan", "inf", "bad"):
            group["buckets"][1]["remaining_fraction"] = value
            self.assertIsNone(server.gemini_live_snapshot(data)["five_hour"])
        account = self.gemini()
        self.fake_agy()
        server.fetch_registered_account(account)
        other = self.home / "other-gemini-home"
        other.mkdir()
        account["_home"] = str(other)
        result = server.fetch_registered_account(account)
        self.assertEqual(result["state"], "token_rejected")
        self.assertIsNone(result["five_hour"])
        self.assertEqual(server.account_state(account)["identity"], ("gemini", str(other)))

    def test_codex_registry_order_quotes_homes_and_public_fields(self):
        self.token("pho")
        self.codex_env.write_text(
            '# logins\nexport CODEX_BRIDGE_ACCOUNTS="pro:~/.codex,edu:~/edu,pro:/ignored,sk-ant-bad:/bad"\n'
            'CODEX_BRIDGE_MANUAL_ACCOUNTS=edu\n')
        accounts = server.account_registry()
        self.assertEqual([a["id"] for a in accounts], ["pho", "codex-pro", "codex-edu"])
        self.assertEqual(accounts[0]["provider"], "claude")
        self.assertEqual(accounts[1], {"id": "codex-pro", "label": "pro", "provider": "codex",
                                      "source": "codex", "machine_login": False, "expires_at": None,
                                      "email": None, "plan": None, "_home": str(self.home / ".codex"), "origin": "envoy", "removable": True, "use_mode": "automatic"})
        self.assertEqual(accounts[2]["_home"], str(self.home / "edu"))
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS='edu:~,pro:/fixture/pro'\n")
        self.assertEqual([a["_home"] for a in server.codex_registry()], [str(self.home), "/fixture/pro"])

    def test_codex_registry_fallback_only_for_existing_default_home(self):
        self.assertEqual(server.codex_registry(), [])
        (self.home / ".codex").mkdir()
        self.assertEqual(server.codex_registry()[0]["id"], "codex-codex")
        self.codex_env.write_text("CODEX_BRIDGE_MANUAL_ACCOUNTS=edu\n")
        self.assertEqual(server.codex_registry()[0]["_home"], str(self.home / ".codex"))
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=\n")
        self.assertEqual(server.codex_registry(), [])

    def test_codex_env_default_uses_patched_home_and_override_is_literal(self):
        default = self.home / ".config/codex-bridge/env"
        default.parent.mkdir(parents=True)
        default.write_text("CODEX_BRIDGE_ACCOUNTS=edu:~/edu\n")
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_CODEX_ENV", None)
            self.assertEqual(server.codex_registry()[0]["id"], "codex-edu")
        with patch.dict(os.environ, {"CLAUDE_USAGE_CODEX_ENV": "~/codex-env"}):
            with patch.object(Path, "read_text", side_effect=FileNotFoundError) as read:
                self.assertEqual(server.codex_registry(), [])
                self.assertEqual(read.call_count, 1)

    def test_codex_weekly_only_live_maps_public_schema(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            result = server.fetch_registered_account(account)
        read.assert_called_once_with(account["_home"])
        self.assertEqual(set(result), PUBLIC_KEYS)
        self.assertIsNone(result["five_hour"])
        self.assertIsNone(result["limits"])
        self.assertEqual(result["seven_day"], {"utilization": 12.0, "resets_at": "2026-10-24T23:10:21Z",
                                                "status": "allowed"})
        self.assertEqual((result["email"], result["plan"], result["provider"], result["as_of"],
                          result["quota_source"], result["state"]),
                         ("pro@example.com", "pro lite", "codex", 10000, "live", "ok"))

    def test_codex_edu_maps_windows_by_duration_and_identity_is_cached(self):
        account = self.codex("edu")
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live("edu@example.com", "edu", True)) as read:
            result = server.fetch_registered_account(account)
            self.clock.return_value += 299
            cached = server.fetch_registered_account(server.account_registry()[0])
        self.assertEqual(read.call_count, 1)
        self.assertEqual(cached, result)
        self.assertEqual(result["five_hour"]["utilization"], 1)
        self.assertEqual(result["seven_day"]["utilization"], 0)
        self.assertEqual(result["plan"], "edu")
        self.assertEqual(server.account_state(account)["identity"], ("codex", account["_home"]))

    def test_codex_plan_map(self):
        for raw, expected in (("prolite", "pro lite"), ("promax", "pro max"), ("edu_plus", "edu plus"),
                              ("edu_pro", "edu pro"), ("edu", "edu"), ("future_plan", "future plan"),
                              ("unknown", None), (None, None), ("sk-ant-fixture", None)):
            with self.subTest(plan=raw):
                self.assertEqual(server.codex_plan(raw), expected)

    def test_claude_public_freshness_and_quota_sources(self):
        account = self.token()
        self.probe_response()
        result = server.fetch_registered_account(account)
        self.assertEqual((result["provider"], result["quota_source"], result["as_of"]),
                         ("claude", "probe", result["fetched_at"]))
        account.update(source="keychain", _credential="fixture-login")
        with patch.object(server, "official_usage", return_value={"five_hour": {"utilization": 20}, "seven_day": None}):
            result = server.fetch_registered_account(account)
        self.assertEqual((result["provider"], result["quota_source"], result["as_of"]),
                         ("claude", "official", result["fetched_at"]))

    def test_codex_limit_selection_validation_and_missing_windows(self):
        _, result = self.codex_live()
        result["rateLimits"] = {"limitId": "premium", "primary": {"usedPercent": 88, "windowDurationMins": 300}}
        self.assertEqual(server.codex_live_snapshot(result)["seven_day"]["utilization"], 12)
        result.pop("rateLimitsByLimitId")
        self.assertIsNone(server.codex_live_snapshot(result)["five_hour"])
        result["rateLimits"]["limitId"] = None
        self.assertEqual(server.codex_live_snapshot(result)["five_hour"]["utilization"], 88)
        for value in (True, -1, 101, "nan", "inf", "bad"):
            with self.subTest(value=value):
                self.assertIsNone(server.codex_windows({"primary": {"usedPercent": value, "windowDurationMins": 300}})["five_hour"])
        data = server.codex_windows({"primary": {"usedPercent": 100, "windowDurationMins": 10080, "resetsAt": "bad"},
                                     "secondary": {"usedPercent": 10, "windowDurationMins": 60}})
        self.assertIsNone(data["five_hour"])
        self.assertEqual(data["seven_day"], {"utilization": 100, "resets_at": None, "status": "rejected"})

    def test_codex_ttl_and_guarded_refresh_route(self):
        account = self.codex()
        headers = {"Host": "localhost:8737", "X-Widget": "1"}
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            server.fetch_registered_account(account)
            self.clock.return_value += 59
            server.fetch_registered_account(account)
            self.request("POST", "/api/refresh?account=codex-pro", headers)
            self.assertEqual(read.call_count, 1)
            self.clock.return_value += 1
            code, body = self.request("POST", "/api/refresh?account=codex-pro", headers)
            self.assertEqual(code, 200)
            self.assertEqual(json.loads(body)["quota_source"], "live")
            self.assertEqual(read.call_count, 2)
            self.clock.return_value += 299
            server.fetch_registered_account(account)
            self.assertEqual(read.call_count, 2)
            self.clock.return_value += 1
            server.fetch_registered_account(account)
            self.assertEqual(read.call_count, 3)

    def test_codex_interval_minimum_and_invalid_configuration(self):
        account = self.codex()
        with patch.dict(os.environ, {"CLAUDE_USAGE_CODEX_SECONDS": "1"}):
            self.assertEqual(server.codex_seconds(), 60)
            with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
                server.fetch_registered_account(account)
                self.clock.return_value += 59
                server.fetch_registered_account(account)
                self.assertEqual(read.call_count, 1)
                self.clock.return_value += 1
                server.fetch_registered_account(account)
                self.assertEqual(read.call_count, 2)
        with patch.dict(os.environ, {"CLAUDE_USAGE_CODEX_SECONDS": "bad"}):
            self.assertEqual(server.codex_seconds(), 300)

    def test_codex_signed_out_clears_live_and_never_serves_rollout(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            server.fetch_registered_account(account)
            self.rollout(account, as_of=10301)
            self.clock.return_value += 300
            read.side_effect = server.SignedOut()
            result = server.fetch_registered_account(account)
            self.assertEqual(result["state"], "token_rejected")
            self.assertIsNone(result["five_hour"])
            self.assertIsNone(result["seven_day"])
            self.assertIsNone(result["as_of"])
            self.clock.return_value += 299
            self.assertEqual(server.fetch_registered_account(account, force=True)["state"], "token_rejected")
            self.assertEqual(read.call_count, 2)

    def test_codex_live_failure_uses_rollout_timestamp_and_expires_windows(self):
        account = self.codex()
        self.rollout(account, as_of=9900.25, reset=9999)
        with patch.object(server, "codex_app_server_read", side_effect=OSError("offline")) as read:
            result = server.fetch_registered_account(account)
            self.assertEqual(result["state"], "stale")
            self.assertEqual(result["quota_source"], "rollout")
            self.assertEqual(result["as_of"], 9900.25)
            self.assertEqual(result["five_hour"], {"utilization": 0, "resets_at": None, "status": "allowed"})
            self.assertEqual(result["seven_day"]["utilization"], 8)
            self.clock.return_value += 299
            server.fetch_registered_account(account, force=True)
            self.assertEqual(read.call_count, 1)
            self.clock.return_value += 1
            server.fetch_registered_account(account)
            self.assertEqual(read.call_count, 2)

    def test_codex_newer_rollout_overlays_live_on_every_fetch(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            self.assertEqual(server.fetch_registered_account(account)["quota_source"], "live")
            self.clock.return_value += 20
            self.rollout(account, as_of=10010)
            result = server.fetch_registered_account(account)
            self.assertEqual(result["state"], "ok")
            self.assertEqual(result["quota_source"], "rollout")
            self.assertEqual(result["as_of"], 10010)
            self.assertEqual(result["five_hour"]["utilization"], 34)
            self.assertEqual(result["email"], "pro@example.com")
            self.assertEqual(read.call_count, 1)

    def test_codex_older_rollout_does_not_replace_live_but_covers_failure(self):
        account = self.codex()
        self.rollout(account)
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            self.assertEqual(server.fetch_registered_account(account)["quota_source"], "live")
            self.clock.return_value += 300
            read.side_effect = OSError("offline")
            result = server.fetch_registered_account(account)
            self.assertEqual((result["quota_source"], result["state"]), ("rollout", "stale"))

    def test_codex_no_rollout_retains_old_snapshot_or_reports_error(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", side_effect=OSError("offline")) as read:
            self.assertEqual(server.fetch_registered_account(account)["state"], "error")
            self.clock.return_value += 299
            server.fetch_registered_account(account, force=True)
            self.assertEqual(read.call_count, 1)
            self.clock.return_value += 1
            read.side_effect = None
            read.return_value = self.codex_live()
            good = server.fetch_registered_account(account)
            self.clock.return_value += 300
            read.side_effect = OSError("offline")
            stale = server.fetch_registered_account(account)
            self.assertEqual(stale["state"], "stale")
            self.assertEqual(stale["as_of"], good["as_of"])
            self.assertEqual(stale["seven_day"], good["seven_day"])

    def test_codex_rollout_cache_uses_path_mtime_size_and_whole_tree(self):
        account = self.codex()
        first = self.rollout(account)
        second = self.rollout(account, as_of=9950, used=56, name="rollout-other.jsonl")
        os.utime(first, (200, 200)); os.utime(second, (100, 100))
        original_open = Path.open
        reads = []
        def tracked(path, *args, **kwargs):
            if path.name.startswith("rollout-"):
                reads.append(path)
            return original_open(path, *args, **kwargs)
        with patch.object(Path, "open", tracked), patch.object(server, "codex_app_server_read", side_effect=OSError):
            self.assertEqual(server.fetch_registered_account(account)["five_hour"]["utilization"], 34)
            server.fetch_registered_account(account)
            self.assertEqual(reads, [first])
            os.utime(second, (300, 300))
            self.assertEqual(server.fetch_registered_account(account)["five_hour"]["utilization"], 56)
            self.assertEqual(reads, [first, second])
            with original_open(second, "a") as file:
                file.write("broken\n")
            server.fetch_registered_account(account)
            self.assertEqual(reads, [first, second, second])

    def test_codex_rollout_tail_ignores_partial_invalid_and_other_limits(self):
        account = self.codex()
        path = self.rollout(account)
        event = path.read_text()
        other = json.loads(event)
        other["payload"]["rate_limits"]["limit_id"] = "premium"
        path.write_text("x" * (256 * 1024) + "\n" + event + "{broken\n" + json.dumps(other) + "\n")
        with patch.object(server, "codex_app_server_read", side_effect=OSError):
            self.assertEqual(server.fetch_registered_account(account)["five_hour"]["utilization"], 34)

    def test_codex_rollout_expiry_is_recomputed_without_rereading_file(self):
        account = self.codex()
        self.rollout(account, reset=10010)
        with patch.object(server, "codex_app_server_read", side_effect=OSError):
            self.assertEqual(server.fetch_registered_account(account)["five_hour"]["utilization"], 34)
            self.clock.return_value += 11
            result = server.fetch_registered_account(account)
            self.assertEqual(result["five_hour"]["utilization"], 0)
            self.assertIsNone(result["five_hour"]["resets_at"])

    def test_codex_email_change_drops_snapshot_before_mapping_new_usage(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            server.fetch_registered_account(account)
            self.clock.return_value += 300
            read.return_value = self.codex_live("changed@example.com", "edu")
            with patch.object(server, "codex_live_snapshot", side_effect=ValueError("bad usage")):
                result = server.fetch_registered_account(account)
            self.assertEqual(result["state"], "error")
            self.assertIsNone(result["seven_day"])
            self.assertEqual(result["email"], "changed@example.com")
            self.assertIsNone(server.account_state(account)["snapshot"])

    def test_codex_home_change_drops_identity_snapshot(self):
        account = self.codex()
        with patch.object(server, "codex_app_server_read", return_value=self.codex_live()) as read:
            server.fetch_registered_account(account)
            account["_home"] = str(self.home / "replacement-home")
            read.side_effect = OSError("offline")
            result = server.fetch_registered_account(account)
            self.assertEqual(result["state"], "error")
            self.assertIsNone(result["email"])
            self.assertIsNone(result["seven_day"])

    def test_codex_auth_file_is_never_opened_and_private_fields_never_escape(self):
        account = self.codex()
        (Path(account["_home"]) / "auth.json").write_text("fixture-secret-token")
        original_open, original_path_open = builtins.open, Path.open
        original_text, original_bytes = Path.read_text, Path.read_bytes
        blocked = []
        def guard(path):
            if not isinstance(path, int) and Path(path).name == "auth.json":
                blocked.append(str(path))
                raise AssertionError("credential file opened")
        def guarded_open(path, *args, **kwargs):
            guard(path)
            return original_open(path, *args, **kwargs)
        def guarded_path_open(path, *args, **kwargs):
            guard(path)
            return original_path_open(path, *args, **kwargs)
        def guarded_text(path, *args, **kwargs):
            guard(path)
            return original_text(path, *args, **kwargs)
        def guarded_bytes(path, *args, **kwargs):
            guard(path)
            return original_bytes(path, *args, **kwargs)
        with patch("builtins.open", guarded_open), patch.object(Path, "open", guarded_path_open), \
                patch.object(Path, "read_text", guarded_text), patch.object(Path, "read_bytes", guarded_bytes), \
                patch.object(server, "codex_app_server_read", return_value=self.codex_live()):
            self.assertEqual(server.account_registry()[0]["id"], "codex-pro")
            code, body = self.request("GET", "/api/accounts")
        self.assertEqual(code, 200)
        self.assertEqual(blocked, [])
        self.assertEqual(set(json.loads(body)["accounts"][0]), PUBLIC_KEYS)
        for secret in (b"fixture-secret-token", b"fixture-account-id", b"fixture-reset-id", b"fixture-credits",
                       b"fixture-routing", b"fixture-upsell", b"_home", b"auth.json"):
            self.assertNotIn(secret, body)

    def test_codex_real_subprocess_fake_protocol_and_environment(self):
        body = '''import json, os, sys
assert sys.argv[1:] == ["app-server"]
assert "OPENAI_API_KEY" not in os.environ and "CODEX_API_KEY" not in os.environ
def receive():
    return json.loads(sys.stdin.readline())
def send(value):
    print(json.dumps(value), flush=True)
initialize = receive()
assert initialize == {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
    "clientInfo": {"name": "claude-usage-widget", "version": "3.9.1"}}}
send({"method": "configWarning", "params": {}})
send({"id": 1, "result": {}})
assert receive() == {"jsonrpc": "2.0", "method": "initialized"}
assert receive() == {"jsonrpc": "2.0", "id": 2, "method": "account/read", "params": {}}
assert receive() == {"jsonrpc": "2.0", "id": 3, "method": "account/rateLimits/read"}
# Multiple lines in one write catch buffered-read/select deadlocks.
sys.stdout.write(json.dumps({"id": 3, "result": {"home": os.environ["CODEX_HOME"], "path": os.environ["PATH"]}}) + "\\n" +
                 json.dumps({"method": "account/updated", "params": {}}) + "\\n" +
                 json.dumps({"id": 2, "result": {"account": {"email": "fake@example.com"}}}) + "\\n")
sys.stdout.flush()
sys.stdin.read()
'''
        home = self.home / "fixture-home"
        with self.fake_codex(body), patch.dict(os.environ, {"OPENAI_API_KEY": "fixture-key", "CODEX_API_KEY": "fixture-key"}), \
                patch.object(server.subprocess, "Popen", side_effect=self.real_popen) as launch:
            account, limits = server.codex_app_server_read(home, timeout=10)
            self.assertEqual(os.environ["OPENAI_API_KEY"], "fixture-key")
            self.assertEqual(os.environ["CODEX_API_KEY"], "fixture-key")
        self.assertEqual(account["account"]["email"], "fake@example.com")
        self.assertEqual(limits["home"], str(home))
        self.assertTrue(limits["path"].startswith(os.pathsep.join([
            str(self.home), str(self.home / ".local/bin"), "/opt/homebrew/bin", "/usr/local/bin"])))
        self.assertTrue(launch.call_args.kwargs["start_new_session"])
        self.assertEqual(launch.call_args.kwargs["stderr"], subprocess.DEVNULL)

    def test_codex_real_subprocess_timeout_reaps_child_with_frozen_wall_clock(self):
        children = []
        def launch(*args, **kwargs):
            process = self.real_popen(*args, **kwargs)
            children.append(process)
            return process
        with self.fake_codex('import time\ntime.sleep(30)\n'), patch.object(server.subprocess, "Popen", side_effect=launch):
            start = time.monotonic()
            with self.assertRaises(TimeoutError):
                server.codex_app_server_read(self.home, timeout=10)
            elapsed = time.monotonic() - start
            self.assertGreaterEqual(elapsed, 9)
            self.assertLess(elapsed, 15)
        self.assertEqual(len(children), 1)
        self.assertIsNotNone(children[0].poll())
        self.assertTrue(children[0].stdin.closed)
        self.assertTrue(children[0].stdout.closed)
        with self.assertRaises(ProcessLookupError):
            os.kill(children[0].pid, 0)

    def test_codex_real_subprocess_signed_out_rpc_error_and_malformed_json(self):
        responses = (({"id": 2, "result": {"account": None}}, server.SignedOut),
                     ({"id": 2, "error": {"code": -1}}, server.SignedOut),
                     ({"id": 3, "error": {"code": -1}}, RuntimeError),
                     ("malformed", ValueError))
        for response, exception in responses:
            with self.subTest(response=response):
                body = ('import sys\nsys.stdin.readline()\nprint(\'{"id":1,"result":{}}\', flush=True)\n'
                        'for _ in range(3): sys.stdin.readline()\n'
                        'print(' + repr(response if isinstance(response, str) else json.dumps(response)) + ', flush=True)\n')
                with self.fake_codex(body), patch.object(server.subprocess, "Popen", side_effect=self.real_popen):
                    with self.assertRaises(exception):
                        server.codex_app_server_read(self.home, timeout=10)

    def test_codex_binary_search_precedence_and_missing_binary(self):
        local = self.home / ".local/bin/codex"
        local.parent.mkdir(parents=True)
        local.write_text("#!/bin/sh\nexit 1\n")
        local.chmod(0o700)
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_CODEX_BIN", None)
            with self.assertRaisesRegex(AssertionError, "real codex forbidden"):
                server.codex_app_server_read(self.home)
            self.assertEqual(self.popen.call_args.args[0], [str(local), "app-server"])
            with patch.object(os, "access", return_value=False), patch.object(server.shutil, "which", return_value=None) as which:
                with self.assertRaises(FileNotFoundError):
                    server.codex_app_server_read(self.home)
                self.assertIn("/opt/homebrew/bin", which.call_args.kwargs["path"])

    def test_legacy_usage_fetch_shape_cache_and_signed_out_unchanged(self):
        self.assertEqual(server.fetch_usage()["logged_in"], False)
        self.login()
        raw = {"five_hour": {"utilization": 15, "resets_at": None}, "seven_day": None, "limits": None}
        self.urlopen.side_effect = lambda *a, **k: Response(raw)
        result = server.fetch_usage()
        self.assertEqual(result["five_hour"], raw["five_hour"])
        self.assertEqual(set(result), {"five_hour", "seven_day", "limits", "fetched_at", "logged_in", "account_key"})
        calls = self.urlopen.call_count
        self.assertEqual(server.fetch_usage(), result)
        self.assertEqual(self.urlopen.call_count, calls)

    def test_legacy_get_routes_and_html_unchanged(self):
        usage = {"five_hour": None, "seven_day": None, "limits": None, "logged_in": False}
        with patch.object(server, "fetch_usage", return_value=usage), patch.object(server, "fetch_account", return_value={"logged_in": False}):
            self.assertEqual(json.loads(self.request("GET", "/api/usage")[1]), usage)
            self.assertEqual(json.loads(self.request("GET", "/api/account")[1]), {"logged_in": False})
        self.assertEqual(self.request("GET", "/api/ping"), (200, b'{"ok":true,"version":"3.9.1"}'))
        for path in ("/", "/index.html"):
            code, body = self.request("GET", path)
            self.assertEqual(code, 200)
            self.assertEqual(body, (server.DIR / "widget.html").read_bytes())
        self.assertEqual(self.request("GET", "/missing")[0], 404)

    def test_legacy_auth_guards_dry_runs_and_no_subprocess(self):
        with patch.object(server, "claude_command", return_value="/fixture/claude"):
            for path in ("/api/login", "/api/logout"):
                self.assertEqual(self.request("POST", path)[0], 403)
                for query in ("?dry=1", "?dry=1&dry=1", "?dry=&x=y"):
                    code, body = self.request("POST", path + query, {"Host": "localhost:8737", "X-Widget": "1"})
                    self.assertEqual(code, 200)
                    self.assertTrue(json.loads(body)["dry"])
            self.subprocess.assert_not_called()

    def test_legacy_login_logout_call_only_mocked_subprocess(self):
        self.subprocess.side_effect = None
        self.subprocess.return_value = subprocess.CompletedProcess([], 0)
        headers = {"Host": "127.0.0.1:8737", "X-Widget": "1"}
        with patch.object(server, "claude_command", return_value="/fixture/claude"):
            for path in ("/api/login", "/api/logout"):
                code, body = self.request("POST", path, headers)
                self.assertEqual(code, 200)
                self.assertTrue(json.loads(body)["ok"])
        self.assertEqual(self.subprocess.call_count, 2)

    def test_quit_rejects_missing_widget_origin_and_bad_host(self):
        headers = (
            {"Host": "localhost:8737"},
            {"Host": "localhost:8737", "X-Widget": "1", "Origin": "http://localhost"},
            {"Host": "example.com:8737", "X-Widget": "1"},
        )
        with patch.object(server.threading, "Thread") as thread:
            for header in headers:
                with self.subTest(header=header):
                    code, body = self.request("POST", "/api/quit", header)
                    self.assertEqual(code, 403)
                    self.assertEqual(json.loads(body), {"ok": False, "error": "forbidden"})
            thread.assert_not_called()

    def test_quit_replies_ok_and_shuts_down_on_background_thread(self):
        from unittest.mock import Mock
        httpd = Mock()
        called = threading.Event()
        shutdown_threads = []
        def shutdown():
            shutdown_threads.append(threading.current_thread())
            called.set()
        httpd.shutdown.side_effect = shutdown
        with patch.object(server.Handler, "server", httpd, create=True):
            code, body = self.request("POST", "/api/quit", {"Host": "127.0.0.1:8737", "X-Widget": "1"})
            self.assertEqual((code, body), (200, b'{"ok":true}'))
            self.assertTrue(called.wait(timeout=2))
        httpd.shutdown.assert_called_once_with()
        self.assertIsNot(shutdown_threads[0], threading.current_thread())


class AccountTests(unittest.TestCase):
    enter = ServerTests.enter
    post_json = ServerTests.post_json
    token = ServerTests.token
    secret = "sk-ant-oat01-" + "synthetic_" * 10
    code = "fixture-pasted-code"
    headers = {"Host": "localhost", "X-Widget": "1"}

    def setUp(self):
        ServerTests.setUp(self)
        self.app = self.home / "app"
        self.addCleanup(server.shutil.rmtree, self.home)
        self.enter(patch.dict(os.environ, {"CLAUDE_USAGE_CLAUDE_BIN": str(self.home / "missing-claude")}))
        self.enter(patch.object(server, "_signins", {}))
        self.verify = self.enter(patch.object(server._credits_opener, "open", side_effect=lambda *args, **kw: Response()))
        self.deliveries = []
        self.now = 0
        self.delivery = server.SyncDelivery(self.transport, lambda: self.now)
        self.enter(patch.object(server, "sync_delivery", self.delivery))
        self.schedule = self.enter(patch.object(self.delivery, "start"))
        self.timer = self.enter(patch.object(server.threading, "Timer"))
        self.messages = []
        # Trace exception messages even when a worker catches the exception and
        # replaces it with a public error. Include the HTTP thread and CLI workers.
        def record(frame, event, arg):
            if frame.f_globals is not vars(server):
                return None
            if event == "exception":
                self.messages.append(str(arg[1]))
            frame.f_trace_lines = False
            return record
        self.addCleanup(sys.settrace, sys.gettrace())
        self.addCleanup(threading.settrace, getattr(threading, "gettrace", lambda: None)())
        sys.settrace(record)
        threading.settrace(record)
        self.children = []
        self.printed = self.enter(patch("builtins.print", side_effect=self.record_print))
        self.addCleanup(self.check_private)
        self.addCleanup(self.finish)

    def finish(self):
        server.shutdown_signins()
        for session in server._signins.values():
            if hasattr(session, "thread"):
                session.thread.join(3)
                self.assertFalse(session.thread.is_alive())
        for child in self.children:
            self.assertIsNotNone(child.poll())

    def record_print(self, *args, **kwargs):
        self.messages.append(str(args))
        self.fail("Server printed during an account operation")

    def check_private(self):
        self.printed.assert_not_called()
        for message in self.messages:
            for value in (self.secret, self.code, "private-gemini-token", "private-codex-token"):
                self.assertNotIn(value, message)

    def request(self, method, path, headers=None, body=b""):
        status, data = ServerTests.request(self, method, path, headers, body)
        self.messages.append(data.decode())
        if "/signin" not in path:
            self.assertNotIn(b"https://login.invalid/", data)
        return status, data

    def get(self, route):
        status, data = self.request("GET", "/api/accounts/" + route, self.headers)
        self.assertEqual(status, 200, data)
        return json.loads(data)

    def post(self, route, **update):
        status, data = self.post_json("/api/accounts/" + route, update)
        self.assertEqual(status, 200, data)
        self.assertTrue(data["ok"])
        return data

    def failure(self, route, **update):
        status, data = self.post_json("/api/accounts/" + route, update)
        self.assertIn(status, (400, 404, 409))
        self.assertEqual(data, {"ok": False, "error": data["error"]})
        return data["error"]

    def transport(self, host, payload):
        self.assertFalse(server._app_accounts_lock.locked())
        self.assertNotIn(str(self.home), json.dumps(payload))
        self.assertNotRegex(json.dumps(payload), r'"\s*:\s*"/')
        self.deliveries.append((host, payload))
        return {"ok": True}

    def invariant(self, provider):
        prefix = provider.upper() + "_BRIDGE_"
        values = server.bridge_values(provider)
        labels = {item.split(":")[0] for item in values.get(prefix + "ACCOUNTS", "").split(",") if item}
        manual = set(filter(None, values.get(prefix + "MANUAL_ACCOUNTS", "").split(",")))
        self.assertFalse(manual - labels)
        if labels:
            self.assertTrue(labels - manual)
        else:
            self.assertNotIn(prefix + "MANUAL_ACCOUNTS", values)
            self.assertNotIn(prefix + "ACCOUNTS", values)
        return labels, manual

    def test_env_invariant_every_edit_and_byte_preservation(self):
        self.token("one")
        prefix = b"# heading\r\nUNRELATED=$(false)  \xff\r\n"
        tail = b"# keep me\r\nexport OTHER='value # data'  \r\n"
        original = (prefix + b'  export CLAUDE_BRIDGE_ACCOUNTS = "one:~/accounts/one.token"  \r\n'
                    + b"export CLAUDE_BRIDGE_MANUAL_ACCOUNTS='missing'\r\n" + tail)
        self.envfile.write_bytes(original)
        # Invalid bytes in unrelated settings must survive a surgical rewrite.
        account = self.post("add", provider="claude", label="Team One", token=self.secret)["account"]
        self.assertEqual((account["id"], account["label"], account["origin"]), ("Team-One", "Team-One", "envoy"))
        self.assertEqual(self.invariant("claude"), ({"one", "Team-One"}, {"Team-One"}))
        edited = self.envfile.read_bytes()
        self.assertTrue(edited.startswith(prefix + b'  export CLAUDE_BRIDGE_ACCOUNTS = "one:~/accounts/one.token,Team-One:'))
        self.assertTrue(edited.endswith(b'"  \r\n' + b"export CLAUDE_BRIDGE_MANUAL_ACCOUNTS='Team-One'\r\n" + tail))
        backup, = self.home.glob("env.bak-????-??-??")
        for path in (self.envfile, backup, self.directory / "Team-One.token"):
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        for route, args in (("remove", {}), ("use", {"mode": "manual"})):
            self.assertEqual(self.failure(route, id="one", **args), "Set another account to Automatic first.")
            self.assertEqual(self.envfile.read_bytes(), edited)
        self.post("use", id="Team-One", mode="automatic")
        self.assertEqual(self.invariant("claude")[1], set())
        self.post("use", id="one", mode="manual")
        self.assertEqual(self.invariant("claude")[1], {"one"})
        archive = self.post("remove", id="one")["archive"]
        self.assertEqual(self.invariant("claude"), ({"Team-One"}, set()))
        folder = self.app / "removed" / archive
        self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
        self.assertEqual((folder / "manifest.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads((folder / "one.json").read_text())["label"], "one")
        self.assertFalse((self.directory / "one.token").exists())
        self.assertEqual(self.get("removed")["removed"], [
            {"provider": "claude", "label": "one", "archive": archive, "removed_at": server.account_timestamp()}])
        self.post("restore", archive=archive)
        self.assertEqual(self.invariant("claude")[1], {"one"})
        self.assertTrue((self.directory / "one.json").exists())
        self.assertEqual(self.get("removed"), {"removed": []})
        self.post("remove", id="one")
        self.assertEqual(self.failure("use", id="Team-One", mode="manual"), server.LAST_AUTOMATIC)
        only = self.post("remove", id="Team-One")["archive"]
        self.invariant("claude")
        self.assertEqual(self.envfile.read_bytes(), prefix + tail)
        self.post("restore", archive=only)
        self.assertEqual(self.invariant("claude"), ({"Team-One"}, set()))
        self.assertEqual(backup.read_bytes(), original)
        self.assertEqual((self.directory / "Team-One.token").read_text(), self.secret)

    def test_provider_lists_restore_every_path_model_and_date(self):
        for provider, env, settings in (
                ("codex", self.codex_env, "export CODEX_BRIDGE_ACCOUNT_PATHS='b:~/a|~/b;a:~/x;b:/fixture'\n"),
                ("gemini", self.gemini_env, 'GEMINI_BRIDGE_ACCOUNT_MODELS="a:one;b:two|three"\n'
                                          "GEMINI_BRIDGE_PLAN_ENDS=b:2027-01-01,a:2027-02-02\n")):
            key = provider.upper() + "_BRIDGE_"
            original = key + "ACCOUNTS=a:~/a,b:~/b\n" + key + "MANUAL_ACCOUNTS=b\n" + settings
            env.write_text(original)
            self.assertEqual(self.failure("remove", id=provider + "-a"), server.LAST_AUTOMATIC)
            archive = self.post("remove", id=provider + "-b")["archive"]
            self.assertNotIn("b:", env.read_text())
            self.assertEqual(self.invariant(provider), ({"a"}, set()))
            manifest = json.loads((self.app / "removed" / archive / "manifest.json").read_text())
            self.assertEqual((manifest["position"], manifest["home"], manifest["use_mode"]),
                             (1, str(self.home / "b"), "manual"))
            self.post("restore", archive=archive)
            self.assertEqual(env.read_text(), original)
            self.assertEqual(self.invariant(provider), ({"a", "b"}, {"b"}))

    def test_remove_and_restore_roll_back_on_env_failure(self):
        self.token("one")
        self.envfile.write_text("CLAUDE_BRIDGE_ACCOUNTS=one:~/accounts/one.token\n")
        original = {p: p.read_bytes() for p in self.directory.iterdir()}
        real_replace = os.replace

        def fail(source, target):
            if target == self.envfile:
                raise OSError("private failure")
            real_replace(source, target)
        with patch.object(os, "replace", fail):
            self.failure("remove", id="one")
        self.assertEqual({p: p.read_bytes() for p in self.directory.iterdir()}, original)
        self.assertEqual(self.get("removed")["removed"], [])
        archive = self.post("remove", id="one")["archive"]
        with patch.object(os, "replace", fail):
            self.failure("restore", archive=archive)
        self.assertEqual(self.get("removed")["removed"][0]["archive"], archive)
        self.assertFalse(list(self.directory.iterdir()))
        self.post("add", provider="claude", label="One", token=self.secret)
        self.failure("restore", archive=archive)
        self.assertTrue((self.app / "removed" / archive / "one.token").exists())

    def test_setup_guards_body_limits_and_order(self):
        for route in ("setup", "signin?id=no"):
            for headers in ({"Host": "localhost"}, dict(self.headers, Origin="https://invalid.example"),
                            dict(self.headers, Host="example.invalid")):
                self.assertEqual(self.request("GET", "/api/accounts/" + route, headers)[0], 403)
        for route in ("use", "restore", "order", "sync/apply", "sync/hosts", "signin", "signin/code",
                      "signin/confirm", "signin/cancel"):
            self.assertEqual(self.post_json("/api/accounts/" + route, {}, {"Host": "localhost"})[0], 403)
            self.assertEqual(self.failure(route, data="x" * (65536 if route == "sync/apply" else 4096)), "invalid body")
        self.post("sync/apply", action="remove", provider="claude", label="missing", padding="x" * 5000)
        self.token("one")
        self.token("two")
        self.envfile.write_text('CLAUDE_BRIDGE_ACCOUNTS="one:~/accounts/one.token,two:~/accounts/two.token"\n'
                                "CLAUDE_USAGE_ACCOUNT_ORDER=two,one\n")
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=a:~/a,b:~/b\n")
        self.assertEqual(self.get("setup"), {"providers": {
            "claude": {"available": False, "store": "envoy"}, "codex": {"available": False, "store": "envoy"},
            "gemini": {"available": False, "store": "app"}}, "sync": {"hosts": []}})
        before = self.envfile.read_bytes()
        self.post("order", ids=["codex-b", "one", "codex-a", "missing", "two"])
        self.assertEqual(self.envfile.read_bytes(), before)
        self.post("add", provider="claude", label="three", token=self.secret)
        self.assertEqual([a["id"] for a in server.account_registry()], ["one", "two", "three", "codex-b", "codex-a"])
        self.assertNotIn("missing", server.read_app_accounts()["order"])
        self.assertFalse(server.queue_path().exists())
        self.schedule.assert_not_called()


    def fake(self, provider, body):
        path = self.home / provider
        path.write_text("#!" + sys.executable + "\nimport os, sys, json, subprocess, signal\n"
                        "from pathlib import Path\n" + body)
        path.chmod(0o700)
        key = "CLAUDE_USAGE_" + ("AGY" if provider == "agy" else provider.upper() + "_BIN")
        os.environ[key] = str(path)

        def launch(args, **kwargs):
            self.assertIn(Path(args[0]), [self.home / name for name in ("claude", "codex", "agy")])
            self.assertFalse(server._app_accounts_lock.locked())
            self.assertTrue(kwargs["start_new_session"])
            self.messages.append(str(args))
            process = self.real_popen(args, **kwargs)
            self.children.append(process)
            return process
        self.popen.side_effect = launch

    def fake_claude(self, wait=False, reject=False):
        self.fake("claude", r'''
assert not any(k.startswith(("ANTHROPIC", "CLAUDE")) for k in os.environ)
if sys.argv[1:] == ["auth", "status"]:
    print('{"loggedIn":true}')
    sys.exit(0)
assert os.isatty(0) and os.get_terminal_size(0).columns >= 600
assert sys.argv[1:] in (["setup-token"], ["auth", "login"])
assert Path(os.environ["BROWSER"]).stat().st_mode & 0o777 == 0o700
subprocess.run([os.environ["BROWSER"], "https://login.invalid/oauth?code=true&redirect_uri=http://localhost/callback"], check=True)
print("\033[32mhttps://login.invalid/oauth?code=true&redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback\033[0m", flush=True)
''' + ('''assert input("Paste code here if prompted >") == "fixture-pasted-code"\n''' if wait else "") + r'''
if ''' + repr(reject) + r''':
    print("OAuth \033[31merror\033[0m: Request failed with status code 400")
    print("Press Enter to retry.", flush=True)
    signal.pause()
if sys.argv[1] == "setup-token":
    token = "sk-ant-oat01-" + "synthetic_" * 10
    print("\033]0;test\007\033[32m" + token[:50] + "\033[0m\r\n  " + token[50:])
''')

    def fake_codex_signin(self, email="test@example.invalid", busy=False, block=False):
        self.fake("codex", "email = " + repr(email) + "\n" + r'''
import base64
assert sys.argv[1:] == ["app-server"]
home = Path(os.environ["CODEX_HOME"])
assert home.stat().st_mode & 0o777 == 0o700
def receive():
    return json.loads(input())
def send(**fields):
    print(json.dumps(fields), flush=True)
assert receive()["method"] == "initialize"
send(id=1, result={})
assert receive()["method"] == "initialized"
start = receive()
assert start["method"] == "account/login/start" and start["params"] == {"type": "chatgpt"}
''' + ('''send(id=2, error={"message":"address already in use 1455 private-codex-token"})
sys.exit(1)
''' if busy else "") + r'''
send(id=2, result={"loginId":"test-login", "authUrl":"https://login.invalid/codex"})
''' + ('''cancel = receive()
assert cancel["method"] == "account/login/cancel" and cancel["params"] == {"loginId":"test-login"}
(home / "cancelled").write_text("yes")
sys.exit(0)
''' if block else "") + r'''
claims = {"email": email, "https://api.openai.com/auth":{"chatgpt_plan_type":"pro"}}
payload = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
(home / "auth.json").write_text(json.dumps({"tokens":{"id_token":"header." + payload + ".signature",
                                                       "access_token":"private-codex-token"}}))
send(method="account/login/completed", params={"loginId":"test-login", "success":True, "error":None})
sys.stdin.read()
''')

    def fake_gemini(self, block=False, reject=False):
        self.fake("agy", r'''
assert os.isatty(0) and os.environ["SSH_CONNECTION"] and os.environ["SSH_TTY"]
assert os.environ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "1"
home = Path.home()
assert home.stat().st_mode & 0o777 == 0o700
assert input("Select login method") == ""
''' + (r'''
child = subprocess.Popen([sys.executable, "-c", "import signal; signal.pause()"])
(home / "child").write_text(str(child.pid))
''' if block else "") + r'''
print("https://accounts.google.com/o/oauth2/auth?prompt=login", flush=True)
assert input("Code: ") == "fixture-pasted-code"
if ''' + repr(reject) + r''':
    print("Got an error:  token exchange failed: private-gemini-token")
    print("Press any key to go back.", flush=True)
    signal.pause()
token = home / ".gemini/antigravity-cli/antigravity-oauth-token"
token.parent.mkdir(parents=True, exist_ok=True)
token.write_text("private-gemini-token")
signal.pause()
''')

    def begin(self, **update):
        info = self.post("signin", **update)["signin"]
        self.assertEqual(set(info), {"id", "provider", "label", "state", "url", "manual_url", "needs_code",
                                     "account_id", "organization_new", "same_as", "email", "plan", "expires_at", "error"})
        return info["id"]

    def state(self, identifier, expected, manual=False):
        session = server.signin_session(identifier)
        with session.changed:
            session.changed.wait_for(lambda: session.info["state"] in server.FINISHED
                                     or (session.info["state"] == expected and
                                         (not manual or session.info["manual_url"])), timeout=4)
        info = self.get("signin?id=" + identifier)["signin"]
        self.assertEqual(info["state"], expected, info)
        return info

    def test_wrong_pasted_codes_fail_and_stop_waiting_clis(self):
        self.fake_claude(wait=True, reject=True)
        self.fake_gemini(reject=True)
        for provider in ("claude", "gemini"):
            with self.subTest(provider=provider):
                identifier = self.begin(provider=provider, label="team")
                self.state(identifier, "waiting", manual=True)
                start = time.monotonic()
                self.post("signin/code", id=identifier, code=self.code)
                info = self.state(identifier, "failed")
                self.assertLess(time.monotonic() - start, 2)
                self.assertEqual(info["error"], "That code did not work. Try again and copy the whole code.")
                self.assertIsNotNone(self.children[-1].poll())
        self.verify.assert_not_called()
        self.assertEqual(server.file_accounts(), [])

    def test_claude_oauth_error_without_code_fails_immediately(self):
        self.fake_claude(reject=True)
        start = time.monotonic()
        info = self.state(self.begin(provider="claude", label="team"), "failed")
        self.assertLess(time.monotonic() - start, 2)
        self.assertEqual(info["error"], "Sign-in was not completed. Try again.")
        self.assertIsNotNone(self.children[-1].poll())
        self.verify.assert_not_called()

    def test_idle_pty_ticks_do_not_parse_terminal_output(self):
        self.fake_claude(wait=True)
        read = server.Signin.read
        chunks = []
        idle = threading.Event()

        def observe(session, fd):
            chunk = read(session, fd)
            chunks.append(chunk)
            if session.info["state"] == "waiting" and chunk is None:
                idle.set()
            return chunk

        with patch.object(server.Signin, "read", observe), patch.object(
                server, "terminal_text", wraps=server.terminal_text) as parse:
            identifier = self.begin(provider="claude", label="team")
            self.state(identifier, "waiting", manual=True)
            self.assertTrue(idle.wait(2))
            self.post("signin/cancel", id=identifier)
            self.assertEqual(parse.call_count, sum(bool(chunk) for chunk in chunks))

    def test_claude_pty_paste_duplicate_confirm_and_repair(self):
        self.fake_claude(wait=True)
        self.assertTrue(self.get("setup")["providers"]["claude"]["available"])
        identifier = self.begin(provider="claude", label="Team One")
        waiting = self.state(identifier, "waiting", manual=True)
        self.assertIn("localhost", waiting["url"])
        self.assertIn("platform.claude.com", waiting["manual_url"])
        self.assertFalse(waiting["needs_code"])
        self.post("signin/code", id=identifier, code=self.code)
        info = self.state(identifier, "ready")
        self.assertEqual((info["account_id"], info["organization_new"], info["email"]), ("app-team-one", True, None))
        path = self.app / "tokens/app-team-one.token"
        self.assertEqual(path.read_text(), self.secret)
        meta = json.loads(path.with_suffix(".json").read_text())
        self.assertEqual(set(meta), {"label", "org_uuid", "created_at", "expires_at", "email_verified", "created_on"})
        self.assertEqual(meta["expires_at"], info["expires_at"])
        self.assertEqual((server.credit_datetime(meta["expires_at"]) - server.credit_datetime(meta["created_at"])).days, 365)
        request = self.verify.call_args.args[0]
        self.assertEqual(request.full_url, server.MESSAGES_URL)
        self.assertEqual(json.loads(request.data)["max_tokens"], 1)
        self.assertEqual(request.headers["Authorization"], "Bearer " + self.secret)
        self.fake_claude()
        duplicate = self.begin(provider="claude", label="Other")
        self.assertEqual(self.state(duplicate, "duplicate")["same_as"], ["Team One"])
        self.assertFalse((self.app / "tokens/app-other.token").exists())
        self.post("signin/confirm", id=duplicate)
        self.assertEqual(self.state(duplicate, "ready")["account_id"], "app-other")
        self.verify.side_effect = lambda *a, **kw: Response(headers={"anthropic-organization-id": "org-other"})
        wrong = self.begin(account_id="app-team-one")
        self.assertEqual(self.state(wrong, "failed")["error"], server.DIFFERENT_ACCOUNT)
        self.assertEqual(path.read_text(), self.secret)
        self.assertEqual(json.loads(path.with_suffix(".json").read_text()), meta)
        self.verify.side_effect = lambda *a, **kw: Response()
        path.write_text("sk-ant-oat01-previous")
        self.state(self.begin(account_id="app-team-one"), "ready")
        backup, = (self.app / "previous").glob("*/app-team-one.token")
        self.assertEqual(backup.read_text(), "sk-ant-oat01-previous")
        self.assertEqual(path.read_text(), self.secret)
        self.assertNotIn(b"org-pho", self.request("GET", "/api/accounts")[1])

    def test_machine_login_status_and_cli_missing(self):
        for provider, product in (("claude", "Claude Code"), ("codex", "Codex"), ("gemini", "Gemini")):
            info = self.state(self.begin(provider=provider, label="work"), "failed")
            self.assertIn(product, info["error"])
        self.fake_claude()
        self.assertEqual(self.state(self.begin(purpose="this_mac"), "ready")["account_id"], "machine")
        self.assertEqual(self.popen.call_args.args[0][1:], ["auth", "status"])
        self.verify.assert_not_called()

    def test_codex_protocol_links_identity_wrong_account_busy_cancel(self):
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=other:~/other\n")
        base = self.home / ".codex"
        base.mkdir()
        for name in ("rules", "skills", "AGENTS.md", "config.toml"):
            (base / name).touch()
        self.fake_codex_signin()
        info = self.state(self.begin(provider="codex", label="Team One"), "ready")
        self.assertEqual((info["email"], info["plan"], info["account_id"]),
                         ("test@example.invalid", "pro", "codex-Team-One"))
        home = self.app / "codex/Team-One"
        for name in ("rules", "skills", "AGENTS.md", "config.toml"):
            self.assertEqual((home / name).resolve(), (base / name).resolve())
        old = (home / "auth.json").read_bytes()
        self.assertEqual(self.invariant("codex")[1], {"Team-One"})
        self.fake_codex_signin("other@example.invalid")
        self.assertEqual(self.state(self.begin(account_id=info["account_id"]), "failed")["error"], server.DIFFERENT_ACCOUNT)
        self.assertEqual((home / "auth.json").read_bytes(), old)
        self.fake_codex_signin()
        duplicate = self.begin(provider="codex", label="duplicate")
        self.assertEqual(self.state(duplicate, "duplicate")["same_as"], ["Team-One"])
        self.assertFalse((self.app / "codex/duplicate/auth.json").exists())
        self.post("signin/confirm", id=duplicate)
        self.state(duplicate, "ready")
        self.assertEqual((self.app / "codex/duplicate/auth.json").read_bytes(), old)
        self.fake_codex_signin(busy=True)
        self.assertIn("1455", self.state(self.begin(provider="codex", label="busy"), "failed")["error"])
        self.fake_codex_signin(block=True)
        login = self.begin(provider="codex", label="block")
        self.state(login, "waiting")
        self.post("signin/cancel", id=login)
        self.state(login, "cancelled")
        self.assertTrue((self.app / "codex/block/cancelled").exists())
        self.assertIsNotNone(self.children[-1].poll())

    def test_gemini_menu_code_and_envoy_label(self):
        self.gemini_env.write_text("GEMINI_BRIDGE_ACCOUNTS=one:~/one\n")
        self.fake_gemini()
        login = self.begin(provider="gemini", label="Team One.A_B")
        waiting = self.state(login, "waiting")
        self.assertTrue(waiting["needs_code"])
        self.assertIn("accounts.google.com", waiting["manual_url"])
        self.post("signin/code", id=login, code=self.code)
        info = self.state(login, "ready")
        self.assertEqual(info["label"], "team-one-a-b")
        token = self.app / "gemini/team-one-a-b/home" / server.GEMINI_TOKEN
        self.assertEqual(token.read_text(), "private-gemini-token")
        self.assertIsNotNone(self.children[-1].poll())
        self.assertEqual(self.invariant("gemini")[1], {"team-one-a-b"})

    def test_cancel_timeout_supersede_and_shutdown_kill_process_groups(self):
        self.fake_gemini(block=True)
        for action in ("cancel", "timeout", "supersede", "shutdown"):
            with self.subTest(action=action):
                with patch.object(server, "SIGNIN_TIMEOUT", 0.9 if action == "timeout" else 10):
                    identifier = self.begin(provider="gemini", label=action)
                self.state(identifier, "waiting")
                process = self.children[-1]
                child = int((self.app / "gemini" / action / "home/child").read_text())
                self.assertEqual(os.getpgid(child), process.pid)
                if action == "cancel":
                    self.post("signin/cancel", id=identifier)
                elif action == "supersede":
                    self.state(self.begin(provider="claude", label="next"), "failed")
                elif action == "shutdown":
                    server.shutdown_signins()
                info = self.state(identifier, "failed" if action == "timeout" else "cancelled")
                if action == "timeout":
                    self.assertIn("timed out", info["error"])
                self.assertIsNotNone(process.poll())
                with self.assertRaises(ProcessLookupError):
                    os.kill(child, 0)
                with self.assertRaises(ProcessLookupError):
                    os.killpg(process.pid, 0)


    def test_sync_queue_per_host_retry_restart_and_no_secrets(self):
        for bad in ("-oProxyCommand", "x y", "host;echo", "/tmp", self.secret, "", None):
            self.failure("sync/hosts", hosts=[bad])
        self.post("sync/hosts", hosts=["alpha", "beta"])
        self.envfile.write_text("CLAUDE_BRIDGE_ACCOUNTS=one:~/accounts/one.token\n")
        self.token("one")
        self.post("add", provider="claude", label="two", token=self.secret)
        self.post("use", id="two", mode="automatic")
        self.post("order", ids=["two", "one"])
        archive = self.post("remove", id="two")["archive"]
        queue = server.queue_path()
        self.assertEqual(queue.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(self.secret, queue.read_text())
        self.assertNotIn(str(self.home), queue.read_text())
        self.assertEqual(self.get("setup")["sync"]["hosts"], [
            {"host": host, "pending": 4, "error": None} for host in ("alpha", "beta")])
        self.delivery.transport = lambda host, data: None
        self.delivery.drain("alpha")
        self.timer.assert_called_once_with(300, self.delivery.retry_host, ("alpha",))
        self.assertTrue(self.get("setup")["sync"]["hosts"][0]["error"])
        self.delivery.transport = self.transport
        self.delivery.drain("beta")
        self.assertEqual(self.deliveries[0][1]["token"], self.secret)
        self.post("restore", archive=archive)
        self.now = 299
        self.delivery.drain("alpha")
        self.assertEqual([h for h, _ in self.deliveries], ["beta"] * 4)
        self.now = 300
        self.delivery.drain("alpha")
        restarted = server.SyncDelivery(self.transport, lambda: 0)
        restarted.drain("beta")
        for host in ("alpha", "beta"):
            self.assertEqual([payload["action"] for name, payload in self.deliveries if name == host],
                             ["add", "use", "order", "remove", "restore"])
        self.assertEqual(self.get("setup")["sync"]["hosts"], [
            {"host": host, "pending": 0, "error": None} for host in ("alpha", "beta")])

    def test_sync_permanent_rejection_advances_and_message_lasts_until_success(self):
        self.post("sync/hosts", hosts=["first", "second"])
        self.post("add", provider="claude", label="team", token=self.secret)
        self.post("order", ids=["app-team"])
        attempted = []
        def transport(host, payload):
            attempted.append(payload["action"])
            if payload["action"] == "add":
                return {"ok": False, "error": "The label is already in use."}
            return None
        self.delivery.transport = transport
        self.delivery.drain("first")
        self.assertEqual(attempted, ["add", "order"])
        self.assertEqual(self.get("setup")["sync"]["hosts"], [
            {"host": "first", "pending": 1, "error": "The label is already in use."},
            {"host": "second", "pending": 2, "error": None}])
        self.delivery.transport = self.transport
        self.delivery.drain("second")
        self.assertEqual(self.get("setup")["sync"]["hosts"][0]["error"], "The label is already in use.")
        self.now += 300
        self.delivery.drain("first")
        self.assertEqual(self.get("setup")["sync"]["hosts"][0], {"host": "first", "pending": 0, "error": None})
        self.assertEqual([data["action"] for host, data in self.deliveries if host == "first"], ["order"])

    def test_sync_payload_rejection_and_private_peer_error_drop_without_retry(self):
        self.post("sync/hosts", hosts=["peer"])
        self.post("add", provider="claude", label="team", token=self.secret)
        (self.app / "tokens/app-team.token").write_text("invalid")
        self.delivery.drain("peer")
        self.assertEqual(self.deliveries, [])
        self.assertEqual(self.get("setup")["sync"]["hosts"], [
            {"host": "peer", "pending": 0, "error": "Sign in again to sync this account."}])
        self.post("order", ids=["app-team"])
        self.delivery.transport = lambda host, payload: {"ok": False, "error": "Rejected " + self.secret}
        self.delivery.drain("peer")
        self.assertEqual(self.get("setup")["sync"]["hosts"], [
            {"host": "peer", "pending": 0, "error": "Could not apply this account change."}])
        self.timer.assert_not_called()
        self.delivery.transport = self.transport
        self.post("remove", id="app-team")
        self.delivery.drain("peer")
        self.assertEqual(self.get("setup")["sync"]["hosts"][0]["error"], None)

    def test_sync_ssh_failure_non_json_and_old_peer_retry_same_change(self):
        self.post("sync/hosts", hosts=["peer"])
        self.post("add", provider="claude", label="team", token=self.secret)
        self.post("order", ids=["app-team"])
        self.delivery.transport = server.ssh_apply
        self.subprocess.side_effect = None
        before = server.queue_path().read_bytes()
        for code, reply in ((255, b'{"ok":false,"error":"rejected"}'), (0, b"unavailable"),
                            (0, b'{"ok":false,"error":"not_found"}')):
            self.subprocess.return_value = subprocess.CompletedProcess([], code, reply)
            self.delivery.drain("peer")
            self.assertEqual(server.queue_path().read_bytes(), before)
            self.assertEqual(self.delivery.retry["peer"], self.now + 300)
            self.now += 300
        self.assertEqual(self.timer.call_count, 3)
        self.subprocess.side_effect = [
            subprocess.CompletedProcess([], 0, b'{"ok":false,"error":"Cannot add."}'),
            subprocess.CompletedProcess([], 0, b'{"ok":true}')]
        self.delivery.drain("peer")
        self.assertEqual([json.loads(call.kwargs["input"])["action"] for call in self.subprocess.call_args_list],
                         ["add", "add", "add", "add", "order"])
        self.assertEqual(self.get("setup")["sync"]["hosts"], [{"host": "peer", "pending": 0, "error": None}])

    def test_sync_apply_is_local_idempotent_and_uses_receiver_home(self):
        import base64
        self.post("sync/hosts", hosts=["peer"])
        self.envfile.write_text("CLAUDE_BRIDGE_ACCOUNTS=one:~/accounts/one.token\n")
        self.token("one")
        for provider, credential in (
                ("claude", {"token": self.secret}),
                ("gemini", {"credential": base64.b64encode(b"private-gemini-token").decode()})):
            reference = {"provider": provider, "label": "team"}
            for _ in range(2):
                self.post("sync/apply", action="add", **reference, **credential)
            account = server.matching_account(server.file_accounts(), reference)
            self.assertIsNotNone(account)
            if provider == "claude":
                self.assertEqual(server.credential_path(account), self.directory / "team.token")
                self.post("sync/apply", action="use", **reference, mode="automatic")
                self.assertEqual(self.invariant(provider)[1], set())
                self.failure("sync/apply", action="add", **reference, token="sk-ant-oat01-other")
                self.post("sync/apply", action="signin", **reference, token="sk-ant-oat01-other")
                self.assertEqual(server.credential_path(account).read_text(), "sk-ant-oat01-other")
                self.post("sync/apply", action="order", accounts=[reference, {"provider": "claude", "label": "one"}])
                self.assertEqual(server.read_app_accounts()["order"], ["team", "one"])
                credential = {"token": "sk-ant-oat01-other"}
            else:
                self.assertEqual(server.credential_path(account), self.app / "gemini/team/home" / server.GEMINI_TOKEN)
                self.assertEqual(server.credential_path(account).read_text(), "private-gemini-token")
            for action in ("remove", "remove", "restore", "restore"):
                self.post("sync/apply", action=action, **reference, **credential)
        self.assertFalse(server.queue_path().exists())
        self.assertEqual(self.get("setup")["sync"]["hosts"][0]["pending"], 0)
        self.schedule.assert_called_once()
        self.subprocess.assert_not_called()

    def test_sync_codex_no_login_material_and_unknown_peer_is_ignored(self):
        self.post("sync/hosts", hosts=["peer"])
        self.fake_codex_signin()
        account_id = self.state(self.begin(provider="codex", label="Example"), "ready")["account_id"]
        self.state(self.begin(account_id=account_id), "ready")
        self.assertFalse(server.queue_path().exists())
        archive = self.post("remove", id=account_id)["archive"]
        self.post("restore", archive=archive)
        self.delivery.drain("peer")
        self.assertEqual(self.deliveries, [
            ("peer", {"provider": "codex", "label": "Example", "action": action})
            for action in ("remove", "restore")])
        for action in ("add", "signin", "remove", "use", "restore"):
            self.post("sync/apply", provider="codex", label="missing", action=action, mode="manual")
        self.assertEqual(len(server.file_accounts()), 1)
        self.assertFalse((self.app / "codex/missing").exists())

    def test_sync_signins_read_credentials_at_delivery_and_ssh_stdin_only(self):
        self.post("sync/hosts", hosts=["peer"])
        self.fake_claude()
        account_id = self.state(self.begin(provider="claude", label="team"), "ready")["account_id"]
        self.state(self.begin(account_id=account_id), "ready")
        self.fake_gemini()
        for update in (dict(provider="gemini", label="other"), dict(account_id="app-other")):
            login = self.begin(**update)
            self.state(login, "waiting")
            self.post("signin/code", id=login, code=self.code)
            self.state(login, "ready")
        queue = server.queue_path().read_text()
        self.assertNotIn(self.secret, queue)
        self.assertNotIn("private-gemini-token", queue)
        (self.app / "tokens/app-team.token").write_text("sk-ant-oat01-delivery")
        self.delivery.drain("peer")
        self.assertEqual([data["action"] for _, data in self.deliveries], ["add", "signin", "add", "signin"])
        self.assertEqual(self.deliveries[0][1]["token"], "sk-ant-oat01-delivery")
        self.subprocess.side_effect = None
        self.subprocess.return_value = subprocess.CompletedProcess([], 0, b'{"ok":true}')
        self.assertEqual(server.ssh_apply("peer", {"token": self.secret}), {"ok": True})
        args = self.subprocess.call_args.args[0]
        self.messages.append(str(args))
        self.assertEqual(args[:6], ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "peer"])
        self.assertIn("'X-Widget: 1'", args)
        self.assertIn("'Content-Type: application/json'", args)
        self.assertEqual(args[-3:], ["--data-binary", "@-", "http://127.0.0.1:8737/api/accounts/sync/apply"])
        self.assertEqual(json.loads(self.subprocess.call_args.kwargs["input"]), {"token": self.secret})

    def test_signin_and_sync_diagnostics_never_echo_cli_or_credentials(self):
        self.fake("claude", "print(" + repr(self.secret) + ")\nsys.exit(1)\n")
        self.state(self.begin(provider="claude", label="team"), "failed")
        self.failure("sync/apply", provider="claude", action="add", token=self.secret, label=self.secret)
        self.failure("signin", account_id=self.secret)
        self.failure("signin/code", id=self.secret, code=self.code)
        self.failure("sync/hosts", hosts=[self.secret])
        self.fake_claude()
        error = HTTPError(server.MESSAGES_URL, 401, "Denied", {}, None)
        self.verify.side_effect = error
        self.state(self.begin(provider="claude", label="verification"), "failed")
        error.close()
        self.assertIn("Unknown sign-in.", "".join(self.messages))
        self.check_private()


    def test_manual_restore_as_only_account_and_inline_comments(self):
        self.token("primary")
        self.token("extra")
        self.envfile.write_text("# first\n"
                                " export CLAUDE_BRIDGE_ACCOUNTS='primary:~/accounts/primary.token,"
                                "extra:~/accounts/extra.token'  # routing\n"
                                'export CLAUDE_BRIDGE_MANUAL_ACCOUNTS="extra,ghost"   # choose\n'
                                "# last\n")
        archive = self.post("remove", id="extra")["archive"]
        self.assertEqual(self.invariant("claude"), ({"primary"}, set()))
        self.post("remove", id="primary")
        self.invariant("claude")
        self.post("restore", archive=archive)
        self.assertEqual(self.invariant("claude"), ({"extra"}, set()))
        text = self.envfile.read_text()
        self.assertIn(" export CLAUDE_BRIDGE_ACCOUNTS='extra:~/accounts/extra.token'", text)
        for line in ("# first", "  # routing", "   # choose", "# last"):
            self.assertEqual(text.splitlines().count(line), 1)

    def test_restore_codex_default_home_and_untouched_chosen_folder(self):
        base = self.home / ".codex"
        base.mkdir()
        self.codex_env.write_text("CODEX_BRIDGE_ACCOUNTS=main:~/.codex\n")
        other = self.home / "chosen folder"
        other.mkdir()
        (other / "auth.json").write_text("private-codex-token")
        self.post("add", provider="codex", label="Other Work", home=str(other))
        self.assertEqual(self.invariant("codex")[1], {"Other-Work"})
        self.post("remove", id="codex-Other-Work")
        self.assertEqual((other / "auth.json").read_text(), "private-codex-token")
        archive = self.post("remove", id="codex-main")["archive"]
        self.invariant("codex")
        self.assertFalse(server.account_registry()[0]["removable"])
        self.post("restore", archive=archive)
        self.assertEqual(self.invariant("codex"), ({"main"}, set()))

    def test_removed_codex_name_can_be_added_again(self):
        self.fake_codex_signin()
        first = self.state(self.begin(provider="codex", label="again"), "ready")["account_id"]
        self.post("remove", id=first)
        self.fake_codex_signin("new@example.invalid")
        ready = self.state(self.begin(provider="codex", label="again"), "ready")
        self.assertEqual(ready["email"], "new@example.invalid")
        # The removed login is set aside, never deleted.
        self.assertEqual(len(list((self.app / "previous").glob("*/auth.json"))), 1)

    def test_signin_cancellation_during_verification_cannot_save(self):
        self.fake_claude()
        entered, release = threading.Event(), threading.Event()

        def verify(*args, **kwargs):
            self.assertFalse(server._app_accounts_lock.locked())
            self.assertFalse(server._signin_lock.locked())
            entered.set()
            self.assertTrue(release.wait(4))
            return Response()
        self.verify.side_effect = verify
        login = self.begin(provider="claude", label="work")
        try:
            self.assertTrue(entered.wait(4))
            self.post("signin/cancel", id=login)
            self.state(login, "cancelled")
        finally:
            release.set()
        server.signin_session(login).thread.join(3)
        self.assertEqual(server.file_accounts(), [])

    def test_sync_offline_label_reuse_keeps_original_archive(self):
        self.post("sync/hosts", hosts=["peer"])
        self.post("add", provider="claude", label="team", token=self.secret)
        self.post("remove", id="app-team")
        self.post("add", provider="claude", label="team", token="sk-ant-oat01-next")
        self.delivery.drain("peer")
        self.assertEqual([change.get("token") for _, change in self.deliveries],
                         [self.secret, None, "sk-ant-oat01-next"])
        self.assertTrue(all("archive" not in payload for _, payload in self.deliveries))

    def test_sync_background_hosts_progress_independently(self):
        self.post("sync/hosts", hosts=["first", "second"])
        waiting, release, finished = threading.Event(), threading.Event(), threading.Event()
        workers = []
        def transport(host, payload):
            workers.append(threading.current_thread())
            if host == "first":
                waiting.set()
                self.assertTrue(release.wait(4))
            else:
                finished.set()
            return {"ok": True}
        self.delivery.transport = transport
        self.schedule.side_effect = server.SyncDelivery.start.__get__(self.delivery)
        try:
            self.post("add", provider="claude", label="team", token=self.secret)
            self.assertTrue(waiting.wait(4))
            self.assertTrue(finished.wait(4))
            self.assertEqual(self.get("setup")["sync"]["hosts"][0]["pending"], 1)
        finally:
            release.set()
            for worker in workers:
                worker.join(4)
                self.assertFalse(worker.is_alive())
        self.assertEqual([row["pending"] for row in self.get("setup")["sync"]["hosts"]], [0, 0])


class CreditsTests(unittest.TestCase):
    request = ServerTests.request
    post_json = ServerTests.post_json

    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="claude-credits-test-"))
        self.config = self.home / "credits.json"
        self.dirs = [self.home / "fleet-ledger", self.home / "local-ledger"]
        for directory in self.dirs:
            directory.mkdir()
        self.key = self.home / "admin.key"
        self.anthropic_keys = self.home / "admin-keys"
        self.anthropic_keys.mkdir()
        self.checker_log = self.home / "credit-check.log"
        self.anchor = "2026-11-20T00:00:00Z"
        self.now = datetime(2026, 11, 24, 12, tzinfo=timezone.utc).timestamp()
        self.data = {"providers": {
            "anthropic": {"label": "Claude API", "console": "https://example.com/claude",
                          "anchor": {"at": self.anchor, "promo_remaining": 199.95, "purchased_remaining": 9.07},
                          "grants": [{"name": "promo", "amount": 200, "expires": "2026-12-09T00:00:00Z"}]},
            "openai": {"label": "OpenAI API", "console": "https://example.com/openai", "note": "Fixture note.",
                       "anchor": {"at": self.anchor, "remaining": 90.08},
                       "grants": [{"amount": 51, "expires": "2026-12-06T00:00:00Z"},
                                  {"amount": 50, "remaining": 28.67, "expires": "2026-11-28T00:00:00Z"},
                                  {"amount": 10, "remaining": 10, "expires": "2027-06-01T00:00:00Z"},
                                  {"amount": 5, "remaining": 0.41, "expires": "2027-06-01T00:00:00Z"}]}}}
        self.save_config()
        self.enter(patch.object(Path, "home", return_value=self.home))
        self.enter(patch.dict(os.environ, {"HOME": str(self.home), "CREDITS_CONFIG": str(self.config),
                                          "API_CREDITS_LEDGER_DIRS": os.pathsep.join(map(str, self.dirs)),
                                          "OPENAI_ADMIN_KEY_FILE": str(self.key),
                                          "ANTHROPIC_ADMIN_KEY_DIR": str(self.anthropic_keys),
                                          "OPENAI_ADMIN_KEY_DIR": str(self.anthropic_keys),
                                          "CLAUDE_USAGE_CREDIT_LOG": str(self.checker_log)}))
        self.clock = self.enter(patch.object(server.time, "time", return_value=self.now))
        self.urlopen = self.enter(patch.object(server._credits_opener, "open",
                                               side_effect=AssertionError("network forbidden")))
        server._costs_cache.update(at=0, key=None, spent=None, ttl=0)
        self.enter(patch.object(server, "_anthropic_costs_cache", {}))
        self.enter(patch.object(server, "_openai_costs_cache", {}))
        duplicate = self.entry("anthropic", 2.5)
        (self.dirs[0] / "one.jsonl").write_text("\n".join([
            duplicate, "not json", "[]", self.entry("anthropic", 900, "2026-11-19T00:00:00Z"),
            self.entry("anthropic", 100, self.anchor), self.entry("openai", 1.25),
            self.entry("openai", None), self.entry("other", 100)]) + "\n")
        (self.dirs[1] / "two.jsonl").write_text(duplicate + "\n" + self.entry("anthropic", 0.05) + "\n")

    def enter(self, mock):
        value = mock.start()
        self.addCleanup(mock.stop)
        return value

    def save_config(self):
        self.config.write_text(json.dumps(self.data))

    def entry(self, provider, usd, ts="2026-11-21T01:00:00+00:00"):
        return json.dumps({"ts": ts, "host": "fixture", "provider": provider, "tool": "claude_api" if provider == "anthropic" else "fixture",
                           "model": "fixture", "input_tokens": 5, "output_tokens": 2,
                           "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0,
                           "usd": usd, "ok": True})

    def providers(self):
        return {row["id"]: row for row in server.fetch_credits()["providers"]}

    def cost_page(self, *values, has_more=False, next_page=None, end_time=None, currency="usd"):
        return {"data": [{"end_time": end_time if end_time is not None else self.now,
                          "results": [{"amount": {"value": value, "currency": currency}} for value in values]}],
                "has_more": has_more, "next_page": next_page}

    def clean_ledgers(self):
        for directory in self.dirs:
            for path in directory.glob("*.jsonl"):
                path.rename(path.with_name(path.name + ".removed-" + uuid.uuid4().hex))

    def write_ledger(self, entries):
        (self.dirs[0] / "fixture.jsonl").write_text("\n".join(entries) + "\n")

    def post_anchor(self, update, headers=None):
        body = json.dumps(update).encode()
        if headers is None:
            headers = {"Host": "127.0.0.1:8737", "X-Widget": "1"}
        headers = {"Content-Length": str(len(body)), **headers}
        code, body = self.request("POST", "/api/credits/anchor", headers, body)
        return code, json.loads(body)

    def test_add_widget_credit_provider_anchor_grant_row_and_shared_backup(self):
        before = self.config.read_bytes()
        for provider_type in ("openai", "anthropic"):
            update = {"type": provider_type, "label": "Widget " + provider_type, "balance": 45.5,
                      "org": "org-fixture", "console_url": "https://example.com/billing",
                      "expires": "2026-12-15", "renews_monthly": 50}
            code, body = self.post_json("/api/credits/providers", update)
            self.assertEqual(code, 200)
            self.assertTrue(body["ok"])
            provider = "app_widget-" + provider_type
            data = json.loads(self.config.read_text())["providers"][provider]
            anchor = {"at": "2026-11-24T19:00:00+07:00", "remaining": 45.5, "source": "added in widget"}
            if provider_type == "anthropic":
                anchor["promo_remaining"] = 45.5
            self.assertEqual(data, {"type": provider_type, "label": update["label"], "org": "org-fixture",
                "console": "https://example.com/billing", "added_in_widget": True, "ledger_account": "widget:" + provider,
                "anchor": anchor,
                "grants": [{"name": update["label"], "amount": 45.5, "remaining": 45.5,
                            "expires": "2026-12-15T00:00:00+07:00", "recurs": {"months": 1, "amount": 50}}]})
            row = self.providers()[provider]
            self.assertEqual(row, body["provider"])
            self.assertEqual((row["remaining"], row["spent_since_anchor"], row["spend_source"]), (45.5, 0, "manual"))
            self.assertTrue(row["removable"])
            self.assertEqual(row["renews"], {"date": "2026-12-15T00:00:00+07:00", "amount": 50})
        saved = json.loads(self.config.read_text())
        for identifier, data in self.data["providers"].items():
            self.assertEqual(saved["providers"][identifier], data)
        self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.*.tmp")), [])
        self.assertEqual({key: row["removable"] for key, row in self.providers().items()},
                         {"anthropic": False, "openai": False, "app_widget-openai": True, "app_widget-anthropic": True})

    def test_widget_credit_binding_preserves_envoy_selection(self):
        for provider_type in ("anthropic", "openai"):
            code, body = self.post_json("/api/credits/providers", {
                "type": provider_type, "label": "Widget " + provider_type, "balance": 42, "expires": "2026-12-15"})
            self.assertEqual(code, 200)
            identifier = body["provider"]["id"]
            saved = json.loads(self.config.read_text())["providers"]
            self.assertEqual(saved[identifier]["ledger_account"], "widget:" + identifier)
            rows = [row for key, row in saved.items() if (row.get("type") or key) == "anthropic"]
            selected = next(row for row in rows if (row.get("ledger_account") or "anthropic") == "anthropic")
            self.assertIs(selected, saved["anthropic"])
            self.assertEqual(selected, self.data["providers"]["anthropic"])
            # Binding also isolates a widget row if another writer reorders it first.
            rows = [saved[identifier]] + rows if provider_type == "anthropic" else rows
            self.assertIs(next(row for row in rows if (row.get("ledger_account") or "anthropic") == "anthropic"),
                          saved["anthropic"])
            if provider_type == "anthropic":
                self.assertEqual(saved[identifier]["anchor"]["promo_remaining"], 42)
                self.assertIsInstance(saved[identifier]["grants"][0]["expires"], str)
                self.assertEqual(self.post_anchor({"id": identifier, "balance": 25})[0], 200)
                self.assertEqual(json.loads(self.config.read_text())["providers"][identifier]["anchor"]["promo_remaining"], 25)

    def test_archive_only_widgets_and_restore_original_position(self):
        before = self.config.read_bytes()
        for identifier, data in self.data["providers"].items():
            self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier}),
                             (400, {"ok": False, "error": data["label"] + " is used by envoy. Hide it on this Mac instead."}))
            self.assertEqual(self.config.read_bytes(), before)
            self.assertFalse(self.providers()[identifier]["removable"])
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        code, body = self.post_json("/api/credits/providers", {"type": "anthropic", "label": "Widget", "balance": 50})
        self.assertEqual(code, 200)
        identifier = body["provider"]["id"]
        saved = json.loads(self.config.read_text())
        providers = saved["providers"]
        saved["providers"] = {key: providers[key] for key in ("anthropic", identifier, "openai")}
        self.config.write_text(json.dumps(saved))
        original = json.dumps(saved["providers"][identifier], separators=(",", ":"))
        self.assertTrue(self.providers()[identifier]["removable"])
        self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier}), (200, {"ok": True}))
        archived = json.loads(self.config.read_text())
        self.assertEqual(list(archived["providers"]), ["anthropic", "openai"])
        self.assertEqual(archived["archived_providers"][identifier]["archived_index"], 1)
        self.assertEqual(self.post_json("/api/credits/providers/restore", {"id": identifier}), (200, {"ok": True}))
        restored = json.loads(self.config.read_text())
        self.assertEqual(list(restored["providers"]), ["anthropic", identifier, "openai"])
        self.assertEqual(json.dumps(restored["providers"][identifier], separators=(",", ":")), original)
        self.assertEqual(restored["archived_providers"], {})
        for key, data in self.data["providers"].items():
            self.assertEqual(restored["providers"][key], data)

    def test_credit_error_rows_are_removable_only_for_widgets(self):
        for marker in (None, False, 1, "true", True):
            self.data["providers"]["openai"].update(added_in_widget=marker, type="invalid")
            self.save_config()
            row = self.providers()["openai"]
            self.assertIn("error", row)
            self.assertIs(row["removable"], marker is True)
            if marker is not True:
                before = self.config.read_bytes()
                self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": "openai"}),
                                 (400, {"ok": False, "error": "OpenAI API is used by envoy. Hide it on this Mac instead."}))
                self.assertEqual(self.config.read_bytes(), before)

    def test_credit_add_expiry_and_renewal_use_bangkok_day(self):
        self.clock.return_value = server.credit_timestamp("2026-11-24T18:00:00Z")
        before = self.config.read_bytes()
        for expires in ("2026-11-24", "2026-11-25", "2026-02-30", "2026-11-26T00:00:00+07:00", None):
            for path, update in (("/api/credits/providers", {"type": "openai", "label": "Widget", "balance": 20}),
                                 ("/api/credits/anchor", {"id": "openai", "balance": 20})):
                with self.subTest(path=path, expires=expires):
                    self.assertEqual(self.post_json(path, {**update, "expires": expires}),
                                     (400, {"ok": False, "error": "invalid expiry"}))
                    self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(self.post_json("/api/credits/providers", {
            "type": "openai", "label": "Widget", "balance": 20, "renews_monthly": 50}),
            (400, {"ok": False, "error": "Set the grant expiry before turning on monthly renewal."}))
        self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        code, body = self.post_json("/api/credits/providers", {"type": "openai", "label": "Widget", "balance": 20,
                                                              "expires": "2026-11-26", "renews_monthly": 50})
        self.assertEqual(code, 200)
        self.assertEqual(body["provider"]["next_expiry"]["date"], "2026-11-26T00:00:00+07:00")
        self.assertEqual(self.post_anchor({"id": "openai", "balance": 20, "expires": "2026-11-26"})[0], 200)

    def test_credit_labels_match_account_rule_and_reserve_archived_names(self):
        before = self.config.read_bytes()
        for label in ("", " ", "x" * 25, "bad/name", "bad\nname", "é", "sk-ant-oat01-fixture"):
            for path, update in (("/api/credits/providers", {"type": "openai", "balance": 10}),
                                 ("/api/accounts/add", {"provider": "claude", "token": "sk-ant-oat01-fixture"})):
                code, body = self.post_json(path, {**update, "label": label})
                self.assertEqual(code, 400)
                self.assertIn("Label must be 1–24", body["error"])
                self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        self.assertEqual(self.post_json("/api/credits/providers", {"type": "openai", "label": "claude api", "balance": 10}),
                         (400, {"ok": False, "error": "A provider with that label already exists."}))
        label = "A" * 24
        code, body = self.post_json("/api/credits/providers", {"type": "openai", "label": label, "balance": 10})
        self.assertEqual(code, 200)
        identifier = body["provider"]["id"]
        for archived in (False, True):
            if archived:
                self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier})[0], 200)
            before = self.config.read_bytes()
            self.assertEqual(self.post_json("/api/credits/providers", {"type": "anthropic", "label": label.lower(), "balance": 10}),
                             (400, {"ok": False, "error": "A provider with that label already exists."}))
            self.assertEqual(self.config.read_bytes(), before)

    def test_manual_credit_balance_ignores_ledger_costs_expiry_and_renewals_until_anchor_update(self):
        self.data["providers"] = {}
        self.save_config()
        self.key.write_text("fixture-admin-key")
        with patch.object(server, "credit_ledger_spend", side_effect=AssertionError("manual provider has no ledger")), \
                patch.object(server, "openai_credit_spend", side_effect=AssertionError("manual provider has no costs API")), \
                patch.object(server, "anthropic_credit_spend", side_effect=AssertionError("manual provider has no admin API")):
            for provider_type in ("openai", "anthropic"):
                self.clock.return_value = self.now
                _, added = self.post_json("/api/credits/providers", {"type": provider_type,
                    "label": provider_type, "balance": 42, "expires": "2026-12-01", "renews_monthly": 100})
                identifier = added["provider"]["id"]
                self.clock.return_value = server.credit_timestamp("2027-02-01")
                row = self.providers()[identifier]
                self.assertEqual((row["remaining"], row["spent_since_anchor"], row["spend_source"]), (42, 0, "manual"))
                self.assertFalse(row["estimated"])
                code, updated = self.post_anchor({"id": identifier, "balance": 25, "expires": "2027-03-01"})
                self.assertEqual(code, 200)
                self.assertEqual(updated["provider"], self.providers()[identifier])
                self.assertEqual((updated["provider"]["remaining"], updated["provider"]["spend_source"]), (25, "manual"))
                self.assertEqual(self.post_anchor({"id": identifier, "balance": 0})[0], 200)
                self.assertEqual(self.providers()[identifier]["remaining"], 0)
        self.urlopen.assert_not_called()

    def test_add_credit_provider_optional_fields_and_balance_bounds(self):
        for provider_type, balance in (("openai", 0), ("anthropic", 100000)):
            code, body = self.post_json("/api/credits/providers", {
                "type": provider_type, "label": "Widget " + provider_type, "balance": balance})
            self.assertEqual(code, 200)
            row = body["provider"]
            self.assertEqual(row["remaining"], balance)
            self.assertEqual(row["spend_source"], "manual")
            self.assertIsNone(row["next_expiry"])
            self.assertIsNone(row["renews"])
            self.assertEqual(self.post_anchor({"id": row["id"], "balance": 12})[0], 200)
            self.assertEqual(self.providers()[row["id"]]["remaining"], 12)

    def test_add_credit_provider_bad_input_is_400_without_writes(self):
        valid = {"type": "openai", "label": "Widget", "balance": 10}
        invalid = [{}, {"type": "openai", "label": "Widget"}]
        invalid += [{**valid, "type": value} for value in (None, "claude", [], 17)]
        invalid += [{**valid, "label": value} for value in (None, "", "   ", 17, "sk-ant-oat01-fixture")]
        invalid += [{**valid, "balance": value} for value in (-1, 100000.01, True, None, "10", [], float("nan"), float("inf"))]
        invalid += [{**valid, "expires": value} for value in (None, 17, "2026-02-30", "2026-12-1", "2026-12-01T00:00:00Z")]
        invalid += [{**valid, "renews_monthly": value} for value in (None, 0, -1, True, "10", float("nan"), float("inf"))]
        invalid += [{**valid, "console_url": value} for value in (None, "", "http://example.com", "https:///billing",
                    "https://user:pass@example.com", "https://example.com:bad", "https://example.com/\nsecret")]
        invalid += [{**valid, "org": value} for value in (None, 17, [], "sk-ant-oat01-fixture")]
        before = self.config.read_bytes()
        for update in invalid:
            with self.subTest(update=update):
                code, body = self.post_json("/api/credits/providers", update)
                self.assertEqual(code, 400)
                self.assertFalse(body["ok"])
                self.assertTrue(body["error"])
                self.assertNotIn("sk-ant-", body["error"])
                self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        self.urlopen.assert_not_called()

    def test_add_credit_provider_id_collision_includes_archived_ids(self):
        ids = []
        for label in ("Work One", "Work.One", "Work_One"):
            code, body = self.post_json("/api/credits/providers", {"type": "openai", "label": label, "balance": 1})
            self.assertEqual(code, 200)
            identifier = body["provider"]["id"]
            ids.append(identifier)
            self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier}), (200, {"ok": True}))
        self.assertEqual(ids, ["app_work-one", "app_work-one-2", "app_work-one-3"])

    def test_archive_restore_round_trips_any_provider_and_preserves_unknown_fields(self):
        self.data["metadata"] = {"fixture": [1, 2]}
        self.data["providers"]["anthropic"]["unknown"] = {"nested": ["fixture", 3]}
        for data in self.data["providers"].values():
            data["added_in_widget"] = True
        self.save_config()
        before = self.config.read_bytes()
        for identifier in ("anthropic", "openai"):
            order = list(self.data["providers"])
            original = json.dumps(self.data["providers"][identifier], separators=(",", ":")).encode()
            self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier}), (200, {"ok": True}))
            saved = json.loads(self.config.read_text())
            self.assertNotIn(identifier, saved["providers"])
            archived = saved["archived_providers"][identifier]
            self.assertEqual(archived.pop("archived_at"), "2026-11-24T19:00:00+07:00")
            self.assertEqual(archived.pop("archived_index"), order.index(identifier))
            self.assertEqual(json.dumps(archived, separators=(",", ":")).encode(), original)
            code, response = self.request("GET", "/api/credits")
            body = json.loads(response)
            self.assertEqual(code, 200)
            self.assertNotIn(identifier, [row["id"] for row in body["providers"]])
            self.assertEqual(body["archived"], [{"id": identifier, "label": self.data["providers"][identifier]["label"],
                                                "archived_at": "2026-11-24T19:00:00+07:00"}])
            self.assertEqual(self.post_json("/api/credits/providers/restore", {"id": identifier}), (200, {"ok": True}))
            saved = json.loads(self.config.read_text())
            self.assertEqual(json.dumps(saved["providers"][identifier], separators=(",", ":")).encode(), original)
            self.assertEqual(saved["archived_providers"], {})
            self.assertEqual(list(saved["providers"]), order)
            self.assertEqual(saved["metadata"], self.data["metadata"])
            self.assertEqual(server.fetch_credits()["archived"], [])
        self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), before)

    def test_archived_provider_is_not_prepared_or_fetched(self):
        self.data["providers"]["openai"]["added_in_widget"] = True
        self.save_config()
        self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": "openai"})[0], 200)
        self.key.write_text("fixture-admin-key")
        with patch.object(server, "openai_credit_spend", side_effect=AssertionError("archived costs must not be fetched")):
            self.assertEqual(list(self.providers()), ["anthropic"])
        self.data = json.loads(self.config.read_text())
        self.data["archived_providers"]["openai"]["label"] = "sk-ant-oat01-fixture"
        self.save_config()
        self.assertNotIn("sk-ant-", json.dumps(server.fetch_credits()))

    def test_archive_restore_unknown_and_conflicting_ids_never_overwrite(self):
        before = self.config.read_bytes()
        for path in ("/api/credits/providers/archive", "/api/credits/providers/restore"):
            for update in ({}, {"id": None}, {"id": []}, {"id": "unknown"}):
                self.assertEqual(self.post_json(path, update), (400, {"ok": False, "error": "Unknown provider."}))
                self.assertEqual(self.config.read_bytes(), before)
        self.data["archived_providers"] = {"openai": {"fixture": "preserve"}}
        self.save_config()
        before = self.config.read_bytes()
        for path in ("/api/credits/providers/archive", "/api/credits/providers/restore"):
            self.assertEqual(self.post_json(path, {"id": "openai"})[0], 400)
            self.assertEqual(self.config.read_bytes(), before)

    def test_provider_mutations_offline_refuse_before_reading_or_backing_up(self):
        operations = (("/api/credits/providers", {"type": "openai", "label": "Widget", "balance": 10}),
                      ("/api/credits/providers/archive", {"id": "openai"}),
                      ("/api/credits/providers/restore", {"id": "openai"}))
        self.config.write_bytes(b"")
        for path, update in operations:
            with patch.object(Path, "read_text", side_effect=AssertionError("offline config must not be read")):
                self.assertEqual(self.post_json(path, update), (409, {"ok": False, "error": "config offline"}))
            self.assertEqual(self.config.read_bytes(), b"")
            self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        self.config.rename(self.home / "offline-config")
        for path, update in operations:
            self.assertEqual(self.post_json(path, update), (409, {"ok": False, "error": "config offline"}))
            self.assertFalse(self.config.exists())

    def test_mac_without_shared_folder_keeps_its_own_credit_list(self):
        shared = self.home / "Dropbox/Macbook Pro/Happlen/agents/infra/fleet/api-credits"
        update = {"type": "openai", "label": "Widget", "balance": 10}
        with patch.dict(os.environ):
            os.environ.pop("CREDITS_CONFIG")
            os.environ["CLAUDE_USAGE_APP_DIR"] = str(self.home / "app")
            self.assertEqual(server.fetch_credits()["providers"], [])
            self.assertEqual(self.post_json("/api/credits/providers", update)[0], 200)
            identifier = server.fetch_credits()["providers"][0]["id"]
            self.assertEqual((self.home / "app/credits.json").stat().st_mode & 0o777, 0o600)
            self.assertEqual(self.post_json("/api/credits/providers/archive", {"id": identifier})[0], 200)
            self.assertEqual(self.post_json("/api/credits/providers/restore", {"id": identifier})[0], 200)
            shared.mkdir(parents=True)
            self.assertEqual(self.post_json("/api/credits/providers", update),
                             (409, {"ok": False, "error": "config offline"}))

    def test_provider_mutations_bad_config_or_failed_replace_preserve_original(self):
        operations = (("/api/credits/providers", {"type": "openai", "label": "Widget", "balance": 10}),
                      ("/api/credits/providers/archive", {"id": "openai"}),
                      ("/api/credits/providers/restore", {"id": "archived"}))
        for content in ("broken", "[]", "null", '{}', '{"providers": []}'):
            self.config.write_text(content)
            for path, update in operations:
                self.assertEqual(self.post_json(path, update), (400, {"ok": False, "error": "config unreadable"}))
                self.assertEqual(self.config.read_text(), content)
        self.data["archived_providers"] = {"archived": {"label": "Fixture", "archived_at": "2026-11-01"}}
        self.data["providers"]["openai"]["added_in_widget"] = True
        self.save_config()
        before = self.config.read_bytes()
        for path, update in operations:
            with patch.object(server.os, "replace", side_effect=OSError("private failure")), \
                    patch.object(Path, "unlink", side_effect=AssertionError("failed writes must not delete files")):
                self.assertEqual(self.post_json(path, update), (400, {"ok": False, "error": "config unwritable"}))
            self.assertEqual(self.config.read_bytes(), before)
            self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), before)
            self.assertEqual(list(self.home.glob("credits.json.*.tmp")), [])
        self.assertEqual(len(list(self.home.glob("credits.json.*.failed"))), len(operations))

    def test_provider_mutations_require_guard_and_bounded_json_objects(self):
        before = self.config.read_bytes()
        for path in ("/api/credits/providers", "/api/credits/providers/archive", "/api/credits/providers/restore"):
            for headers in ({"Host": "localhost"}, {"Host": "outside.example", "X-Widget": "1"},
                            {"Host": "localhost", "X-Widget": "1", "Origin": "http://localhost"}):
                self.assertEqual(self.post_json(path, {}, headers), (403, {"ok": False, "error": "forbidden"}))
            for body, length in ((b"[]", "2"), (b"null", "4"), (b"broken", "6"), (b"\xff", "1"),
                                 (b"{}", "4097"), (b"{}", "-1"), (b"{}", "invalid"), (b"{}", "0"), (b"{}", "3")):
                headers = {"Host": "localhost", "X-Widget": "1", "Content-Length": length}
                self.assertEqual(self.request("POST", path, headers, body), (400, b'{"ok":false,"error":"invalid body"}'))
        self.assertEqual(self.config.read_bytes(), before)

    def test_concurrent_credit_provider_add_and_archive_preserve_each_mutation(self):
        self.data["providers"]["openai"]["added_in_widget"] = True
        self.save_config()
        before = self.config.read_bytes()
        start = threading.Event()
        results = []
        operations = (("/api/credits/providers", {"type": "openai", "label": "Widget One", "balance": 10}),
                      ("/api/credits/providers", {"type": "anthropic", "label": "Widget.One", "balance": 20}),
                      ("/api/credits/providers/archive", {"id": "openai"}))
        def mutate(path, update):
            start.wait(timeout=2)
            results.append(self.post_json(path, update))
        threads = [threading.Thread(target=mutate, args=operation, daemon=True) for operation in operations]
        for thread in threads:
            thread.start()
        start.set()
        for thread in threads:
            thread.join(timeout=5)
            self.assertFalse(thread.is_alive())
        self.assertEqual([code for code, _ in results], [200, 200, 200])
        saved = json.loads(self.config.read_text())
        self.assertEqual(set(saved["providers"]), {"anthropic", "app_widget-one", "app_widget-one-2"})
        self.assertEqual(set(saved["archived_providers"]), {"openai"})
        self.assertEqual(sorted(saved["providers"][key]["anchor"]["remaining"] for key in
                                ("app_widget-one", "app_widget-one-2")), [10, 20])
        self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), before)

    def recurring_grant(self, provider="openai", expires="2026-12-06T00:00:00+07:00"):
        self.clean_ledgers()
        grant = {"name": "Fixture monthly credit", "amount": 51, "remaining": 2.18,
                 "expires": expires, "recurs": {"months": 1, "amount": 100}}
        data = self.data["providers"][provider]
        data["grants"] = [grant]
        if provider == "anthropic":
            data["anchor"]["promo_remaining"] = 2.18
        self.save_config()
        return grant

    def test_recurring_grant_rolls_over_once_for_both_provider_types(self):
        for provider in ("openai", "anthropic"):
            with self.subTest(provider=provider):
                self.recurring_grant(provider)
                before = self.config.read_bytes()
                self.clock.return_value = server.credit_timestamp("2026-12-07")
                row = self.providers()[provider]
                self.assertEqual((row["remaining"], row["granted"]), (100, 100))
                self.assertTrue(row["estimated"])
                self.assertEqual(row["estimated_since"], "2026-12-06T00:00:00+07:00")
                self.assertEqual(row["renews"], {"date": "2027-01-06T00:00:00+07:00", "amount": 100})
                self.assertEqual(row["next_expiry"], {"date": "2027-01-06T00:00:00+07:00", "amount": 100})
                self.assertEqual(self.config.read_bytes(), before)

    def test_recurring_grant_rolls_over_twice_and_tracks_first_estimate(self):
        self.recurring_grant()
        self.clock.return_value = server.credit_timestamp("2027-01-07")
        row = self.providers()["openai"]
        self.assertEqual((row["remaining"], row["granted"]), (100, 100))
        self.assertTrue(row["estimated"])
        self.assertEqual(row["estimated_since"], "2026-12-06T00:00:00+07:00")
        self.assertEqual(row["renews"], {"date": "2027-02-06T00:00:00+07:00", "amount": 100})
        grants, extra = server.credit_grants("openai", self.data["providers"]["openai"],
                                            server.credit_timestamp(self.anchor), self.clock.return_value)
        self.assertIsNone(extra)
        self.assertEqual(len(grants), 3)
        self.assertEqual([grant["synthesized"] for grant in grants[1:]], [True, True])
        self.assertEqual([grant["name"] for grant in grants], ["Fixture monthly credit"] * 3)

    def test_recurring_expiry_at_or_before_anchor_never_rolls_over(self):
        self.clock.return_value = server.credit_timestamp("2026-12-07")
        for expires in (self.anchor, "2026-11-19T00:00:00Z"):
            with self.subTest(expires=expires):
                self.recurring_grant(expires=expires)
                row = self.providers()["openai"]
                self.assertEqual((row["remaining"], row["granted"]), (0, 0))
                self.assertFalse(row["estimated"])
                self.assertIsNone(row["estimated_since"])
                self.assertIsNone(row["renews"])

    def test_recurring_calendar_months_clamp_day_keep_time_and_offset(self):
        for expires, now, expected in (
                ("2026-01-31T13:14:15+05:30", "2026-02-01", "2026-02-28T13:14:15+05:30"),
                ("2028-01-31T13:14:15-04:00", "2028-02-01", "2028-02-29T13:14:15-04:00"),
                ("2026-12-31T13:14:15+07:00", "2027-01-01", "2027-01-31T13:14:15+07:00")):
            with self.subTest(expires=expires):
                self.recurring_grant(expires=expires)
                self.data["providers"]["openai"]["anchor"]["at"] = "2025-12-01"
                self.save_config()
                self.clock.return_value = server.credit_timestamp(now + "T12:00:00Z")
                row = self.providers()["openai"]
                self.assertEqual(row["renews"]["date"], expected)
                self.assertEqual(row["estimated_since"], expires)

    def test_recurring_expiry_equal_to_now_rolls_over_with_twenty_four_cap(self):
        grant = self.recurring_grant()
        self.clock.return_value = server.credit_timestamp(grant["expires"])
        self.assertEqual(self.providers()["openai"]["remaining"], 100)
        self.clock.return_value = server.credit_timestamp("2035-01-01")
        grants, _ = server.credit_grants("openai", self.data["providers"]["openai"],
                                        server.credit_timestamp(self.anchor), self.clock.return_value)
        self.assertEqual(len(grants), 25)
        self.assertEqual(sum(grant.get("synthesized", False) for grant in grants), 24)

    def test_twelve_month_recurrence_clamps_leap_day(self):
        grant = self.recurring_grant(expires="2028-02-29T09:10:11+07:00")
        grant["recurs"]["months"] = 12
        self.save_config()
        self.clock.return_value = server.credit_timestamp("2028-03-01")
        self.assertEqual(self.providers()["openai"]["renews"],
                         {"date": "2029-02-28T09:10:11+07:00", "amount": 100})

    def test_invalid_recurrence_is_an_isolated_invalid_grant(self):
        grant = self.recurring_grant()
        invalid = [None, [], "monthly", {}, {"months": 1}, {"amount": 100},
                   *({"months": months, "amount": 100} for months in (0, 13, True, 1.5, "1")),
                   *({"months": 1, "amount": amount} for amount in (-1, True, None, "100", float("nan"), float("inf")))]
        for recurs in invalid:
            with self.subTest(recurs=recurs):
                grant["recurs"] = recurs
                self.save_config()
                rows = self.providers()
                self.assertEqual(rows["openai"]["error"], "invalid grant")
                self.assertNotIn("error", rows["anthropic"])

    def test_nonestimated_rows_and_upcoming_renewal_metadata(self):
        grant = self.recurring_grant()
        row = self.providers()["openai"]
        self.assertFalse(row["estimated"])
        self.assertIsNone(row["estimated_since"])
        self.assertEqual(row["renews"], {"date": grant["expires"], "amount": 100})
        grant.pop("recurs")
        self.save_config()
        self.assertIsNone(self.providers()["openai"]["renews"])

    def test_granted_excludes_exhausted_anchor_grants_but_not_newly_spent_grants(self):
        self.clean_ledgers()
        data = self.data["providers"]["openai"]
        data["grants"] = [{"amount": 100, "remaining": 99.92, "expires": "2027-01-06"},
                          {"amount": 10, "remaining": 0, "expires": "2027-06-01"},
                          {"amount": 10, "remaining": 0, "expires": "2027-06-01"}]
        self.save_config()
        self.assertEqual(self.providers()["openai"]["granted"], 100)
        self.write_ledger([self.entry("openai", 99.92)])
        row = self.providers()["openai"]
        self.assertEqual((row["remaining"], row["granted"]), (0, 100))

    def openai_grants_with_exhausted_may_grants(self):
        self.clean_ledgers()
        self.clock.return_value = server.credit_timestamp("2026-12-08T12:00:00Z")
        data = self.data["providers"]["openai"]
        data["anchor"].update(at="2026-12-08T12:00:00Z", remaining=99.92)
        data["grants"] = [
            {"name": "ChatGPT Pro API credit", "amount": 100, "remaining": 99.92,
             "expires": "2027-01-06", "recurs": {"months": 1, "amount": 100}},
            *({"name": "grant May 2026", "amount": amount, "remaining": 0, "expires": "2027-06-01"}
              for amount in (10, 5, 5))]
        self.save_config()
        return data["grants"]

    def test_post_openai_prefers_funded_grant_over_exhausted_may_grants(self):
        before = self.openai_grants_with_exhausted_may_grants()
        code, body = self.post_anchor({"id": "openai", "balance": 99.82})
        self.assertEqual(code, 200)
        grants = json.loads(self.config.read_text())["providers"]["openai"]["grants"]
        self.assertEqual(grants, [{**before[0], "remaining": 99.82}, *before[1:]])
        self.assertEqual((body["provider"]["remaining"], body["provider"]["granted"]), (99.82, 100))
        self.assertEqual(body["provider"], self.providers()["openai"])

    def test_post_openai_expiry_appends_past_funded_grant_preserves_may_grants(self):
        before = self.openai_grants_with_exhausted_may_grants()
        code, body = self.post_anchor({"id": "openai", "balance": 99.82, "expires": "2027-02-06"})
        self.assertEqual(code, 200)
        grants = json.loads(self.config.read_text())["providers"]["openai"]["grants"]
        previous = {**before[0], "remaining": 0}
        previous.pop("recurs")
        self.assertEqual(grants, [previous, *before[1:], {
            "name": "ChatGPT Pro API credit", "amount": 100, "remaining": 99.82,
            "received": "2026-12-08", "expires": "2027-02-06T00:00:00+07:00",
            "recurs": {"months": 1, "amount": 100}}])
        self.assertEqual((body["provider"]["remaining"], body["provider"]["granted"]), (99.82, 100))
        self.assertEqual(body["provider"], self.providers()["openai"])

    def test_post_anchor_prefers_latest_funded_live_grant_with_exhausted_fallback(self):
        for provider in ("openai", "anthropic"):
            for remaining in (0, 5):
                with self.subTest(provider=provider, remaining=remaining):
                    before = [
                        {"amount": 20, "remaining": 20, "expires": "2026-11-24T12:00:00Z"},
                        {"amount": 20, "remaining": remaining, "expires": "2026-12-01"},
                        {"amount": 20, "remaining": remaining, "expires": "2026-12-09"},
                        {"amount": 20, "remaining": 0, "expires": "2027-06-01"}]
                    self.data["providers"][provider]["grants"] = before
                    self.save_config()
                    code, _ = self.post_anchor({"id": provider, "balance": 8.5})
                    self.assertEqual(code, 200)
                    grants = json.loads(self.config.read_text())["providers"][provider]["grants"]
                    target = 2 if remaining > 0 else 3
                    expected = [dict(grant) for grant in before]
                    expected[target]["remaining"] = 8.5
                    if provider == "openai":
                        for index in range(1, len(expected)):
                            if index != target:
                                expected[index]["remaining"] = 0
                    self.assertEqual(grants, expected)

    def test_post_openai_appends_grant_moves_recurrence_preserves_fields_and_backup(self):
        self.clean_ledgers()
        data = self.data["providers"]["openai"]
        data["grants"][0].update(name="Fixture monthly credit", recurs={"months": 1, "amount": 100})
        data["grants"] = [data["grants"][0], data["grants"][1]]
        self.data["unknown"] = {"text": "ทดสอบ", "nested": [1, 2]}
        data["unknown"] = "keep provider field"
        data["anchor"]["unknown"] = "keep anchor field"
        data["grants"][0]["unknown"] = "keep grant field"
        self.save_config()
        before = self.config.read_bytes()
        self.key.write_text("fixture-admin-key")
        day_start = server.credit_timestamp("2026-11-24T00:00:00Z")
        day_end = day_start + 86400
        self.urlopen.side_effect = lambda *args, **kwargs: Response(self.cost_page(7.25, end_time=day_end))
        code, body = self.post_anchor({"id": "openai", "balance": 99.92, "expires": "2027-01-06"})
        self.assertEqual(code, 200)
        self.assertTrue(body["ok"])
        saved = json.loads(self.config.read_text())
        updated = saved["providers"]["openai"]
        self.assertEqual(saved["providers"]["anthropic"], self.data["providers"]["anthropic"])
        self.assertEqual(saved["unknown"], self.data["unknown"])
        self.assertEqual(list(saved), list(self.data))
        self.assertEqual(updated["unknown"], data["unknown"])
        self.assertEqual(updated["anchor"], {"at": "2026-11-24T19:00:00+07:00", "remaining": 99.92,
                                            "unknown": "keep anchor field", "costs_day_baseline": 7.25,
                                            "source": "widget update"})
        self.assertNotIn("recurs", updated["grants"][0])
        self.assertEqual(updated["grants"][0]["unknown"], "keep grant field")
        self.assertEqual([grant["remaining"] for grant in updated["grants"]], [0, 0, 99.92])
        self.assertEqual(updated["grants"][-1], {
            "name": "Fixture monthly credit", "amount": 100, "remaining": 99.92,
            "received": "2026-11-24", "expires": "2027-01-06T00:00:00+07:00",
            "recurs": {"months": 1, "amount": 100}})
        backup = self.config.with_name("credits.json.bak-2026-11-24")
        self.assertEqual(backup.read_bytes(), before)
        self.assertTrue(self.config.read_bytes().endswith(b"\n"))
        self.assertIn("ทดสอบ", self.config.read_text())
        self.assertEqual(list(self.home.glob("credits.json.*.tmp")), [])
        row = body["provider"]
        self.assertEqual(row, self.providers()["openai"])
        self.assertEqual((row["remaining"], row["granted"], row["spent_since_anchor"]), (99.92, 100, 0))
        self.assertFalse(row["estimated"])
        self.assertIsNone(row["estimated_since"])
        self.assertEqual(row["renews"], {"date": "2027-01-06T00:00:00+07:00", "amount": 100})
        calls = self.urlopen.call_args_list
        self.assertEqual(len(calls), 2)
        self.assertEqual(parse_qs(urlparse(calls[0].args[0].full_url).query)["start_time"], [str(int(day_start))])
        self.assertEqual(parse_qs(urlparse(calls[1].args[0].full_url).query)["start_time"], [str(int(self.now))])
        code, _ = self.post_anchor({"id": "openai", "balance": 80})
        self.assertEqual(code, 200)
        self.assertEqual(backup.read_bytes(), before)
        self.assertEqual(json.loads(self.config.read_text())["providers"]["openai"]["grants"][-1]["remaining"], 80)

    def test_post_anthropic_updates_promo_keeps_purchased_and_other_grants(self):
        data = self.data["providers"]["anthropic"]
        data["anchor"]["source"] = "fixture console"
        data["grants"].insert(0, {"amount": 20, "remaining": 12, "expires": "2026-12-01"})
        self.save_config()
        code, body = self.post_anchor({"id": "anthropic", "balance": 123.45, "expires": "2026-12-08"})
        self.assertEqual(code, 200)
        saved = json.loads(self.config.read_text())
        updated = saved["providers"]["anthropic"]
        self.assertEqual(saved["providers"]["openai"], self.data["providers"]["openai"])
        self.assertEqual(updated["anchor"], {"at": "2026-11-24T19:00:00+07:00", "promo_remaining": 123.45,
                                            "purchased_remaining": 9.07, "source": "widget update"})
        self.assertEqual(updated["grants"][0], data["grants"][0])
        self.assertEqual(updated["grants"][-1]["remaining"], 123.45)
        self.assertEqual(updated["grants"][-1]["expires"], "2026-12-08T00:00:00+07:00")
        self.assertEqual(body["provider"]["remaining"], 123.45)
        self.assertEqual(body["provider"]["extra"], 9.07)
        self.urlopen.assert_not_called()

    def test_post_expiry_appends_fallback_name_when_grants_empty(self):
        self.data["providers"]["openai"]["grants"] = []
        self.save_config()
        code, body = self.post_anchor({"id": "openai", "balance": 50, "expires": "2026-12-01"})
        self.assertEqual(code, 200)
        self.assertEqual(body["provider"]["remaining"], 50)
        self.assertEqual(json.loads(self.config.read_text())["providers"]["openai"]["grants"], [
            {"name": "Credit grant", "amount": 50, "remaining": 50, "received": "2026-11-24",
             "expires": "2026-12-01T00:00:00+07:00"}])

    def test_post_openai_existing_latest_live_grant_receives_reading_and_zeroes_others(self):
        before = self.data["providers"]["openai"]["grants"]
        code, body = self.post_anchor({"id": "openai", "balance": 8.5, "expires": "2027-05-01"})
        self.assertEqual(code, 200)
        grants = json.loads(self.config.read_text())["providers"]["openai"]["grants"]
        self.assertEqual(len(grants), len(before))
        self.assertEqual([grant["remaining"] for grant in grants], [0, 0, 8.5, 0])
        self.assertEqual(grants[2]["expires"], "2027-05-01T00:00:00+07:00")
        self.assertEqual(body["provider"]["remaining"], 8.5)

    def test_post_baseline_bypasses_cached_day_costs_and_clears_spend_cache(self):
        self.key.write_text("fixture-admin-key")
        utc_day = server.credit_timestamp("2026-11-24T00:00:00Z")
        self.urlopen.side_effect = lambda *args, **kwargs: Response(self.cost_page(2, end_time=utc_day + 86400))
        self.assertEqual(server.openai_credit_spend(utc_day), 2)
        self.urlopen.side_effect = lambda *args, **kwargs: Response(self.cost_page(7, end_time=utc_day + 86400))
        code, body = self.post_anchor({"id": "openai", "balance": 20})
        self.assertEqual(code, 200)
        self.assertEqual(self.urlopen.call_count, 3)
        anchor = json.loads(self.config.read_text())["providers"]["openai"]["anchor"]
        self.assertEqual(anchor["costs_day_baseline"], 7)
        self.assertEqual(body["provider"]["spent_since_anchor"], 0)

    def test_post_failed_atomic_replace_preserves_original_and_cleans_temp_file(self):
        before = self.config.read_bytes()
        with patch.object(server.os, "replace", side_effect=OSError("private failure")):
            self.assertEqual(self.post_anchor({"id": "anthropic", "balance": 50}),
                             (400, {"ok": False, "error": "config unwritable"}))
        self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.*.tmp")), [])

    def test_post_serializes_concurrent_provider_updates(self):
        original = self.config.read_bytes()
        start = threading.Event()
        results = []
        def update(provider, balance):
            start.wait(timeout=2)
            results.append(self.post_anchor({"id": provider, "balance": balance}))
        threads = [threading.Thread(target=update, args=(provider, balance), daemon=True)
                   for provider, balance in (("anthropic", 55), ("openai", 44))]
        for thread in threads:
            thread.start()
        start.set()
        for thread in threads:
            thread.join(timeout=5)
            self.assertFalse(thread.is_alive())
        self.assertEqual([code for code, _ in results], [200, 200])
        saved = json.loads(self.config.read_text())
        self.assertEqual(saved["providers"]["anthropic"]["anchor"]["promo_remaining"], 55)
        self.assertEqual(saved["providers"]["openai"]["anchor"]["remaining"], 44)
        self.assertEqual(self.config.with_name("credits.json.bak-2026-11-24").read_bytes(), original)

    def test_post_omits_stale_baseline_on_costs_failure_without_exposing_error(self):
        self.key.write_text("fixture-admin-key")
        self.data["providers"]["openai"]["anchor"]["costs_day_baseline"] = 2
        self.save_config()
        self.urlopen.side_effect = HTTPError("https://example.com", 401, "fixture-admin-key", {},
                                             io.BytesIO(b"private upstream error"))
        code, body = self.post_anchor({"id": "openai", "balance": 42})
        self.assertEqual(code, 200)
        self.assertNotIn("fixture-admin-key", json.dumps(body))
        self.assertNotIn("private upstream error", json.dumps(body))
        self.assertNotIn("costs_day_baseline", json.loads(self.config.read_text())["providers"]["openai"]["anchor"])
        self.assertEqual(body["provider"]["remaining"], 42)
        self.assertEqual(body["provider"]["spend_source"], "ledger")
        self.assertIn("Upper bound:", body["provider"]["note"])

    def test_post_empty_or_missing_config_is_offline_without_reading_or_writing(self):
        self.config.write_bytes(b"")
        with patch.object(Path, "read_text", side_effect=AssertionError("placeholder must not be read")):
            self.assertEqual(self.post_anchor({"id": "openai", "balance": 50}),
                             (409, {"ok": False, "error": "config offline"}))
        self.assertEqual(self.config.read_bytes(), b"")
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        self.config.rename(self.home / ("credits.removed-" + uuid.uuid4().hex))
        self.assertEqual(self.post_anchor({"id": "openai", "balance": 50}),
                         (409, {"ok": False, "error": "config offline"}))
        self.assertFalse(self.config.exists())

    def test_post_unparseable_config_is_never_backed_up_or_overwritten(self):
        for content in ("broken JSON", "[]", "null", '{}', '{"providers": []}'):
            with self.subTest(content=content):
                self.config.write_text(content)
                self.assertEqual(self.post_anchor({"id": "openai", "balance": 50}),
                                 (400, {"ok": False, "error": "config unreadable"}))
                self.assertEqual(self.config.read_text(), content)
                self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])

    def test_post_bad_body_values_and_expiry_are_rejected_without_writes(self):
        before = self.config.read_bytes()
        invalid = [None, [], {}, {"id": 1, "balance": 1}, {"id": "missing", "balance": 1},
                   {"id": "openai"},
                   *({"id": "openai", "balance": balance} for balance in
                     (-1, 100000.01, True, None, "10", [], float("nan"), float("inf"))),
                   *({"id": "openai", "balance": 10, "expires": expires} for expires in
                     (None, 17, "2026-11-24", "2026-11-23", "2026-02-30", "2026-12-1", "2026-12-01T00:00:00Z"))]
        for update in invalid:
            with self.subTest(update=update):
                code, body = self.post_anchor(update)
                self.assertEqual(code, 400)
                self.assertFalse(body["ok"])
                self.assertLess(len(body["error"]), 40)
                self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(list(self.home.glob("credits.json.bak-*")), [])
        self.urlopen.assert_not_called()

    def test_post_accepts_balance_bounds_and_requires_expiry_without_live_grant(self):
        for balance in (0, 100000):
            with self.subTest(balance=balance):
                self.assertEqual(self.post_anchor({"id": "openai", "balance": balance})[0], 200)
                self.assertEqual(json.loads(self.config.read_text())["providers"]["openai"]["anchor"]["remaining"], balance)
        self.data["providers"]["openai"]["grants"] = []
        self.save_config()
        before = self.config.read_bytes()
        self.assertEqual(self.post_anchor({"id": "openai", "balance": 50}),
                         (400, {"ok": False, "error": "no live grant"}))
        self.assertEqual(self.config.read_bytes(), before)

    def test_post_invalid_or_oversize_json_and_content_length_are_rejected(self):
        headers = {"Host": "localhost:8737", "X-Widget": "1"}
        for body, length in ((b"not json", "8"), (b"\xff", "1"), (b"{}", "4097"),
                             (b"{}", "-1"), (b"{}", "invalid"), (b"{}", "0"), (b"{}", "3")):
            with self.subTest(body=body, length=length):
                self.assertEqual(self.request("POST", "/api/credits/anchor", {**headers, "Content-Length": length}, body),
                                 (400, b'{"ok":false,"error":"invalid body"}'))
        self.assertEqual(self.request("POST", "/api/credits/anchor", headers)[0], 400)

    def test_post_anchor_requires_widget_header_local_host_and_no_origin(self):
        before = self.config.read_bytes()
        for headers in ({"Host": "localhost:8737"},
                        {"Host": "attacker.example", "X-Widget": "1"},
                        {"Host": "localhost:8737", "X-Widget": "1", "Origin": "http://localhost"}):
            with self.subTest(headers=headers):
                self.assertEqual(self.post_anchor({"id": "openai", "balance": 50}, headers),
                                 (403, {"ok": False, "error": "forbidden"}))
        self.assertEqual(self.config.read_bytes(), before)

    def test_post_today_and_anchor_seconds_use_bangkok_date(self):
        self.clock.return_value = server.credit_timestamp("2026-11-24T18:00:00.987654Z")
        self.assertEqual(self.post_anchor({"id": "anthropic", "balance": 10, "expires": "2026-11-25"})[0], 400)
        code, _ = self.post_anchor({"id": "anthropic", "balance": 10, "expires": "2026-11-26"})
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(self.config.read_text())["providers"]["anthropic"]["anchor"]["at"],
                         "2026-11-25T01:00:00+07:00")
        self.assertTrue(self.config.with_name("credits.json.bak-2026-11-25").exists())

    def test_openai_baseline_subtracts_only_anchor_bucket_and_floors_that_bucket(self):
        self.key.write_text("fixture-admin-key")
        data = self.data["providers"]["openai"]
        data["anchor"]["at"] = "2026-11-20T12:00:00Z"
        anchor = server.credit_timestamp(data["anchor"]["at"])
        midnight = server.credit_timestamp("2026-11-20T00:00:00Z")
        body = self.cost_page(500, end_time=midnight)
        current = self.cost_page(3, 4, 99, end_time=midnight + 86400)["data"][0]
        current["start_time"] = midnight
        current["results"][-1]["amount"]["currency"] = "eur"
        body["data"] += [current, *self.cost_page(5, end_time=midnight + 2 * 86400)["data"]]
        body["data"][-1]["start_time"] = midnight + 86400
        self.urlopen.side_effect = lambda *args, **kwargs: Response(body)
        for baseline, expected in ((None, 12), (2, 10), (10, 5), (0, 12)):
            with self.subTest(baseline=baseline):
                if baseline is None:
                    data["anchor"].pop("costs_day_baseline", None)
                else:
                    data["anchor"]["costs_day_baseline"] = baseline
                self.save_config()
                row = self.providers()["openai"]
                self.assertEqual(row["spent_since_anchor"], expected)
                self.assertEqual(row["spend_source"], "openai_costs")
        self.assertEqual(self.urlopen.call_count, 4)
        self.assertEqual(server.openai_credit_spend(anchor, 0), 12)
        self.assertEqual(self.urlopen.call_count, 4)

    def test_credits_route_ledgers_deduplicate_skip_bad_and_pre_anchor(self):
        code, body = self.request("GET", "/api/credits")
        self.assertEqual(code, 200)
        result = json.loads(body)
        self.assertEqual(result["updated_at"], self.now)
        claude, openai = result["providers"]
        self.assertAlmostEqual(claude["spent_since_anchor"], 2.55)
        self.assertAlmostEqual(claude["remaining"], 197.4)
        self.assertEqual(claude["granted"], 200)
        self.assertEqual(claude["extra"], 9.07)
        self.assertEqual(claude["spend_source"], "ledger")
        self.assertIn("Upper bound:", claude["note"])
        self.assertEqual(claude["type"], "anthropic")
        self.assertEqual(openai["type"], "openai")
        self.assertEqual(claude["anchor_at"], self.anchor)
        self.assertEqual(claude["stale_days"], 4)
        self.assertEqual(claude["console"], "https://example.com/claude")
        self.assertEqual(openai["next_expiry"], {"date": "2026-11-28T00:00:00Z", "amount": 27.42})
        self.assertEqual(openai["granted"], 116)
        self.urlopen.assert_not_called()

    def test_null_cost_is_explicitly_partial_upper_bound(self):
        row = self.providers()["openai"]
        self.assertEqual(row["spend_source"], "ledger")
        self.assertIn("Upper bound:", row["note"])
        self.assertEqual(row["spent_since_anchor"], 1.25)
        self.assertAlmostEqual(row["remaining"], 88.83)
        self.assertIn("unknown cost", row["note"])
        self.assertTrue(row["note"].startswith("Fixture note."))

    def test_costs_two_pages_and_thirty_minute_cache(self):
        self.key.write_text("fixture-admin-key\n")
        pages = [self.cost_page(2.25, 0.5, has_more=True, next_page="page two/+"), self.cost_page(1)]
        self.urlopen.side_effect = lambda *args, **kwargs: Response(pages.pop(0))
        row = self.providers()["openai"]
        self.assertEqual(row["spend_source"], "openai_costs")
        self.assertEqual(row["spent_since_anchor"], 3.75)
        self.assertAlmostEqual(row["remaining"], 86.33)
        self.assertNotIn("unknown cost", row["note"])
        calls = self.urlopen.call_args_list
        self.assertEqual(len(calls), 2)
        first, second = [call.args[0] for call in calls]
        self.assertEqual(first.get_header("Authorization"), "Bearer fixture-admin-key")
        self.assertEqual(parse_qs(urlparse(first.full_url).query), {
            "start_time": [str(int(server.credit_timestamp(self.anchor)))], "bucket_width": ["1d"], "limit": ["180"]})
        self.assertEqual(parse_qs(urlparse(second.full_url).query)["page"], ["page two/+"])
        self.clock.return_value += 1799
        self.assertEqual(self.providers()["openai"]["spent_since_anchor"], 3.75)
        self.assertEqual(self.urlopen.call_count, 2)
        self.clock.return_value += 1
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": [], "has_more": False})
        self.assertEqual(self.providers()["openai"]["spent_since_anchor"], 0)
        self.assertEqual(self.urlopen.call_count, 3)

    def test_costs_failure_or_invalid_pages_fall_back_without_key_in_response(self):
        self.key.write_text("fixture-admin-key")
        for failure in [URLError("fixture-admin-key"),
                        [self.cost_page(50, has_more=True, next_page="p"),
                         URLError("fixture-admin-key")],
                        [{"data": [], "has_more": True, "next_page": None}],
                        [self.cost_page(None)]]:
            with self.subTest(failure=type(failure).__name__):
                server._costs_cache.update(at=0, key=None, spent=None, ttl=0)
                if isinstance(failure, list):
                    def respond(*args, **kwargs):
                        value = failure.pop(0)
                        if isinstance(value, Exception):
                            raise value
                        return Response(value)
                    self.urlopen.side_effect = respond
                else:
                    self.urlopen.side_effect = failure
                code, body = self.request("GET", "/api/credits")
                self.assertEqual(code, 200)
                row = json.loads(body)["providers"][1]
                self.assertEqual(row["spend_source"], "ledger")
                self.assertIn("Upper bound:", row["note"])
                self.assertEqual(row["spent_since_anchor"], 1.25)
                self.assertNotIn(b"fixture-admin-key", body)

    def test_anchor_or_key_change_invalidates_costs_cache(self):
        self.key.write_text("fixture-admin-key")
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": [], "has_more": False})
        self.providers()
        self.data["providers"]["openai"]["anchor"]["at"] = "2026-11-21T00:00:00Z"
        self.save_config()
        self.providers()
        self.key.write_text("rotated-fixture-key")
        self.providers()
        self.assertEqual(self.urlopen.call_count, 3)

    def test_zero_floor_no_future_expiry_and_missing_config(self):
        self.data["providers"]["anthropic"]["anchor"]["promo_remaining"] = 1
        self.data["providers"]["anthropic"]["grants"] = []
        self.save_config()
        row = self.providers()["anthropic"]
        self.assertEqual(row["remaining"], 0)
        self.assertIsNone(row["next_expiry"])
        self.config.rename(self.home / ("credits.removed-" + uuid.uuid4().hex))
        self.assertEqual(json.loads(self.request("GET", "/api/credits")[1]),
                         {"providers": [], "archived": [], "checker": EMPTY_CHECKER})

    def test_credits_host_guard_and_bad_config(self):
        self.assertEqual(self.request("GET", "/api/credits", {"Host": "attacker.example"})[0], 403)
        self.config.write_text("malformed")
        code, body = self.request("GET", "/api/credits")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body), {"providers": [], "archived": [], "checker": EMPTY_CHECKER,
                                           "error": "config unreadable"})

    def test_default_config_and_ledger_directories(self):
        fleet = self.home / "Dropbox/Macbook Pro/Happlen/agents/infra/fleet/api-credits"
        local = self.home / ".local/state/api-credits/ledger"
        (fleet / "ledger").mkdir(parents=True)
        local.mkdir(parents=True)
        (fleet / "credits.json").write_text(self.config.read_text())
        (fleet / "ledger/a.jsonl").write_text(self.entry("anthropic", 3) + "\n")
        (local / "b.jsonl").write_text(self.entry("anthropic", 4) + "\n")
        with patch.dict(os.environ):
            os.environ.pop("CREDITS_CONFIG", None)
            os.environ.pop("API_CREDITS_LEDGER_DIRS", None)
            self.assertEqual(self.providers()["anthropic"]["spent_since_anchor"], 7)

    def test_real_grant_shape_after_november_expiry_and_spend_order(self):
        self.clean_ledgers()
        self.data["providers"]["openai"]["anchor"] = {"at": "2026-11-21T11:45:00+07:00", "remaining": 90.08}
        self.data["providers"]["openai"]["grants"] = [
            {"name": "ChatGPT Pro API credit", "amount": 51, "remaining": 51,
             "expires": "2026-12-06T00:00:00+07:00"},
            {"name": "grant Jun 2026", "amount": 50, "remaining": 28.67,
             "expires": "2026-11-28T00:00:00+07:00"},
            {"name": "grant May 2026", "amount": 10, "remaining": 10,
             "expires": "2027-06-01T00:00:00+07:00"},
            {"name": "grant May 2026", "amount": 5, "remaining": 0.41,
             "expires": "2027-06-01T00:00:00+07:00"}]
        self.save_config()
        self.write_ledger([self.entry("openai", 10, "2026-11-22T00:00:00Z")])
        self.clock.return_value = server.credit_timestamp("2026-11-29")
        row = self.providers()["openai"]
        self.assertAlmostEqual(row["remaining"], 61.41)
        self.assertEqual(row["granted"], 66)
        self.assertEqual(row["next_expiry"], {"date": "2026-12-06T00:00:00+07:00", "amount": 51})
        self.write_ledger([self.entry("openai", 40, "2026-11-22T00:00:00Z")])
        row = self.providers()["openai"]
        self.assertAlmostEqual(row["remaining"], 50.08)
        self.assertAlmostEqual(row["next_expiry"]["amount"], 39.67)
        self.clock.return_value = server.credit_timestamp("2026-12-07")
        row = self.providers()["openai"]
        self.assertAlmostEqual(row["remaining"], 10.41)
        self.assertEqual(row["granted"], 15)
        self.assertEqual(row["next_expiry"], {"date": "2027-06-01T00:00:00+07:00", "amount": 10})
        self.clock.return_value = server.credit_timestamp("2027-06-02")
        row = self.providers()["openai"]
        self.assertEqual((row["remaining"], row["granted"], row["next_expiry"]), (0, 0, None))

    def test_anthropic_only_claude_api_spends_latest_expiry_promo_bucket(self):
        self.clean_ledgers()
        self.data["providers"]["anthropic"]["grants"].insert(0, {
            "amount": 50, "expires": "2026-11-28T00:00:00Z"})
        self.save_config()
        lines = [json.loads(self.entry("anthropic", amount)) for amount in (1, 3, 4)]
        lines[1]["tool"], lines[2]["tool"] = "claude_cli", "agent_sdk"
        self.write_ledger([json.dumps(line) for line in lines])
        row = self.providers()["anthropic"]
        self.assertEqual(row["spent_since_anchor"], 1)
        self.assertEqual(row["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", row["note"])
        self.assertAlmostEqual(row["remaining"], 198.95)
        self.assertEqual(row["next_expiry"], {"date": "2026-12-09T00:00:00Z", "amount": 198.95})
        self.assertEqual(row["granted"], 200)
        self.clock.return_value = server.credit_timestamp("2026-11-29")
        self.assertEqual(self.providers()["anthropic"]["granted"], 200)
        self.clock.return_value = server.credit_timestamp("2026-12-10")
        row = self.providers()["anthropic"]
        self.assertEqual((row["remaining"], row["granted"], row["next_expiry"]), (0, 0, None))
        self.assertEqual(row["extra"], 9.07)

    def test_promo_tools_and_provenance_use_same_anchor_and_dedup_rules(self):
        self.assertEqual(server.PROMO_CREDIT_TOOLS, ("claude_api", "claude_api_agent", "research.mjs"))
        self.clean_ledgers()
        data = self.data["providers"]["anthropic"]
        data.update(org="user.kkpk · Example Org (a1b2c3d4)", ledger_account="anthropic")
        data["anchor"].update(at="2026-11-21T00:00:00Z", promo_remaining=199.93)
        self.save_config()
        agent = {**json.loads(self.account_entry("anthropic", 176.81, tool="claude_api_agent")),
                 "id": "agent-fixture"}
        lines = [self.account_entry("anthropic", 10.07), json.dumps(agent),
                 self.account_entry("anthropic", 0, tool="research.mjs")]
        for tool in server.PROMO_CREDIT_TOOLS:
            lines += [self.account_entry("anthropic", 99, ts=data["anchor"]["at"], tool=tool),
                      self.account_entry("anthropic", 99, ts=self.anchor, tool=tool)]
        for tool in ("claude_cli", "agent_sdk", "unrelated"):
            lines += [self.account_entry("anthropic", 100, tool=tool),
                      self.account_entry("anthropic", None, tool=tool)]
        self.write_ledger(lines)
        (self.dirs[1] / "replica.jsonl").write_text(
            json.dumps(agent, sort_keys=True, separators=(",", ":")) + "\n")
        code, body = self.request("GET", "/api/credits")
        self.assertEqual(code, 200)
        row = json.loads(body)["providers"][0]
        self.assertEqual(row["org"], data["org"])
        self.assertEqual(row["account"], "kkpk")
        self.assertEqual(row["anchor_balance"], 199.93)
        self.assertEqual(row["spent_by_tool"], {"claude_api_agent": 176.81, "claude_api": 10.07})
        self.assertAlmostEqual(row["spent_since_anchor"], 186.88)
        self.assertAlmostEqual(sum(row["spent_by_tool"].values()), row["spent_since_anchor"])
        self.assertAlmostEqual(row["remaining"], 13.05)
        self.assertEqual(row["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", row["note"])
        self.assertAlmostEqual(row["next_expiry"]["amount"], 13.05)
        self.assertEqual(row["extra"], 9.07)

    def test_research_spend_and_provenance_are_scoped_to_each_console_account(self):
        self.clean_ledgers()
        self.add_claude_organization()
        providers = self.data["providers"]
        mahidol = json.loads(json.dumps(providers["anthropic"]))
        mahidol.update(type="anthropic", ledger_account="anthropic-mahidol",
                       label="Claude API · mahidol", org="heng.mahidol · Mahidol Organization")
        mahidol["anchor"]["promo_remaining"] = 486.33
        mahidol["grants"][0]["amount"] = 500
        custom = json.loads(json.dumps(providers["anthropic"]))
        custom.update(type="anthropic", ledger_account="custom-console")
        providers.update(anthropic_mahidol=mahidol, custom=custom)
        self.save_config()
        research = self.account_entry("anthropic-mahidol", 83.56, tool="research.mjs")
        self.write_ledger([self.account_entry("anthropic", 2, tool="claude_api_agent"),
                           self.account_entry("anthropic-pho", 3, tool="research.mjs"),
                           research, self.account_entry("custom-console", 4),
                           self.account_entry("anthropic-mahidol", 99, tool="agent_sdk"),
                           self.account_entry("anthropic-mahidol", 99, tool="claude_cli")])
        (self.dirs[1] / "replica.jsonl").write_text(research + "\n")
        rows = self.providers()
        for identifier, account, tools in (
                ("anthropic", "kkpk", {"claude_api_agent": 2}),
                ("anthropic_pho", "pho", {"research.mjs": 3}),
                ("anthropic_mahidol", "mahidol", {"research.mjs": 83.56}),
                ("custom", "custom-console", {"claude_api": 4})):
            with self.subTest(identifier=identifier):
                row = rows[identifier]
                self.assertEqual(row["account"], account)
                self.assertEqual(row["spent_by_tool"], tools)
                self.assertEqual(row["spent_since_anchor"], sum(tools.values()))
                self.assertEqual(row["anchor_balance"], providers[identifier]["anchor"]["promo_remaining"])
                self.assertEqual(row["spend_source"], "ledger")
                self.assertNotIn("Upper bound:", row["note"])
        self.assertEqual(rows["anthropic_mahidol"]["org"], mahidol["org"])
        self.assertAlmostEqual(rows["anthropic_mahidol"]["remaining"], 402.77)

    def test_new_promo_tools_with_unknown_cost_still_mark_only_matching_account_partial(self):
        self.clean_ledgers()
        self.add_claude_organization()
        for tool in ("claude_api_agent", "research.mjs"):
            with self.subTest(tool=tool):
                self.write_ledger([self.account_entry("anthropic-pho", None, tool=tool),
                                   self.account_entry("anthropic-pho", 1.25, tool=tool)])
                rows = self.providers()
                self.assertEqual(rows["anthropic_pho"]["spend_source"], "ledger")
                self.assertIn("Upper bound:", rows["anthropic_pho"]["note"])
                self.assertEqual(rows["anthropic_pho"]["spent_by_tool"], {tool: 1.25})
                self.assertEqual(rows["anthropic_pho"]["spent_since_anchor"], 1.25)
                self.assertEqual(rows["anthropic"]["spend_source"], "ledger")
                self.assertNotIn("Upper bound:", rows["anthropic"]["note"])
                self.assertEqual(rows["anthropic"]["spent_by_tool"], {})
                self.assertEqual(rows["openai"]["spend_source"], "ledger")
                self.assertNotIn("Upper bound:", rows["openai"]["note"])

    def test_credit_org_is_optional_and_openai_anchor_balance_is_metadata_only(self):
        for org in (None, "", 17, [], {}, True):
            with self.subTest(org=org):
                for data in self.data["providers"].values():
                    data["org"] = org
                self.save_config()
                for row in self.providers().values():
                    self.assertNotIn("org", row)
        for data in self.data["providers"].values():
            data["org"] = "Fixture organization"
        self.save_config()
        rows = self.providers()
        self.assertEqual(rows["anthropic"]["org"], "Fixture organization")
        self.assertEqual(rows["anthropic"]["account"], "kkpk")
        self.assertEqual(rows["anthropic"]["anchor_balance"], 199.95)
        self.assertEqual(rows["openai"]["org"], "Fixture organization")
        self.assertEqual(rows["openai"]["anchor_balance"], 90.08)
        self.assertNotIn("account", rows["openai"])
        self.assertNotIn("spent_by_tool", rows["openai"])
        anchor = self.data["providers"]["openai"]["anchor"]
        for balance in (0, 90, None, "90.08", True, [], float("nan"), float("inf")):
            with self.subTest(balance=balance):
                anchor["remaining"] = balance
                self.save_config()
                row = self.providers()["openai"]
                if type(balance) in (int, float) and balance in (0, 90):
                    self.assertEqual(row["anchor_balance"], balance)
                else:
                    self.assertNotIn("anchor_balance", row)
                self.assertAlmostEqual(row["remaining"], 88.83)
        anchor.pop("remaining")
        self.save_config()
        self.assertNotIn("anchor_balance", self.providers()["openai"])

    def test_empty_or_malformed_ledger_marks_both_providers_partial(self):
        for content in ("", "not json\n", "[]\n", "\n"):
            with self.subTest(content=content):
                self.clean_ledgers()
                (self.dirs[0] / "bad.jsonl").write_text(content)
                for row in self.providers().values():
                    self.assertEqual(row["spend_source"], "ledger")
                    self.assertIn("Upper bound:", row["note"])
                    self.assertEqual(row["spent_since_anchor"], 0)

    def test_invalid_cost_or_timestamp_is_ignored_and_marks_affected_provider_partial(self):
        valid = json.loads(self.entry("openai", 7))
        cases = [{**valid, "usd": value} for value in (None, "1.5", -3, True, float("nan"))]
        cases += [{key: value for key, value in valid.items() if key != "usd"},
                  {**valid, "ts": "invalid"}, {**valid, "ts": None},
                  {key: value for key, value in valid.items() if key != "ts"}]
        for entry in cases:
            with self.subTest(entry=entry):
                self.clean_ledgers()
                self.write_ledger([json.dumps(entry)])
                rows = self.providers()
                self.assertEqual(rows["openai"]["spend_source"], "ledger")
                self.assertIn("Upper bound:", rows["openai"]["note"])
                self.assertEqual(rows["openai"]["spent_since_anchor"], 0)
                self.assertEqual(rows["anthropic"]["spend_source"], "ledger")
                self.assertNotIn("Upper bound:", rows["anthropic"]["note"])

    def test_timestamps_normalize_on_python_39_and_date_only_is_bangkok(self):
        expected = datetime(2026, 11, 21, 0, 0, tzinfo=timezone.utc).timestamp()
        for value in ("2026-11-21T00:00:00Z", "2026-11-21T07:00:00+07:00",
                      "2026-11-21T07:00:00+0700", "2026-11-21T00:00:00"):
            self.assertEqual(server.credit_timestamp(value), expected)
        for digits in ("1", "12", "123", "1234", "12345", "123456", "123456789012"):
            value = "2026-11-21T07:00:00." + digits + "+0700"
            self.assertAlmostEqual(server.credit_timestamp(value), expected + float("0." + digits[:6]), places=5)
        self.assertEqual(server.credit_timestamp("2026-11-21"), expected - 7 * 3600)
        self.clean_ledgers()
        self.write_ledger([self.entry("openai", 1, value) for value in (
            "2026-11-21T07:00:00.1+0700", "2026-11-21T00:00:00.123456789Z", "2026-11-21")])
        row = self.providers()["openai"]
        self.assertEqual((row["spent_since_anchor"], row["spend_source"]), (3, "ledger"))

    def test_ledger_deduplicates_uuid_across_serializations_and_raw_lines_without_id(self):
        self.clean_ledgers()
        first = {**json.loads(self.entry("openai", 3)), "id": "fixture-uuid"}
        second = {**first, "id": "another-uuid", "usd": 4}
        raw = self.entry("openai", 2)
        self.write_ledger([json.dumps(first), json.dumps(second), raw])
        (self.dirs[1] / "replica.jsonl").write_text(
            json.dumps(first, sort_keys=True, indent=None, separators=(",", ":")) + "\n" + raw + "\n")
        row = self.providers()["openai"]
        self.assertEqual((row["spent_since_anchor"], row["spend_source"]), (9, "ledger"))

    def test_invalid_duplicate_id_record_still_marks_ledger_partial(self):
        self.clean_ledgers()
        entry = {**json.loads(self.entry("openai", 3)), "id": "fixture-uuid"}
        self.write_ledger([json.dumps(entry), json.dumps({**entry, "ts": "invalid"}),
                           json.dumps({**entry, "usd": -2})])
        row = self.providers()["openai"]
        self.assertEqual((row["spent_since_anchor"], row["spend_source"]), (3, "ledger"))
        self.assertIn("Upper bound:", row["note"])

    def test_costs_failure_is_cached_five_minutes_and_network_does_not_hold_lock(self):
        self.key.write_text("fixture-admin-key")
        lock_available = []
        def fail(*args, **kwargs):
            acquired = server._credits_lock.acquire(blocking=False)
            lock_available.append(acquired)
            if acquired:
                server._credits_lock.release()
            raise URLError("fixture failure")
        self.urlopen.side_effect = fail
        self.assertEqual(self.providers()["openai"]["spend_source"], "ledger")
        self.assertIn("Upper bound:", self.providers()["openai"]["note"])
        self.assertEqual(lock_available, [True])
        self.clock.return_value += 299
        self.providers()
        self.assertEqual(self.urlopen.call_count, 1)
        self.clock.return_value += 1
        self.urlopen.side_effect = lambda *args, **kwargs: Response(self.cost_page(0))
        self.assertEqual(self.providers()["openai"]["spend_source"], "openai_costs")
        self.assertEqual(self.urlopen.call_count, 2)

    def test_costs_excludes_old_buckets_and_non_usd_amounts(self):
        self.key.write_text("fixture-admin-key")
        anchor = server.credit_timestamp(self.anchor)
        body = self.cost_page(2.5)
        body["data"] += self.cost_page(100, end_time=anchor)["data"]
        body["data"] += self.cost_page(200, end_time=anchor - 1)["data"]
        body["data"] += self.cost_page(None, currency="eur")["data"]
        body["data"] += self.cost_page(300, currency="")["data"]
        body["data"] += self.cost_page(None, currency=None)["data"]
        self.urlopen.side_effect = lambda *args, **kwargs: Response(body)
        self.assertEqual(self.providers()["openai"]["spent_since_anchor"], 2.5)

    def test_costs_redirect_is_refused_without_sending_authorization_to_new_host(self):
        self.key.write_text("fixture-admin-key")
        requests = []
        class RedirectTransport(server.urllib.request.HTTPSHandler):
            def https_open(self, request):
                requests.append(request)
                headers = Message()
                headers["Location"] = "https://attacker.example/collect"
                response = addinfourl(io.BytesIO(b""), headers, request.full_url, code=302)
                response.msg = "Found"
                return response
        opener = server.urllib.request.build_opener(server.NoCreditRedirects(), RedirectTransport())
        with patch.object(server, "_credits_opener", opener):
            row = self.providers()["openai"]
        self.assertEqual(row["spend_source"], "ledger")
        self.assertIn("Upper bound:", row["note"])
        self.assertEqual(len(requests), 1)
        self.assertEqual(urlparse(requests[0].full_url).hostname, "api.openai.com")

    def test_bad_provider_or_grant_returns_only_error_without_breaking_other_provider(self):
        original = json.loads(json.dumps(self.data["providers"]["anthropic"]))
        for broken in (None, {**original, "anchor": {}}, {**original, "grants": [None]},
                       {**original, "grants": [{"amount": -1, "expires": "2026-12-09"}]},
                       {**original, "grants": [{"amount": 1, "expires": "invalid"}]}):
            with self.subTest(broken=broken):
                self.data["providers"]["anthropic"] = broken
                self.save_config()
                code, body = self.request("GET", "/api/credits")
                self.assertEqual(code, 200)
                bad, good = json.loads(body)["providers"]
                self.assertLess(len(bad["error"]), 40)
                self.assertFalse(set(bad) & {"remaining", "granted", "spent_since_anchor", "extra", "stale_days"})
                self.assertAlmostEqual(good["remaining"], 88.83)
        self.data["providers"]["anthropic"] = original
        self.data["providers"]["openai"]["grants"] = "broken"
        self.save_config()
        rows = self.providers()
        self.assertAlmostEqual(rows["anthropic"]["remaining"], 197.4)
        self.assertIn("error", rows["openai"])

    def test_empty_or_invalid_config_is_http_200_with_config_error(self):
        for content in ("", "malformed", "[]", "null", '{"providers": []}', '{}'):
            with self.subTest(content=content):
                self.config.write_text(content)
                code, body = self.request("GET", "/api/credits")
                self.assertEqual(code, 200)
                self.assertEqual(json.loads(body), {"providers": [], "archived": [], "checker": EMPTY_CHECKER,
                                                   "error": "config unreadable"})

    def add_claude_organization(self):
        original = self.data["providers"]["anthropic"]
        original["label"] = "Claude API · kkpk"
        second = json.loads(json.dumps(original))
        second.update(type="anthropic", ledger_account="anthropic-pho", label="Claude API · pho")
        second["anchor"].update(promo_remaining=200, purchased_remaining=1.5)
        self.data["providers"] = {"anthropic": original, "anthropic_pho": second,
                                  "openai": self.data["providers"]["openai"]}
        self.save_config()

    def account_entry(self, account, usd, ts="2026-11-21T01:00:00Z", tool="claude_api"):
        entry = json.loads(self.entry("anthropic", usd, ts))
        entry.update(account=account, tool=tool)
        return json.dumps(entry)

    def test_multiple_claude_orgs_route_explicit_and_legacy_accounts_independently(self):
        self.clean_ledgers()
        self.add_claude_organization()
        pho = self.account_entry("anthropic-pho", 3)
        self.write_ledger([self.entry("anthropic", 2), self.account_entry("anthropic", 1.25), pho,
                           self.account_entry("anthropic-pho", 50, ts="2026-11-19T00:00:00Z"),
                           self.account_entry("anthropic-pho", 90, tool="agent_sdk"),
                           self.account_entry("unconfigured-org", 7), self.entry("openai", 1.5)])
        (self.dirs[1] / "replica.jsonl").write_text(pho + "\n")
        code, body = self.request("GET", "/api/credits")
        self.assertEqual(code, 200)
        rows = json.loads(body)["providers"]
        self.assertEqual([row["id"] for row in rows], ["anthropic", "anthropic_pho", "openai"])
        self.assertEqual([row["type"] for row in rows], ["anthropic", "anthropic", "openai"])
        self.assertEqual([row["label"] for row in rows], ["Claude API · kkpk", "Claude API · pho", "OpenAI API"])
        self.assertEqual([row["spent_since_anchor"] for row in rows], [3.25, 3, 1.5])
        for row, expected in zip(rows, (196.7, 197, 88.58)):
            self.assertAlmostEqual(row["remaining"], expected)
            self.assertEqual(row["spend_source"], "ledger")
            self.assertNotIn("Upper bound:", row["note"])
            self.assertAlmostEqual(row["next_expiry"]["amount"], expected if row["type"] == "anthropic" else 27.17)
        self.assertEqual(rows[0]["extra"], 9.07)
        self.assertEqual(rows[1]["extra"], 1.5)
        self.urlopen.assert_not_called()

    def test_provider_config_order_is_preserved_including_error_rows(self):
        self.add_claude_organization()
        providers = self.data["providers"]
        self.data["providers"] = {key: providers[key] for key in ("openai", "anthropic_pho", "anthropic")}
        self.data["providers"]["anthropic_pho"]["grants"] = "invalid"
        self.save_config()
        rows = server.fetch_credits()["providers"]
        self.assertEqual([row["id"] for row in rows], ["openai", "anthropic_pho", "anthropic"])
        self.assertEqual(rows[1]["type"], "anthropic")
        self.assertEqual(rows[1]["label"], "Claude API · pho")
        self.assertEqual(rows[1]["error"], "invalid grant")
        self.assertNotIn("remaining", rows[1])
        self.assertIn("remaining", rows[0])
        self.assertIn("remaining", rows[2])

    def test_any_provider_id_uses_explicit_type_for_grants_and_ledger_matching(self):
        self.clean_ledgers()
        anthropic, openai = self.data["providers"].values()
        self.data["providers"] = {"org A / promo": {**anthropic, "type": "anthropic"},
                                  "api-budget": {**openai, "type": "openai"}}
        self.save_config()
        self.write_ledger([self.entry("anthropic", 2), self.entry("openai", 3)])
        rows = self.providers()
        self.assertEqual(list(rows), ["org A / promo", "api-budget"])
        self.assertEqual(rows["org A / promo"]["type"], "anthropic")
        self.assertAlmostEqual(rows["org A / promo"]["remaining"], 197.95)
        self.assertEqual(rows["api-budget"]["type"], "openai")
        self.assertAlmostEqual(rows["api-budget"]["remaining"], 87.08)
        self.assertEqual(rows["api-budget"]["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", rows["api-budget"]["note"])

    def test_custom_openai_id_still_prefers_costs_api_and_falls_back_to_ledger(self):
        openai = self.data["providers"].pop("openai")
        self.data["providers"]["api-budget"] = {**openai, "type": "openai"}
        self.save_config()
        self.key.write_text("fixture-admin-key")
        self.urlopen.side_effect = lambda *args, **kwargs: Response(self.cost_page(2))
        row = self.providers()["api-budget"]
        self.assertEqual(row["spend_source"], "openai_costs")
        self.assertEqual(row["spent_since_anchor"], 2)
        self.assertAlmostEqual(row["remaining"], 88.08)
        self.clock.return_value += server.COSTS_CACHE_SECONDS
        self.urlopen.side_effect = URLError("fixture failure")
        row = self.providers()["api-budget"]
        self.assertEqual(row["spend_source"], "ledger")
        self.assertIn("Upper bound:", row["note"])
        self.assertEqual(row["spent_since_anchor"], 1.25)
        self.assertAlmostEqual(row["remaining"], 88.83)

    def test_default_ledger_account_and_each_provider_anchor_apply_with_shared_account(self):
        self.clean_ledgers()
        self.add_claude_organization()
        second = self.data["providers"]["anthropic_pho"]
        second.pop("ledger_account")
        second["anchor"]["at"] = "2026-11-21T00:00:00Z"
        self.save_config()
        self.write_ledger([self.entry("anthropic", 5, "2026-11-20T12:00:00Z"),
                           self.account_entry("anthropic", 2), self.account_entry("anthropic-pho", 9)])
        rows = self.providers()
        self.assertEqual(rows["anthropic"]["spent_since_anchor"], 7)
        self.assertEqual(rows["anthropic_pho"]["spent_since_anchor"], 2)
        self.assertEqual(rows["anthropic_pho"]["remaining"], 198)

    def test_partial_ledger_cost_marks_only_matching_claude_account(self):
        self.clean_ledgers()
        self.add_claude_organization()
        self.write_ledger([self.account_entry("anthropic-pho", None), self.entry("anthropic", 2)])
        rows = self.providers()
        self.assertEqual(rows["anthropic_pho"]["spend_source"], "ledger")
        self.assertIn("Upper bound:", rows["anthropic_pho"]["note"])
        self.assertEqual(rows["anthropic"]["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", rows["anthropic"]["note"])
        self.assertEqual(rows["openai"]["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", rows["openai"]["note"])
        self.write_ledger([self.account_entry(None, 1)])
        rows = self.providers()
        self.assertEqual(rows["anthropic"]["spend_source"], "ledger")
        self.assertIn("Upper bound:", rows["anthropic"]["note"])
        self.assertEqual(rows["anthropic_pho"]["spend_source"], "ledger")
        self.assertIn("Upper bound:", rows["anthropic_pho"]["note"])
        self.assertEqual(rows["openai"]["spend_source"], "ledger")
        self.assertNotIn("Upper bound:", rows["openai"]["note"])

    def test_custom_claude_provider_expiry_keeps_purchased_extra(self):
        self.add_claude_organization()
        self.clock.return_value = server.credit_timestamp("2026-12-10")
        row = self.providers()["anthropic_pho"]
        self.assertEqual((row["remaining"], row["granted"], row["next_expiry"]), (0, 0, None))
        self.assertEqual(row["extra"], 1.5)

    def test_invalid_type_or_account_is_isolated_to_its_provider(self):
        self.add_claude_organization()
        original = json.loads(json.dumps(self.data["providers"]["anthropic_pho"]))
        for fields, reason, expected_type in (({"type": "unsupported"}, "invalid type", None),
                                              ({"type": []}, "invalid type", None),
                                              ({"type": None}, "invalid type", None),
                                              ({"type": 17}, "invalid type", None),
                                              ({"type": True}, "invalid type", None),
                                              ({"type": "unsupported", "label": ""}, "invalid type", None),
                                              ({"ledger_account": None}, "invalid ledger account", "anthropic"),
                                              ({"ledger_account": ""}, "invalid ledger account", "anthropic"),
                                              ({"label": 17}, "invalid provider", "anthropic"),
                                              ({"label": None}, "invalid provider", "anthropic")):
            with self.subTest(fields=fields):
                second = {**original, **fields}
                self.data["providers"]["anthropic_pho"] = second
                self.save_config()
                rows = self.providers()
                expected = {"id": "anthropic_pho", "console": original["console"], "error": reason, "removable": False,
                            "label": second["label"] if isinstance(second["label"], str) else "anthropic_pho"}
                if expected_type is not None:
                    expected["type"] = expected_type
                self.assertEqual(rows["anthropic_pho"], expected)
                self.assertAlmostEqual(rows["anthropic"]["remaining"], 197.4)
                self.assertAlmostEqual(rows["openai"]["remaining"], 88.83)

    def test_unknown_id_without_type_omits_type_and_keeps_configured_label(self):
        self.add_claude_organization()
        second = self.data["providers"]["anthropic_pho"]
        second.pop("type")
        self.save_config()
        self.assertEqual(self.providers()["anthropic_pho"], {
            "id": "anthropic_pho", "label": "Claude API · pho", "console": second["console"],
            "error": "invalid type", "removable": False})

    def test_invalid_explicit_type_never_falls_back_to_a_known_provider_id(self):
        for provider in ("anthropic", "openai"):
            data = self.data["providers"][provider]
            data["type"] = None
            self.save_config()
            with self.subTest(provider=provider):
                self.assertEqual(self.providers()[provider], {
                    "id": provider, "label": data["label"], "console": data["console"],
                    "error": "invalid type", "removable": False})
            data.pop("type")

    def test_error_label_without_configured_string_uses_id(self):
        self.data["providers"]["anthropic"] = None
        self.save_config()
        self.assertEqual(self.providers()["anthropic"], {
            "id": "anthropic", "type": "anthropic", "label": "anthropic", "error": "invalid provider", "removable": False})

    def anthropic_key(self, account="anthropic", value="fixture-anthropic-admin-key"):
        path = self.anthropic_keys / (account + "-admin.key")
        path.write_text(value)
        return path

    def anthropic_bucket(self, start, end, *amounts):
        return {"starting_at": start, "ending_at": end,
                "results": [{"amount": amount, "currency": "USD"} for amount in amounts]}

    def test_anthropic_completed_days_plus_ledger_windows_keep_ledger_provenance(self):
        self.clean_ledgers()
        self.anthropic_key()
        anchor = "2026-11-20T19:00:00+07:00"
        self.data["providers"]["anthropic"]["anchor"]["at"] = anchor
        self.save_config()
        buckets = [self.anthropic_bucket("2026-11-21T00:00:00Z", "2026-11-22T00:00:00Z", "12345.6"),
                   self.anthropic_bucket("2026-11-22T00:00:00Z", "2026-11-23T00:00:00Z", "100"),
                   self.anthropic_bucket("2026-11-24T00:00:00Z", "2026-11-25T00:00:00Z", "999999")]
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": buckets})
        entries = [self.entry("anthropic", 90, "2026-11-20T11:59:59Z"),
                   self.entry("anthropic", 1, anchor),
                   self.entry("anthropic", 2, "2026-11-20T13:00:00Z"),
                   self.entry("anthropic", 400, "2026-11-21T00:00:00Z"),
                   self.entry("anthropic", 500, "2026-11-22T12:00:00Z"),
                   self.entry("anthropic", 3, "2026-11-23T00:00:00Z"),
                   self.entry("anthropic", 4, "2026-11-24T11:00:00Z"),
                   self.entry("anthropic", 88, "2026-11-24T12:00:00Z"),
                   self.entry("anthropic", 89, "2026-11-24T13:00:00Z"),
                   self.account_entry("anthropic-pho", 50),
                   self.account_entry("anthropic", 50, tool="agent_sdk")]
        self.write_ledger(entries)
        (self.dirs[1] / "replica.jsonl").write_text(entries[6] + "\n")
        row = self.providers()["anthropic"]
        self.assertAlmostEqual(row["spent_since_anchor"], 134.456)
        self.assertAlmostEqual(row["remaining"], 65.494)
        self.assertEqual(row["spend_source"], "anthropic_cost_report")
        self.assertEqual(row["spend_note"], "cost report includes all org API usage")
        self.assertEqual(row["spent_by_tool"], {"claude_api": 1086})
        self.assertEqual(server.anthropic_credit_spend("anthropic", server.credit_timestamp(anchor)),
                         (124.456, server.credit_timestamp("2026-11-23T00:00:00Z")))
        self.assertEqual(self.urlopen.call_count, 1)

    def test_anthropic_pagination_headers_and_thirty_minute_cache(self):
        self.anthropic_key()
        pages = [
            {"data": [self.anthropic_bucket("2026-11-21T00:00:00Z", "2026-11-22T00:00:00Z", "12345.6")],
             "has_more": True, "next_page": "page two/+"},
            {"data": [self.anthropic_bucket("2026-11-22T00:00:00Z", "2026-11-23T00:00:00Z", "100", "50")],
             "has_more": False}]
        self.urlopen.side_effect = lambda *args, **kwargs: Response(pages.pop(0))
        anchor = server.credit_timestamp(self.anchor)
        expected = (124.956, server.credit_timestamp("2026-11-23T00:00:00Z"))
        self.assertEqual(server.anthropic_credit_spend("anthropic", anchor), expected)
        first, second = [call.args[0] for call in self.urlopen.call_args_list]
        self.assertEqual(urlparse(first.full_url).scheme, "https")
        self.assertEqual(urlparse(first.full_url).netloc, "api.anthropic.com")
        self.assertEqual(urlparse(first.full_url).path, "/v1/organizations/cost_report")
        self.assertEqual(parse_qs(urlparse(first.full_url).query), {
            "starting_at": ["2026-11-21T00:00:00Z"], "bucket_width": ["1d"], "limit": ["31"]})
        self.assertEqual(parse_qs(urlparse(second.full_url).query)["page"], ["page two/+"])
        self.assertEqual(first.get_header("X-api-key"), "fixture-anthropic-admin-key")
        self.assertEqual(first.get_header("Anthropic-version"), "2023-06-01")
        self.assertEqual([call.kwargs for call in self.urlopen.call_args_list], [{"timeout": 20}] * 2)
        self.clock.return_value += server.COSTS_CACHE_SECONDS - 1
        self.assertEqual(server.anthropic_credit_spend("anthropic", anchor), expected)
        self.assertEqual(self.urlopen.call_count, 2)
        self.clock.return_value += 1
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        self.assertEqual(server.anthropic_credit_spend("anthropic", anchor), (0, anchor + 86400))
        self.assertEqual(self.urlopen.call_count, 3)

    def test_anthropic_missing_empty_and_whitespace_keys_make_no_request(self):
        anchor = server.credit_timestamp(self.anchor)
        self.assertIsNone(server.anthropic_credit_spend("anthropic", anchor))
        for value in ("", " ", "\n\t", "fixture key", "fixture\nkey"):
            with self.subTest(value=value):
                self.anthropic_key(value=value)
                self.assertIsNone(server.anthropic_credit_spend("anthropic", anchor))
                row = self.providers()["anthropic"]
                self.assertEqual(row["spend_source"], "ledger")
                self.assertEqual(row["spent_since_anchor"], 2.55)
                self.assertNotIn("spend_note", row)
        self.urlopen.assert_not_called()

    def test_anthropic_default_key_directory_and_trimmed_key(self):
        default = self.home / ".secrets/api-credits"
        default.mkdir(parents=True)
        (default / "anthropic-admin.key").write_text("  fixture-default-admin-key\n")
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        with patch.dict(os.environ):
            os.environ.pop("ANTHROPIC_ADMIN_KEY_DIR", None)
            self.assertIsNotNone(server.anthropic_credit_spend("anthropic", server.credit_timestamp(self.anchor)))
        self.assertEqual(self.urlopen.call_args.args[0].get_header("X-api-key"), "fixture-default-admin-key")

    def test_anthropic_cache_and_key_files_are_scoped_per_ledger_account(self):
        anchor = server.credit_timestamp(self.anchor)
        for account in ("anthropic", "anthropic-pho", "anthropic-mahidol"):
            self.anthropic_key(account, "fixture-key-" + account)
        def respond(request, **kwargs):
            account = request.get_header("X-api-key").removeprefix("fixture-key-")
            amount = {"anthropic": "100", "anthropic-pho": "200", "anthropic-mahidol": "300"}[account]
            return Response({"data": [self.anthropic_bucket(
                "2026-11-21T00:00:00Z", "2026-11-22T00:00:00Z", amount)]})
        self.urlopen.side_effect = respond
        for _ in range(2):
            for account, amount in (("anthropic", 1), ("anthropic-pho", 2), ("anthropic-mahidol", 3)):
                self.assertEqual(server.anthropic_credit_spend(account, anchor)[0], amount)
        self.assertEqual(self.urlopen.call_count, 3)
        self.assertEqual(len(server._anthropic_costs_cache), 3)

    def test_anthropic_http_401_and_timeout_fall_back_without_exposing_secrets(self):
        self.anthropic_key()
        error = HTTPError("https://api.anthropic.com", 401, "fixture-anthropic-admin-key",
                          {"x-api-key": "fixture-anthropic-admin-key"}, None)
        self.addCleanup(error.close)
        for failure in (error, TimeoutError("fixture-anthropic-admin-key")):
            with self.subTest(failure=type(failure).__name__):
                server._anthropic_costs_cache.clear()
                self.urlopen.side_effect = failure
                with patch("sys.stdout", new_callable=io.StringIO) as stdout, \
                        patch("sys.stderr", new_callable=io.StringIO) as stderr:
                    code, body = self.request("GET", "/api/credits")
                self.assertEqual(code, 200)
                row = json.loads(body)["providers"][0]
                self.assertEqual(row["spend_source"], "ledger")
                self.assertEqual(row["spent_since_anchor"], 2.55)
                self.assertNotIn("spend_note", row)
                self.assertNotIn(b"fixture-anthropic-admin-key", body)
                self.assertNotIn(b"x-api-key", body.lower())
                self.assertEqual(stdout.getvalue() + stderr.getvalue(), "")
                self.assertNotIn("fixture-anthropic-admin-key", repr(server._anthropic_costs_cache))

    def test_anthropic_failure_retries_after_five_minutes_without_holding_lock(self):
        self.anthropic_key()
        locks = []
        def fail(*args, **kwargs):
            acquired = server._credits_lock.acquire(blocking=False)
            locks.append(acquired)
            if acquired:
                server._credits_lock.release()
            raise TimeoutError()
        self.urlopen.side_effect = fail
        self.assertEqual(self.providers()["anthropic"]["spend_source"], "ledger")
        self.clock.return_value += server.COSTS_RETRY_SECONDS - 1
        self.assertEqual(self.providers()["anthropic"]["spend_source"], "ledger")
        self.assertEqual(locks, [True])
        self.clock.return_value += 1
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        self.assertEqual(self.providers()["anthropic"]["spend_source"], "anthropic_cost_report")
        self.assertEqual(self.urlopen.call_count, 2)

    def test_anthropic_force_anchor_change_key_rotation_and_removal_invalidate_cache(self):
        key = self.anthropic_key()
        anchor = server.credit_timestamp(self.anchor)
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        for current, force in ((anchor, False), (anchor, True), (anchor + 1, False)):
            self.assertIsNotNone(server.anthropic_credit_spend("anthropic", current, force=force))
        key.write_text("fixture-rotated-admin-key")
        self.assertIsNotNone(server.anthropic_credit_spend("anthropic", anchor + 1))
        key.rename(key.with_name(key.name + ".removed-" + uuid.uuid4().hex))
        self.assertIsNone(server.anthropic_credit_spend("anthropic", anchor + 1))
        self.assertEqual(self.urlopen.call_count, 4)

    def test_anthropic_empty_report_returns_start_and_uses_ledger_for_uncovered_time(self):
        self.clean_ledgers()
        self.anthropic_key()
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        self.write_ledger([self.entry("anthropic", 1, self.anchor), self.entry("anthropic", 2)])
        row = self.providers()["anthropic"]
        self.assertEqual(row["spent_since_anchor"], 3)
        self.assertEqual(row["spend_source"], "anthropic_cost_report")
        self.assertEqual(server.anthropic_credit_spend("anthropic", server.credit_timestamp(self.anchor)),
                         (0, server.credit_timestamp("2026-11-21T00:00:00Z")))

    def test_anthropic_anchor_today_does_not_include_future_ledger_entries(self):
        self.clean_ledgers()
        self.anthropic_key()
        self.data["providers"]["anthropic"]["anchor"]["at"] = "2026-11-24T10:00:00Z"
        self.save_config()
        self.write_ledger([self.entry("anthropic", 2, "2026-11-24T11:00:00Z"),
                           self.entry("anthropic", 50, "2026-11-24T13:00:00Z")])
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": []})
        self.assertEqual(self.providers()["anthropic"]["spent_since_anchor"], 2)

    def test_anthropic_ignores_older_future_and_non_usd_buckets(self):
        self.anthropic_key()
        buckets = [self.anthropic_bucket("2026-11-20T00:00:00Z", "2026-11-21T00:00:00Z", "900"),
                   self.anthropic_bucket("2026-11-23T00:00:00Z", "2026-11-24T00:00:00Z", "100"),
                   self.anthropic_bucket("2026-11-24T00:00:00Z", "2026-11-25T00:00:00Z", "900")]
        buckets[1]["results"].append({"amount": "invalid", "currency": "EUR"})
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": buckets})
        self.assertEqual(server.anthropic_credit_spend("anthropic", server.credit_timestamp(self.anchor)),
                         (1, server.credit_timestamp("2026-11-24T00:00:00Z")))

    def test_anthropic_invalid_amounts_or_pages_fall_back_to_ledger(self):
        self.anthropic_key()
        for amount in (None, 123, True, "invalid", "-1", "NaN", "Infinity", "1e999"):
            with self.subTest(amount=amount):
                server._anthropic_costs_cache.clear()
                body = {"data": [self.anthropic_bucket("2026-11-21T00:00:00Z", "2026-11-22T00:00:00Z", amount)]}
                self.urlopen.side_effect = lambda *args, **kwargs: Response(body)
                self.assertEqual(self.providers()["anthropic"]["spend_source"], "ledger")
        for pages in ([{"data": [], "has_more": True}],
                      [{"data": [], "has_more": True, "next_page": "same"}] * 2,
                      [{"data": [], "has_more": True, "next_page": "next"}, TimeoutError()],
                      [{"data": None}], [{"data": [{}]}]):
            with self.subTest(pages=len(pages)):
                server._anthropic_costs_cache.clear()
                def respond(*args, **kwargs):
                    page = pages.pop(0)
                    if isinstance(page, Exception):
                        raise page
                    return Response(page)
                self.urlopen.side_effect = respond
                self.assertEqual(self.providers()["anthropic"]["spend_source"], "ledger")

    def test_anthropic_account_name_cannot_read_outside_key_directory(self):
        with patch.object(Path, "read_text", side_effect=AssertionError("unexpected key read")):
            for account in ("../anthropic", "/tmp/anthropic", "", None, "a/b"):
                self.assertIsNone(server.anthropic_credit_spend(account, self.now))
        self.urlopen.assert_not_called()

    def test_windowed_ledger_preserves_legacy_exclusive_anchor_and_partial_rules(self):
        self.clean_ledgers()
        start = server.credit_timestamp(self.anchor)
        end = start + 86400
        entries = [self.entry("anthropic", 1, self.anchor),
                   self.entry("anthropic", 2, "2026-11-20T12:00:00Z"),
                   self.entry("anthropic", 3, "2026-11-21T00:00:00Z"),
                   self.entry("anthropic", None, "2026-11-22T00:00:00Z")]
        self.write_ledger(entries)
        (self.dirs[1] / "replica.jsonl").write_text(entries[1] + "\n")
        legacy = server.credit_ledger_spend({"anthropic": {
            "type": "anthropic", "ledger_account": "anthropic", "anchor_at": start}})["anthropic"]
        self.assertEqual(legacy, (5, True, {"claude_api": 5}))
        self.assertEqual(server.credit_ledger_window_spend("anthropic", [(start, end), (start, end)]),
                         (3, False, {"claude_api": 3}))

    def test_anthropic_partial_flag_only_uses_uncovered_ledger_windows(self):
        self.clean_ledgers()
        self.anthropic_key()
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": [self.anthropic_bucket(
            "2026-11-21T00:00:00Z", "2026-11-22T00:00:00Z", "100")]})
        self.write_ledger([self.entry("anthropic", None, "2026-11-21T12:00:00Z")])
        self.assertNotIn("Upper bound:", self.providers()["anthropic"]["note"])
        self.write_ledger([self.entry("anthropic", None, "2026-11-23T12:00:00Z")])
        self.assertIn("Upper bound:", self.providers()["anthropic"]["note"])

    def test_checker_accepts_three_timestamp_forms_and_newest_wins_per_provider(self):
        self.checker_log.write_text("\n".join([
            "2026-11-24T09:00:00Z anthropic action=updated",
            "2026-11-24T17:00:00+07:00 anthropic_pho console=1 action=skipped:no-promo-balance-line",
            "2026-11-24T18:00:00+0700 openai console=2 action=unchanged",
            "2026-11-24T08:00:00Z anthropic action=old",
            "2026-11-24T16:00:00+0700 anthropic_pho action=old",
            "2026-11-24T08:00:00Z openai action=old"]) + "\n")
        code, body = self.request("GET", "/api/credits")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body)["checker"], {
            "last_run": "2026-11-24T11:00:00+00:00", "age_hours": 1.0, "stale": False,
            "results": {"anthropic": "updated", "anthropic_pho": "skipped:no-promo-balance-line", "openai": "unchanged"}})

    def test_checker_missing_empty_garbage_or_unreadable_never_raises(self):
        self.assertEqual(server.credit_checker_status(), EMPTY_CHECKER)
        for content in ("", "garbage\n", "not-a-time anthropic action=updated\n",
                        "2026-11-24T10:00:00Z\n", "2026-11-24T10:00:00Z anthropic console=1\n",
                        "2026-11-24T10:00:00Z anthropic action=\n"):
            with self.subTest(content=content):
                self.checker_log.write_text(content)
                self.assertEqual(server.credit_checker_status(), EMPTY_CHECKER)
        with patch.object(Path, "open", side_effect=OSError("private-file-error")):
            self.assertEqual(server.credit_checker_status(), EMPTY_CHECKER)

    def test_checker_garbage_lines_do_not_hide_valid_lines(self):
        self.checker_log.write_bytes(b"garbage\n2026-11-24T10:45:00Z anthropic action=updated\n\xff\xfe\n"
                                    b"2026-11-24T11:00:00Z openai no-action\n")
        self.assertEqual(server.credit_checker_status(), {
            "last_run": "2026-11-24T10:45:00+00:00", "age_hours": 1.2, "stale": False,
            "results": {"anthropic": "updated"}})

    def test_checker_stale_after_twenty_six_hours_uses_unrounded_age(self):
        self.checker_log.write_text("2026-11-23T10:00:00Z anthropic action=updated\n")
        self.assertEqual(server.credit_checker_status()["age_hours"], 26.0)
        self.assertFalse(server.credit_checker_status()["stale"])
        self.clock.return_value += 1
        self.assertEqual(server.credit_checker_status()["age_hours"], 26.0)
        self.assertTrue(server.credit_checker_status()["stale"])

    def test_checker_future_timestamp_has_zero_float_age(self):
        self.checker_log.write_text("2026-11-25T00:00:00Z anthropic action=updated\n")
        status = server.credit_checker_status()
        self.assertEqual(status["age_hours"], 0.0)
        self.assertIsInstance(status["age_hours"], float)
        self.assertFalse(status["stale"])

    def test_checker_reads_at_most_last_sixty_four_kib_and_skips_truncated_line(self):
        reads = []
        class TailLog(io.BytesIO):
            def read(self, size=-1):
                reads.append(size)
                return super().read(size)
        content = (b"2026-11-25T00:00:00Z outside_tail action=ignored\n" + b"x" * (64 * 1024) +
                   b"2026-11-25T00:00:00Z truncated action=ignored\n" +
                   b"2026-11-24T11:00:00Z anthropic action=updated\n")
        with patch.object(Path, "open", return_value=TailLog(content)):
            status = server.credit_checker_status()
        self.assertEqual(reads, [64 * 1024])
        self.assertEqual(status["results"], {"anthropic": "updated"})
        self.assertEqual(status["last_run"], "2026-11-24T11:00:00+00:00")

    def test_checker_default_path(self):
        default = self.home / ".cache/claude-usage/credit-check.log"
        default.parent.mkdir(parents=True)
        default.write_text("2026-11-24T11:00:00Z anthropic action=updated\n")
        with patch.dict(os.environ):
            os.environ.pop("CLAUDE_USAGE_CREDIT_LOG", None)
            self.assertEqual(server.credit_checker_status()["results"], {"anthropic": "updated"})

    def test_checker_is_included_even_when_config_is_missing_or_invalid(self):
        self.checker_log.write_text("2026-11-24T11:00:00Z anthropic action=updated\n")
        self.config.rename(self.home / ("credits.removed-" + uuid.uuid4().hex))
        self.assertEqual(json.loads(self.request("GET", "/api/credits")[1])["checker"]["age_hours"], 1.0)
        self.config.write_text("invalid")
        self.assertEqual(json.loads(self.request("GET", "/api/credits")[1])["checker"]["results"],
                         {"anthropic": "updated"})

    def test_anchor_freshness_on_every_successful_row_including_manual(self):
        for row in self.providers().values():
            self.assertEqual(row["anchor_age_hours"], 108.0)
            self.assertIsInstance(row["anchor_age_hours"], float)
            self.assertTrue(row["anchor_stale"])
        _, added = self.post_json("/api/credits/providers", {"type": "anthropic", "label": "Manual", "balance": 42})
        self.assertEqual(added["provider"]["anchor_age_hours"], 0.0)
        self.assertIsInstance(added["provider"]["anchor_age_hours"], float)
        self.assertFalse(added["provider"]["anchor_stale"])
        self.clock.return_value += 49 * 3600
        row = self.providers()[added["provider"]["id"]]
        self.assertEqual(row["anchor_age_hours"], 49.0)
        self.assertTrue(row["anchor_stale"])

    def test_anchor_stale_after_forty_eight_hours_uses_unrounded_age(self):
        anchor = server.credit_timestamp(self.anchor)
        for elapsed, hours, stale in ((48 * 3600, 48.0, False), (48 * 3600 + 1, 48.0, True),
                                      (12345, 3.4, False), (-3600, 0.0, False)):
            with self.subTest(elapsed=elapsed):
                self.clock.return_value = anchor + elapsed
                for row in self.providers().values():
                    self.assertEqual(row["anchor_age_hours"], hours)
                    self.assertIsInstance(row["anchor_age_hours"], float)
                    self.assertEqual(row["anchor_stale"], stale)

    def test_error_provider_does_not_include_anchor_freshness(self):
        self.data["providers"]["anthropic"]["anchor"]["at"] = "invalid"
        self.save_config()
        row = self.providers()["anthropic"]
        self.assertIn("error", row)
        self.assertNotIn("anchor_age_hours", row)
        self.assertNotIn("anchor_stale", row)

    def test_ledger_ids_are_scoped_by_provider_and_account_and_deduplicated_across_dirs(self):
        self.clean_ledgers()
        self.add_claude_organization()
        entries = [json.loads(self.account_entry("anthropic", 2)),
                   json.loads(self.account_entry("anthropic-pho", 3)),
                   {**json.loads(self.entry("openai", 1.5)), "account": "anthropic"}]
        for entry in entries:
            entry["id"] = "shared-fixture-id"
        self.write_ledger([json.dumps(entry) for entry in entries])
        (self.dirs[1] / "replica.jsonl").write_text("\n".join(
            json.dumps(entry, sort_keys=True, separators=(",", ":")) for entry in entries) + "\n")
        rows = self.providers()
        self.assertEqual([row["spent_since_anchor"] for row in rows.values()], [2, 3, 1.5])
        self.assertAlmostEqual(rows["anthropic"]["remaining"], 197.95)
        self.assertEqual(rows["anthropic_pho"]["remaining"], 197)
        self.assertAlmostEqual(rows["openai"]["remaining"], 88.58)
        self.assertEqual([row["spend_source"] for row in rows.values()], ["ledger"] * 3)


    def test_widget_openai_keys_are_isolated_and_do_not_change_credit_format(self):
        self.data["providers"] = {}
        self.save_config()
        identifiers = []
        for label in ("First", "Second"):
            code, body = self.post_json("/api/credits/providers", {"type": "openai", "label": label, "balance": 42})
            self.assertEqual(code, 200)
            row = body["provider"]
            identifiers.append(row["id"])
            self.assertEqual(row["ledger_account"], "widget:" + row["id"])
            (self.anthropic_keys / (row["ledger_account"] + "-admin.key")).write_text("fixture-" + label)
        before = self.config.read_bytes()
        self.clock.return_value = self.now + 3 * 86400
        def respond(request, **kwargs):
            amount = 2 if request.get_header("Authorization") == "Bearer fixture-First" else 5
            return Response(self.cost_page(amount, end_time=self.now + 2 * 86400))
        self.urlopen.side_effect = respond
        rows = self.providers()
        self.assertEqual([rows[key]["remaining"] for key in identifiers], [40, 37])
        self.assertTrue(all(rows[key]["estimated"] for key in identifiers))
        self.assertEqual(self.config.read_bytes(), before)
        for call in self.urlopen.call_args_list:
            query = parse_qs(urlparse(call.args[0].full_url).query)
            self.assertEqual(int(query["start_time"][0]), server.credit_next_utc_midnight(self.now))
        for key in identifiers:
            self.assertEqual(json.loads(before)["providers"][key]["ledger_account"], "widget:" + key)
        self.assertNotIn("fixture-", json.dumps(rows))
        self.assertEqual(self.providers(), rows)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_widget_anthropic_admin_key_failure_and_removal_keep_manual_balance(self):
        self.data["providers"] = {}
        self.save_config()
        _, body = self.post_json("/api/credits/providers", {"type": "anthropic", "label": "Work", "balance": 42})
        identifier = body["provider"]["id"]
        ledger = body["provider"]["ledger_account"]
        key = self.anthropic_key(ledger)
        self.clock.return_value = self.now + 3 * 86400
        self.urlopen.side_effect = lambda *args, **kwargs: Response({"data": [
            self.anthropic_bucket("2026-11-25T00:00:00Z", "2026-11-26T00:00:00Z", "250")
        ]})
        row = self.providers()[identifier]
        self.assertEqual((row["remaining"], row["spend_source"]), (39.5, "anthropic_cost_report"))
        self.assertTrue(row["estimated"])
        self.assertEqual(self.urlopen.call_args.args[0].get_header("X-api-key"), "fixture-anthropic-admin-key")
        server._anthropic_costs_cache.clear()
        self.urlopen.side_effect = TimeoutError()
        row = self.providers()[identifier]
        self.assertEqual((row["remaining"], row["spend_source"]), (42, "manual"))
        key.rename(key.with_name(key.name + ".removed"))
        self.urlopen.reset_mock()
        self.assertEqual(self.providers()[identifier]["remaining"], 42)
        self.urlopen.assert_not_called()

    def test_admin_key_names_reject_traversal_for_both_providers(self):
        for provider in ("openai", "anthropic"):
            for account in ("", "..", "a..b", "../key", "a/b", "a\\b", "/key", "a b", "a\n", "a" * 181):
                with self.subTest(provider=provider, account=account), self.assertRaises(ValueError):
                    server.credit_admin_key_path(account, provider)
        self.assertEqual(server.credit_admin_key_path("widget:app_work", "anthropic").name,
                         "widget:app_work-admin.key")

    def test_widget_keys_do_not_follow_file_symlinks(self):
        target = self.anthropic_keys / "outside"
        target.write_text("fixture-private")
        for provider in ("openai", "anthropic"):
            ledger = "widget:app_" + provider
            path = server.credit_admin_key_path(ledger, provider)
            path.symlink_to(target)
            self.assertFalse(server.credit_has_admin_key(ledger, provider))
            with patch.object(Path, "read_text", side_effect=AssertionError("symlink must not be read")):
                result = (server.openai_credit_spend(self.now, ledger_account=ledger) if provider == "openai" else
                          server.anthropic_credit_spend(ledger, self.now))
            self.assertIsNone(result)
        self.urlopen.assert_not_called()


class StopGroupTests(unittest.TestCase):
    def test_stops_a_child_that_already_exited(self):
        # Unreaped, its group answers killpg with EPERM on macOS.
        process = subprocess.Popen(["/usr/bin/true"], start_new_session=True)
        os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOWAIT) if hasattr(os, "waitid") else time.sleep(0.5)
        server.stop_group(process)
        self.assertEqual(process.returncode, 0)


if __name__ == "__main__":
    unittest.main()
