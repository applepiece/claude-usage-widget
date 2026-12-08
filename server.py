#!/usr/bin/env python3
"""Local server for the Claude usage widget.

Reads the Claude Code OAuth credentials from the macOS Keychain and bridge
account files. Refreshes the machine login, proxies its official usage endpoint,
and caches minimal Messages probes for inference-only subscription tokens.
Tokens never leave this process and are never logged or sent to the page.
"""
import calendar
import hashlib
import json
import math
import os
import re
import select
import shlex
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import urllib.request
import urllib.error
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs, urlencode

SERVER_VERSION = "3.4.0"
PORT = 8737
SERVICE = "Claude Code-credentials"
CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
TOKEN_URL = "https://platform.claude.com/v1/oauth/token"
USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
PROFILE_URL = "https://api.anthropic.com/api/oauth/profile"
UA = "claude-cli/2.1.207 (external, cli)"
DIR = Path(__file__).resolve().parent

_lock = threading.Lock()
_oauth_lock = threading.Lock()
_cache = {"at": 0.0, "key": None, "data": None}
_account_lock = threading.Lock()
_profile_cache = {"at": 0.0, "key": None, "data": None, "ttl": 0.0}
_backoff = {"until": 0.0, "key": None, "error": None}
CACHE_SECONDS = 30
BACKOFF_SECONDS = 30
# a rate limit needs real quiet to clear, and the widget only refreshes once a
# minute anyway, so nothing on screen is lost by waiting this long
RATE_LIMIT_BACKOFF_SECONDS = 5 * 60
PROFILE_CACHE_SECONDS = 30 * 60
# a failed lookup must not pin the fallback name for the full half hour, so it
# is held only briefly and retried once the network is back
PROFILE_RETRY_SECONDS = 60


class SignedOut(Exception):
    """The stored credential can no longer produce a token: logged out or revoked."""


def keychain_read():
    out = subprocess.run(
        ["security", "find-generic-password", "-s", SERVICE, "-w"],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    return json.loads(out)


def keychain_write(creds):
    user = subprocess.run(["whoami"], capture_output=True, text=True).stdout.strip()
    subprocess.run(
        ["security", "add-generic-password", "-U", "-s", SERVICE,
         "-a", user, "-w", json.dumps(creds)],
        check=True, capture_output=True,
    )


def refresh_token(creds):
    o = creds["claudeAiOauth"]
    if not o.get("refreshToken"):
        raise SignedOut()
    body = json.dumps({
        "grant_type": "refresh_token",
        "refresh_token": o["refreshToken"],
        "client_id": CLIENT_ID,
    }).encode()
    req = urllib.request.Request(
        TOKEN_URL, data=body,
        headers={"Content-Type": "application/json", "User-Agent": UA},
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            tok = json.load(r)
    except urllib.error.HTTPError as error:
        # 400 invalid_grant / 401 mean the refresh token itself is dead, so no
        # retry can help: report signed out instead of the last known identity
        if error.code in (400, 401):
            raise SignedOut() from error
        raise
    o["accessToken"] = tok["access_token"]
    if tok.get("refresh_token"):
        o["refreshToken"] = tok["refresh_token"]
    o["expiresAt"] = int((time.time() + tok.get("expires_in", 3600)) * 1000)
    if tok.get("refresh_token_expires_in"):
        o["refreshTokenExpiresAt"] = int(
            (time.time() + tok["refresh_token_expires_in"]) * 1000)
    keychain_write(creds)
    return o["accessToken"]


def get_access_token():
    # Account and usage requests arrive together, so only one may rotate tokens.
    with _oauth_lock:
        creds = keychain_read()
        o = creds["claudeAiOauth"]
        if o.get("expiresAt", 0) / 1000 > time.time() + 120:
            return o["accessToken"]
        return refresh_token(creds)


def api_headers(token):
    return {
        "Authorization": "Bearer " + token,
        "anthropic-beta": "oauth-2025-04-20",
        "User-Agent": UA,
    }


def local_account():
    """Read only identity fields and never let credentials escape this process."""
    try:
        creds = keychain_read()
        oauth = creds["claudeAiOauth"]
    except Exception:
        return None
    # `claude auth logout` empties claudeAiOauth but keeps the Keychain item,
    # because the MCP OAuth tokens live in it too. Treating that item as signed
    # in is what put the previous account's email from ~/.claude.json on screen.
    if not (oauth.get("accessToken") or oauth.get("refreshToken")):
        return None

    account = {}
    try:
        raw = json.loads((Path.home() / ".claude.json").read_text())
        account = raw.get("oauthAccount") or {}
    except Exception:
        pass

    email = account.get("emailAddress") or ""
    # Fingerprint of the live credential, used only as a cache key. ~/.claude.json
    # can name a different account than the token, so keying the profile cache on
    # its email would keep serving the previous account's profile after a switch.
    token = oauth.get("refreshToken") or oauth.get("accessToken") or ""
    return {
        "logged_in": True,
        "email": email,
        "name": email.split("@", 1)[0] if email else "Claude user",
        "plan": oauth.get("subscriptionType"),
        "org": account.get("organizationUuid"),
        "_fingerprint": hashlib.sha256(token.encode()).hexdigest()[:16],
    }


def account_key(fingerprint):
    """Derive a stable, non-secret key for the app's identity cache."""
    return hashlib.sha256(("account:" + fingerprint).encode()).hexdigest()[:12]


def fetch_account():
    local = local_account()
    if local is None:
        return {"logged_in": False}

    cache_key = local.get("_fingerprint")
    with _account_lock:
        fresh = time.time() - _profile_cache["at"] < _profile_cache["ttl"]
        if fresh and _profile_cache["key"] == cache_key:
            profile = _profile_cache["data"] or {}
        else:
            profile = {}
            try:
                req = urllib.request.Request(
                    PROFILE_URL, headers=api_headers(get_access_token()))
                with urllib.request.urlopen(req, timeout=20) as response:
                    profile = json.load(response)
            except SignedOut:
                _profile_cache.update(at=0.0, key=None, data=None)
                return {"logged_in": False}
            except Exception:
                pass
            _profile_cache.update(
                at=time.time(), key=cache_key, data=profile,
                ttl=(PROFILE_CACHE_SECONDS if profile else PROFILE_RETRY_SECONDS))

    remote_account = profile.get("account") or {}
    organization = profile.get("organization") or {}
    # the profile endpoint is the account the token actually belongs to.
    # ~/.claude.json only records whatever was written at the last login, so on
    # a Mac that was re-authenticated as somebody else it names the wrong person
    email = remote_account.get("email") or local.get("email") or ""
    local["email"] = email
    local["name"] = (remote_account.get("full_name")
                     or (email.split("@", 1)[0] if email else "Claude user"))
    local["org"] = organization.get("name") or local.get("org")
    # profile_ok lets the app retry sooner instead of holding a fallback name
    # behind its own 10 minute staleness gate
    local["profile_ok"] = bool(remote_account)
    local.pop("_fingerprint", None)
    return {key: value for key, value in local.items() if value is not None}


def clear_caches():
    with _lock:
        _cache.update(at=0.0, key=None, data=None)
        # a fresh sign in deserves an immediate try, not the old account's backoff
        _backoff.update(until=0.0, key=None, error=None)
    with _account_lock:
        _profile_cache.update(at=0.0, key=None, data=None)


def claude_command():
    for path in (
            Path.home() / ".local/bin/claude",
            Path("/opt/homebrew/bin/claude"),
            Path("/usr/local/bin/claude")):
        if path.is_file():
            return str(path)
    return None


def signed_out_usage():
    return {
        "five_hour": None,
        "seven_day": None,
        "limits": None,
        "fetched_at": time.time(),
        "logged_in": False,
    }


def fetch_usage():
    account = local_account()
    if account is None:
        with _lock:
            _cache.update(at=0.0, key=None, data=None)
        return signed_out_usage()
    cache_key = account.get("_fingerprint")
    with _lock:
        if (time.time() - _cache["at"] < CACHE_SECONDS
                and _cache["key"] == cache_key and _cache["data"]):
            return _cache["data"]
        # Back off after a failure. Without this every caller reaches upstream,
        # so a 429 keeps being fed by the very requests waiting for it to clear.
        if time.time() < _backoff["until"] and _backoff["key"] == cache_key:
            raise _backoff["error"]
        try:
            token = get_access_token()
            req = urllib.request.Request(USAGE_URL, headers=api_headers(token))
            try:
                with urllib.request.urlopen(req, timeout=20) as r:
                    raw = json.load(r)
            except urllib.error.HTTPError as e:
                if e.code == 401:  # stale token despite expiresAt: force refresh once
                    with _oauth_lock:
                        token = refresh_token(keychain_read())
                    req.headers["Authorization"] = "Bearer " + token
                    with urllib.request.urlopen(req, timeout=20) as r:
                        raw = json.load(r)
                else:
                    raise
        except SignedOut:
            _cache.update(at=0.0, key=None, data=None)
            return signed_out_usage()
        except Exception as error:
            # transient failure (keychain race, token rotation, network blip):
            # serve the last good snapshot instead of blanking the widget, but
            # only if it belongs to this account. Otherwise a failed fetch right
            # after a switch would show the previous person's numbers.
            if _cache["data"] and _cache["key"] == cache_key:
                return _cache["data"]
            delay = BACKOFF_SECONDS
            if getattr(error, "code", None) == 429:
                delay = RATE_LIMIT_BACKOFF_SECONDS
                try:  # honour Retry-After when the server sends one
                    delay = max(delay, int(error.headers.get("Retry-After")))
                except Exception:
                    pass
            _backoff.update(until=time.time() + delay, key=cache_key, error=error)
            raise
        data = {
            "five_hour": raw.get("five_hour"),
            "seven_day": raw.get("seven_day"),
            "limits": raw.get("limits"),
            "fetched_at": time.time(),
            "logged_in": True,
            "account_key": account_key(cache_key),
        }
        _cache.update(at=time.time(), key=cache_key, data=data)
        return data


# The multi-account API deliberately projects a fixed set of public fields. The
# registry and caches may hold credentials; neither is ever serialized directly.
_registry_lock = threading.Lock()
_account_states = {}
MESSAGES_URL = "https://api.anthropic.com/v1/messages"


def probe_seconds():
    try:
        return max(120, int(os.environ.get("CLAUDE_USAGE_PROBE_SECONDS", "600")))
    except ValueError:
        return 600


def public_text(value):
    return value if isinstance(value, str) and "sk-ant-" not in value else None


def codex_registry():
    env = Path(os.environ.get("CLAUDE_USAGE_CODEX_ENV",
                              str(Path.home() / ".config/codex-bridge/env")))
    value = None
    try:
        for line in env.read_text().splitlines():
            line = line.strip()
            if line.startswith("export "):
                line = line[7:].lstrip()
            if line.startswith("CODEX_BRIDGE_ACCOUNTS="):
                value = line.split("=", 1)[1].strip().strip("\"'")
    except (OSError, UnicodeError):
        pass
    if value is None:
        home = Path.home() / ".codex"
        value = "codex:" + str(home) if home.is_dir() else ""
    accounts = []
    labels = set()
    for entry in value.split(","):
        label, separator, home = entry.strip().partition(":")
        label, home = label.strip(), home.strip()
        if not separator or not public_text(label) or not home or label in labels:
            continue
        labels.add(label)
        if home == "~" or home.startswith("~/"):
            home = str(Path.home()) + home[1:]
        accounts.append({
            "id": "codex-" + label, "label": label, "provider": "codex",
            "source": "codex", "machine_login": False, "expires_at": None,
            "email": None, "plan": None, "_home": home,
        })
    return accounts


def codex_seconds():
    try:
        return max(60, int(os.environ.get("CLAUDE_USAGE_CODEX_SECONDS", "300")))
    except ValueError:
        return 300


def gemini_registry():
    env = Path(os.environ.get("CLAUDE_USAGE_GEMINI_ENV",
                              str(Path.home() / ".config/gemini-bridge/env")))
    values = {}
    try:
        for line in env.read_text().splitlines():
            line = line.strip()
            if line.startswith("export "):
                line = line[7:].lstrip()
            key, separator, value = line.partition("=")
            if separator and key in ("GEMINI_BRIDGE_ACCOUNTS", "GEMINI_BRIDGE_PLAN_ENDS"):
                values[key] = value.strip().strip("\"'")
    except (OSError, UnicodeError):
        pass
    plan_ends = {}
    for entry in values.get("GEMINI_BRIDGE_PLAN_ENDS", "").split(","):
        label, separator, date = entry.strip().partition(":")
        label, date = label.strip(), date.strip()
        if not separator or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
            continue
        try:
            datetime.strptime(date, "%Y-%m-%d")
        except ValueError:
            continue
        plan_ends[label] = date
    accounts = []
    labels = set()
    for entry in values.get("GEMINI_BRIDGE_ACCOUNTS", "").split(","):
        label, separator, home = entry.strip().partition(":")
        label, home = label.strip(), home.strip()
        if not separator or not public_text(label) or not home or label in labels:
            continue
        labels.add(label)
        if home == "~" or home.startswith("~/"):
            home = str(Path.home()) + home[1:]
        accounts.append({
            "id": "gemini-" + label, "label": label, "provider": "gemini",
            "source": "gemini", "machine_login": False, "expires_at": plan_ends.get(label),
            "email": None, "plan": None, "_home": home,
        })
    return accounts


def gemini_seconds():
    try:
        return max(120, int(os.environ.get("CLAUDE_USAGE_GEMINI_SECONDS", "600")))
    except ValueError:
        return 600


def codex_app_server_read(home, timeout=20):
    # Delegate login handling to the CLI; auth.json is never read here.
    env = os.environ.copy()
    paths = [str(Path.home() / ".local/bin"), "/opt/homebrew/bin", "/usr/local/bin",
             env.get("PATH", "")]
    search_path = os.pathsep.join(paths)
    binary = env.get("CLAUDE_USAGE_CODEX_BIN")
    if not binary:
        for path in (Path.home() / ".local/bin/codex", Path("/opt/homebrew/bin/codex"),
                     Path("/usr/local/bin/codex")):
            if path.is_file() and os.access(str(path), os.X_OK):
                binary = str(path)
                break
        else:
            binary = shutil.which("codex", path=search_path)
    if not binary:
        raise FileNotFoundError("codex_not_found")
    env.update(CODEX_HOME=str(home), PATH=os.pathsep.join([str(Path(binary).parent)] + paths))
    env.pop("OPENAI_API_KEY", None)
    env.pop("CODEX_API_KEY", None)
    deadline = time.monotonic() + timeout
    process = subprocess.Popen([binary, "app-server"], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=env, start_new_session=True, bufsize=0)
    buffer = b""

    def send(message):
        data = (json.dumps(dict(jsonrpc="2.0", **message)) + "\n").encode()
        while data:
            written = process.stdin.write(data)
            if not written:
                raise BrokenPipeError("codex_stdin_closed")
            data = data[written:]

    def receive():
        nonlocal buffer
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("codex_timeout")
            if b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                message = json.loads(line)
                if not isinstance(message, dict):
                    raise ValueError("invalid_codex_message")
                if "id" in message:
                    return message
                continue
            ready, _, _ = select.select([process.stdout], [], [], remaining)
            if not ready:
                raise TimeoutError("codex_timeout")
            chunk = os.read(process.stdout.fileno(), 65536)
            if not chunk:
                raise BrokenPipeError("codex_stdout_closed")
            buffer += chunk

    try:
        send({"id": 1, "method": "initialize", "params": {
            "clientInfo": {"name": "claude-usage-widget", "version": SERVER_VERSION}}})
        while True:
            message = receive()
            if "error" in message:
                raise RuntimeError("codex_initialize_error")
            if message.get("id") == 1:
                break
        send({"method": "initialized"})
        send({"id": 2, "method": "account/read", "params": {}})
        send({"id": 3, "method": "account/rateLimits/read"})
        results = {}
        while len(results) < 2:
            message = receive()
            request_id = message.get("id")
            if request_id == 2 and ("error" in message or not (message.get("result") or {}).get("account")):
                raise SignedOut()
            if "error" in message:
                raise RuntimeError("codex_rpc_error")
            if request_id in (2, 3):
                result = message.get("result")
                if not isinstance(result, dict):
                    raise ValueError("invalid_codex_result")
                results[request_id] = result
        return results[2], results[3]
    finally:
        try:
            process.stdin.close()
        except OSError:
            pass
        try:
            process.terminate()
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            pass
        # Also reap descendants if the app-server's parent exited first.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
        process.stdout.close()


def account_registry():
    directory = Path(os.environ.get("CLAUDE_USAGE_ACCOUNTS_DIR",
                                   "~/.config/claude-bridge/accounts")).expanduser()
    env = Path(os.environ.get("CLAUDE_USAGE_BRIDGE_ENV",
                             "~/.config/claude-bridge/env")).expanduser()
    order = []
    try:
        for line in env.read_text().splitlines():
            line = line.strip()
            if line.startswith("export "):
                line = line[7:].lstrip()
            if line.startswith("CLAUDE_BRIDGE_ACCOUNTS="):
                value = line.split("=", 1)[1].strip().strip("\"'")
                order = [entry.split(":", 1)[0] for entry in value.split(",")]
    except (OSError, UnicodeError):
        pass
    accounts = []
    for path in sorted(directory.glob("*.token")):
        label = path.stem
        if not public_text(label):
            continue
        try:
            token = path.read_text().strip()
            # Never send a malformed/multiline credential as an HTTP header.
            if not token.startswith("sk-ant-oat01-") or any(c.isspace() for c in token):
                token = ""
        except (OSError, UnicodeError):
            token = ""
        try:
            metadata = json.loads(path.with_suffix(".json").read_text())
            if not isinstance(metadata, dict):
                metadata = {}
        except (OSError, ValueError, UnicodeError):
            metadata = {}
        accounts.append({
            "id": label, "label": label,
            "email": public_text(metadata.get("email")),
            "plan": public_text(metadata.get("plan")),
            "expires_at": public_text(metadata.get("expires_at")),
            "org_uuid": public_text(metadata.get("org_uuid")),
            "source": "token", "machine_login": False, "_token": token,
        })
    ranks = {label: index for index, label in reversed(list(enumerate(order)))}
    accounts.sort(key=lambda a: (ranks.get(a["id"], len(order)), a["id"]))

    try:
        local = local_account()
    except Exception:
        local = None
    if local is not None:
        try:
            profile = fetch_account()
        except Exception:
            profile = {"logged_in": False}
        if profile.get("logged_in"):
            # fetch_account has already tried the profile endpoint, and keys its
            # cache by the live credential rather than the possibly stale file.
            with _account_lock:
                remote = (_profile_cache.get("data") or {})
                org = ((remote.get("organization") or {}).get("uuid")
                       if _profile_cache.get("key") == local.get("_fingerprint") else None)
            org = org or local.get("org")
            match = next((a for a in accounts
                          if org and a["org_uuid"] == org), None)
            machine = match if match is not None else {
                "id": "machine", "label": "This Mac", "expires_at": None,
            }
            machine.update(source="keychain", machine_login=True,
                           _credential=local.get("_fingerprint"))
            # The sidecar is a better fallback than an unverified local email.
            if profile.get("profile_ok") or match is None:
                machine.update(email=public_text(profile.get("email")),
                               plan=public_text(profile.get("plan")))
            elif profile.get("plan"):
                machine["plan"] = public_text(profile.get("plan"))
            if match is None:
                accounts.append(machine)
    for account in accounts:
        account["provider"] = "claude"
    return accounts + codex_registry() + gemini_registry()


def valid_percent(value):
    if isinstance(value, bool):
        return None
    try:
        number = float(value)
        return number if math.isfinite(number) and 0 <= number <= 100 else None
    except (TypeError, ValueError, OverflowError):
        return None


def codex_windows(limits, rollout=False):
    windows = {"five_hour": None, "seven_day": None, "limits": None}
    if not isinstance(limits, dict):
        return windows
    for key in ("primary", "secondary"):
        raw = limits.get(key)
        if not isinstance(raw, dict):
            continue
        duration = raw.get("window_minutes" if rollout else "windowDurationMins")
        name = "five_hour" if duration == 300 else "seven_day" if duration == 10080 else None
        value = valid_percent(raw.get("used_percent" if rollout else "usedPercent"))
        if name is None or value is None:
            continue
        reset = None
        try:
            seconds = float(raw.get("resets_at" if rollout else "resetsAt"))
            if math.isfinite(seconds):
                reset = datetime.fromtimestamp(seconds, timezone.utc).isoformat().replace("+00:00", "Z")
        except (ValueError, TypeError, OverflowError, OSError):
            pass
        windows[name] = {"utilization": value, "resets_at": reset,
                         "status": "rejected" if value >= 100 else "allowed"}
    return windows


def codex_live_snapshot(result):
    by_id = result.get("rateLimitsByLimitId")
    if isinstance(by_id, dict) and "codex" in by_id:
        limits = by_id["codex"]
    else:
        limits = result.get("rateLimits")
        if isinstance(limits, dict) and limits.get("limitId") not in (None, "codex"):
            limits = None
    return codex_windows(limits)


def codex_plan(value):
    value = public_text(value)
    if not value or value == "unknown":
        return None
    return {"prolite": "pro lite", "promax": "pro max"}.get(value, value.replace("_", " "))


def codex_rollout_snapshot(home, state):
    newest = None
    for directory, _, files in os.walk(str(Path(home) / "sessions")):
        for name in files:
            if not (name.startswith("rollout-") and name.endswith(".jsonl")):
                continue
            path = Path(directory) / name
            try:
                stat = path.stat()
            except OSError:
                continue
            key = (str(path), stat.st_mtime_ns, stat.st_size)
            if newest is None or key[1] > newest[1]:
                newest = key
    if newest != state.get("rollout_key"):
        snapshot = None
        if newest is not None:
            try:
                with Path(newest[0]).open("rb") as file:
                    start = max(0, newest[2] - 256 * 1024)
                    file.seek(start)
                    tail = file.read(256 * 1024)
                if start:
                    tail = tail.partition(b"\n")[2]
                for line in reversed(tail.splitlines()):
                    if b'"rate_limits"' not in line:
                        continue
                    try:
                        event = json.loads(line)
                        payload = event.get("payload") or {}
                        limits = payload.get("rate_limits") or {}
                        if (event.get("type") != "event_msg" or payload.get("type") != "token_count"
                                or limits.get("limit_id") != "codex"):
                            continue
                        as_of = datetime.fromisoformat(event["timestamp"].replace("Z", "+00:00")).timestamp()
                        if not math.isfinite(as_of):
                            continue
                        snapshot = codex_windows(limits, rollout=True)
                        snapshot.update(as_of=as_of, fetched_at=time.time(), quota_source="rollout")
                        break
                    except (ValueError, TypeError, AttributeError, KeyError, OverflowError, OSError):
                        continue
            except OSError:
                pass
        state.update(rollout_key=newest, rollout_snapshot=snapshot)
    return state.get("rollout_snapshot")


def fetch_codex_snapshot(account, state, now):
    if now >= state["next_at"]:
        state["attempt_at"] = now
        try:
            account_result, limits_result = codex_app_server_read(account["_home"])
            info = account_result.get("account")
            if not info:
                raise SignedOut()
            email = public_text(info.get("email"))
            if email != state.get("email"):
                state["snapshot"] = None
            state.update(email=email, plan=codex_plan(info.get("planType")))
            snapshot = codex_live_snapshot(limits_result)
            fetched = time.time()
            snapshot.update(fetched_at=fetched, as_of=fetched, quota_source="live")
            state.update(snapshot=snapshot, state="ok", next_at=time.time() + codex_seconds())
        except SignedOut:
            state.update(snapshot=None, email=None, plan=None,
                         state="token_rejected", next_at=time.time() + 300)
        except Exception:
            state.update(state="stale" if state["snapshot"] else "error", next_at=time.time() + 300)
    if state["state"] == "token_rejected":
        return {}, "token_rejected"
    rollout = codex_rollout_snapshot(account["_home"], state)
    snapshot = state["snapshot"] or {}
    status = state["state"]
    if rollout and (status != "ok" or rollout["as_of"] > snapshot.get("as_of", 0)):
        snapshot = dict(rollout)
        status = "ok" if status == "ok" else "stale"
        for key in ("five_hour", "seven_day"):
            window = snapshot.get(key)
            if window and window.get("resets_at"):
                reset = datetime.fromisoformat(window["resets_at"].replace("Z", "+00:00")).timestamp()
                if reset < now:
                    snapshot[key] = dict(window, utilization=0, resets_at=None, status="allowed")
    return snapshot, status


def gemini_live_snapshot(result):
    windows = {"five_hour": None, "seven_day": None, "limits": None}
    groups = result["command"]["data"]["groups"]
    limits = []
    for group in groups:
        if not isinstance(group, dict):
            continue
        name = public_text(group.get("name"))
        buckets = group.get("buckets")
        if not isinstance(buckets, list):
            continue
        is_gemini = bool(name and name.startswith("Gemini")) or any(
            isinstance(bucket, dict) and isinstance(bucket.get("id"), str)
            and bucket["id"].startswith("gemini-") for bucket in buckets)
        if not is_gemini and not name:
            continue
        for bucket in buckets:
            if not isinstance(bucket, dict):
                continue
            window = bucket.get("window")
            if window not in ("5h", "weekly"):
                continue
            remaining = bucket.get("remaining_fraction")
            if isinstance(remaining, bool):
                continue
            try:
                remaining = float(remaining)
                if not math.isfinite(remaining):
                    continue
            except (TypeError, ValueError, OverflowError):
                continue
            reset = None
            raw_reset = bucket.get("reset_time")
            if isinstance(raw_reset, str):
                try:
                    date = datetime.fromisoformat(raw_reset.replace("Z", "+00:00"))
                    if date.tzinfo is not None:
                        reset = raw_reset
                except (ValueError, OverflowError):
                    pass
            item = {"utilization": min(100, max(0, round((1 - remaining) * 100, 1))),
                    "resets_at": reset, "status": "rejected" if remaining <= 0 else "allowed"}
            if is_gemini:
                windows["five_hour" if window == "5h" else "seven_day"] = item
            elif window == "weekly":
                # UsageMetric supports scoped weekly slots, but no scoped 5h slot.
                item["percent"] = item.pop("utilization")
                item.update(kind="weekly_scoped", group=name,
                            scope={"model": {"display_name": name}})
                limits.append(item)
    primary_limits = []
    for key, kind in (("five_hour", "session"), ("seven_day", "weekly_all")):
        window = windows[key]
        if window is not None:
            primary_limits.append({"kind": kind, "percent": window["utilization"],
                                   "resets_at": window["resets_at"], "status": window["status"]})
    windows["limits"] = primary_limits + limits or None
    if not any(windows.values()):
        raise ValueError("missing_gemini_usage")
    return windows


def fetch_gemini_snapshot(account, state, now):
    try:
        # Only inspect metadata. agy owns the token format and reads it itself.
        token = Path(account["_home"]) / ".gemini/antigravity-cli/antigravity-oauth-token"
        if not token.is_file() or token.stat().st_size == 0:
            raise SignedOut()
        if now >= state["next_at"]:
            state["attempt_at"] = now
            binary = Path(os.environ.get("CLAUDE_USAGE_AGY", str(Path.home() / ".local/bin/agy"))).expanduser()
            env = dict(os.environ, HOME=account["_home"], AGY_CLI_FORCE_FILE_TOKEN_STORAGE="1")
            process = subprocess.run(
                [str(binary), "-p", "/usage", "--output-format", "json"],
                env=env, cwd=account["_home"], stdin=subprocess.DEVNULL,
                capture_output=True, text=True, timeout=45,
            )
            result = None
            for line in reversed(process.stdout.splitlines()):
                try:
                    value = json.loads(line)
                except ValueError:
                    continue
                if isinstance(value, dict):
                    result = value
                    break
            if result is None:
                raise ValueError("invalid_gemini_message")
            if result.get("status") != "SUCCESS":
                error = result.get("error")
                if isinstance(error, str) and "auth" in error.lower():
                    raise SignedOut()
                raise ValueError("gemini_usage_error")
            snapshot = gemini_live_snapshot(result)
            fetched = time.time()
            snapshot.update(fetched_at=fetched, as_of=fetched, quota_source="live")
            state.update(snapshot=snapshot, state="ok", next_at=fetched + gemini_seconds())
    except SignedOut:
        state.update(snapshot=None, state="token_rejected", next_at=time.time() + 300)
    except Exception:
        # Never expose process output, OAuth URLs or exception text to clients.
        state.update(state="stale" if state["snapshot"] else "error", next_at=time.time() + 300)
    snapshot = dict(state["snapshot"] or {})

    def current_window(window):
        if window and window.get("resets_at"):
            reset = datetime.fromisoformat(window["resets_at"].replace("Z", "+00:00")).timestamp()
            if reset < now:
                expired = dict(window, resets_at=None, status="allowed")
                expired["percent" if "percent" in window else "utilization"] = 0
                return expired
        return window

    for key in ("five_hour", "seven_day"):
        if key in snapshot:
            snapshot[key] = current_window(snapshot[key])
    if snapshot.get("limits"):
        snapshot["limits"] = [current_window(limit) for limit in snapshot["limits"]]
    return snapshot, state["state"]


def clean_window(raw):
    if not isinstance(raw, dict):
        return None
    value = valid_percent(raw.get("utilization"))
    if value is None:
        return None
    return {"utilization": value, "resets_at": public_text(raw.get("resets_at")),
            "status": public_text(raw.get("status"))}


def parse_probe_headers(headers, rejected=False):
    # HTTPMessage is case insensitive; normalize plain mappings for tests too.
    headers = {key.lower(): value for key, value in headers.items()}
    windows = {}
    for short, name in (("5h", "five_hour"), ("7d", "seven_day")):
        prefix = "anthropic-ratelimit-unified-" + short + "-"
        try:
            fraction = float(headers.get(prefix + "utilization", ""))
            value = valid_percent(fraction * 100)
        except (ValueError, TypeError, OverflowError):
            value = None
        if value is None:
            windows[name] = None
            continue
        reset = None
        try:
            seconds = float(headers.get(prefix + "reset", ""))
            if math.isfinite(seconds):
                reset = datetime.fromtimestamp(seconds, timezone.utc).isoformat().replace("+00:00", "Z")
        except (ValueError, TypeError, OverflowError, OSError):
            pass
        status = headers.get(prefix + "status")
        if status not in ("allowed", "allowed_warning", "rejected"):
            status = None
        windows[name] = {"utilization": value, "resets_at": reset,
                         "status": "rejected" if rejected else status}
    if not any(windows.values()):
        raise ValueError("missing_usage_headers")
    windows["limits"] = None
    return windows


def probe_usage(token):
    if not token:
        raise SignedOut()
    body = json.dumps({
        "model": os.environ.get("CLAUDE_USAGE_PROBE_MODEL", "claude-haiku-4-5-20251001"),
        "max_tokens": 1,
        "system": "You are Claude Code, Anthropic's official CLI for Claude.",
        "messages": [{"role": "user", "content": "."}],
    }).encode()
    headers = api_headers(token)
    headers.update({"anthropic-version": "2023-06-01", "Content-Type": "application/json"})
    request = urllib.request.Request(MESSAGES_URL, data=body, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return parse_probe_headers(response.headers)
    except urllib.error.HTTPError as error:
        try:
            if error.code == 429:
                return parse_probe_headers(error.headers, rejected=True)
            if error.code in (401, 403):
                raise SignedOut() from None
            raise
        finally:
            error.close()


def official_usage(credential):
    def same_login():
        local = local_account()
        return local is not None and local.get("_fingerprint") == credential

    # Switching the Keychain while a request is in flight must never put the
    # new login's numbers under the previous account's label.
    if not same_login():
        raise ValueError("credential_changed")
    request = urllib.request.Request(USAGE_URL, headers=api_headers(get_access_token()))
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            raw = json.load(response)
    except urllib.error.HTTPError as error:
        error.close()
        if error.code != 401:
            raise
        with _oauth_lock:
            token = refresh_token(keychain_read())
        request.headers["Authorization"] = "Bearer " + token
        with urllib.request.urlopen(request, timeout=20) as response:
            raw = json.load(response)
    if not same_login():
        raise ValueError("credential_changed")
    data = {"five_hour": clean_window(raw.get("five_hour")),
            "seven_day": clean_window(raw.get("seven_day")), "limits": None}
    # Scope/model labels are explicitly selected, never raw upstream dictionaries.
    if isinstance(raw.get("limits"), list):
        limits = []
        for limit in raw["limits"]:
            if not isinstance(limit, dict):
                continue
            percent = valid_percent(limit.get("percent", limit.get("utilization")))
            if percent is None:
                continue
            item = {"percent": percent}
            for key in ("kind", "group", "resets_at"):
                item[key] = public_text(limit.get(key))
            scope = limit.get("scope") or {}
            model = (scope.get("model") or {}) if isinstance(scope, dict) else {}
            if isinstance(model, dict):
                name = public_text(model.get("display_name"))
                if name:
                    item["scope"] = {"model": {"display_name": name}}
            limits.append(item)
        data["limits"] = limits or None
    if not any(data.values()):
        raise ValueError("missing_usage")
    return data


def account_state(account):
    with _registry_lock:
        return _account_states.setdefault(account["id"], {
            "lock": threading.Lock(), "identity": None, "snapshot": None,
            "state": "error", "next_at": 0.0, "attempt_at": 0.0,
        })


def fetch_registered_account(account, force=False):
    state = account_state(account)
    with state["lock"]:
        # A replacement credential must not inherit another login's snapshot.
        is_codex = account.get("provider") == "codex"
        is_gemini = account.get("provider") == "gemini"
        identity = ((account["provider"], account["_home"]) if is_codex or is_gemini else
                    (account["source"], account.get("_credential"),
                     hashlib.sha256(account.get("_token", "").encode()).digest()))
        if state["identity"] != identity:
            state.update(identity=identity, snapshot=None, state="error", next_at=0.0, attempt_at=0.0,
                         email=None, plan=None, rollout_key=None, rollout_snapshot=None)
        now = time.time()
        # Explicit refresh can bypass the normal TTL only after 60s. Failures
        # retain their backoff, so clicking Refresh cannot hammer a rejected API.
        if force and state["state"] == "ok" and now - state["attempt_at"] >= 60:
            state["next_at"] = 0.0
        if is_codex:
            snapshot, status = fetch_codex_snapshot(account, state, now)
        elif is_gemini:
            snapshot, status = fetch_gemini_snapshot(account, state, now)
        elif now >= state["next_at"]:
            state["attempt_at"] = now
            used_probe = account["source"] == "token"
            try:
                if used_probe:
                    snapshot = probe_usage(account.get("_token"))
                else:
                    try:
                        snapshot = official_usage(account.get("_credential"))
                    except Exception:
                        if not account.get("_token"):
                            raise
                        used_probe = True
                        snapshot = probe_usage(account["_token"])
                snapshot["fetched_at"] = time.time()
                snapshot.update(as_of=snapshot["fetched_at"], quota_source="probe" if used_probe else "official")
                state.update(snapshot=snapshot, state="ok",
                             next_at=time.time() + (probe_seconds() if used_probe else 60))
            except SignedOut:
                state.update(snapshot=None, state="token_rejected", next_at=time.time() + 300)
            except Exception:
                state.update(state="stale" if state["snapshot"] else "error",
                             next_at=time.time() + 300)
        if not (is_codex or is_gemini):
            snapshot, status = state["snapshot"] or {}, state["state"]
        result = {key: account.get(key) for key in
                  ("id", "label", "email", "plan", "source", "machine_login", "expires_at", "provider")}
        if is_codex:
            result.update(email=state.get("email"), plan=state.get("plan"))
        result.update({key: snapshot.get(key) for key in
                       ("five_hour", "seven_day", "limits", "fetched_at", "as_of", "quota_source")})
        result["state"] = status
        return result


def fetch_accounts():
    return {"accounts": [fetch_registered_account(a) for a in account_registry()],
            "fetched_at": time.time()}


# API credits are independent of subscription accounts and their credentials.
_credits_lock = threading.Lock()
_credits_config_lock = threading.Lock()
_costs_cache = {"at": 0.0, "key": None, "spent": None, "ttl": 0.0}
CREDITS_TIMEZONE = timezone(timedelta(hours=7))
COSTS_CACHE_SECONDS = 30 * 60
COSTS_RETRY_SECONDS = 5 * 60
PROMO_CREDIT_TOOLS = ("claude_api", "claude_api_agent", "research.mjs")


class CreditConfigError(ValueError):
    """A public, fixed diagnostic; never includes config or credential contents."""


class CreditConfigOffline(CreditConfigError):
    """A missing or online-only config must never be replaced with a new one."""


class NoCreditRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_credits_opener = urllib.request.build_opener(NoCreditRedirects())


def credit_datetime(value):
    """Normalize ISO timestamps before fromisoformat for Python 3.9 compatibility."""
    if not isinstance(value, str):
        raise ValueError("invalid timestamp")
    value = value.strip()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        return datetime.fromisoformat(value).replace(tzinfo=CREDITS_TIMEZONE)
    value = re.sub(r"Z$", "+00:00", value)
    value = re.sub(r"([+-]\d{2})(\d{2})$", r"\1:\2", value)
    value = re.sub(r"(\d{2}:\d{2}:\d{2})[.,](\d+)",
                   lambda match: match[1] + "." + (match[2] + "000000")[:6], value)
    date = datetime.fromisoformat(value)
    if date.tzinfo is None:
        date = date.replace(tzinfo=timezone.utc)
    return date


def credit_timestamp(value):
    return credit_datetime(value).timestamp()


def credit_number(value):
    if (isinstance(value, bool) or not isinstance(value, (int, float))
            or not math.isfinite(value) or value < 0):
        raise ValueError("invalid credit amount")
    return value


def credit_ledger_spend(providers):
    """Unknown/corrupt records make the affected provider's sum a lower bound."""
    defaults = [Path.home() / "Dropbox/Macbook Pro/Happlen/agents/infra/fleet/api-credits/ledger",
                Path.home() / ".local/state/api-credits/ledger"]
    override = os.environ.get("API_CREDITS_LEDGER_DIRS")
    directories = ([Path(p).expanduser() for p in override.split(os.pathsep) if p]
                   if override is not None else defaults)
    totals = {provider: [] for provider in providers}
    by_tool = {provider: {} for provider in providers}
    partial = set()
    seen = set()
    for directory in directories:
        try:
            paths = sorted(directory.glob("*.jsonl"))
        except OSError:
            partial.update(providers)
            continue
        for path in paths:
            try:
                if path.stat().st_size == 0:
                    partial.update(providers)
                with path.open(encoding="utf-8", errors="replace") as ledger:
                    for line in ledger:
                        affected = providers
                        try:
                            entry = json.loads(line)
                            if not isinstance(entry, dict):
                                raise ValueError("invalid ledger record")
                            provider = entry.get("provider")
                            if not isinstance(provider, str):
                                raise ValueError("invalid ledger provider")
                            if provider == "anthropic" and entry.get("tool") not in PROMO_CREDIT_TOOLS:
                                continue
                            affected = [identifier for identifier, binding in providers.items()
                                        if binding["type"] == provider]
                            if provider == "anthropic":
                                account = entry.get("account", "anthropic")
                                if not isinstance(account, str):
                                    raise ValueError("invalid ledger account")
                                affected = [identifier for identifier in affected
                                            if providers[identifier]["ledger_account"] == account]
                            if not affected:
                                continue
                            if "id" in entry:
                                if not isinstance(entry["id"], str) or not entry["id"]:
                                    raise ValueError("invalid ledger id")
                                identity = ("id", provider, entry.get("account"), entry["id"])
                            else:
                                identity = ("line", line.strip())
                            at = credit_timestamp(entry["ts"])
                            usd = credit_number(entry["usd"])
                            if identity in seen:
                                continue
                            seen.add(identity)
                            for identifier in affected:
                                if at > providers[identifier]["anchor_at"]:
                                    totals[identifier].append(usd)
                                    if provider == "anthropic":
                                        by_tool[identifier].setdefault(entry["tool"], []).append(usd)
                        except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
                            partial.update(affected)
            except OSError:
                partial.update(providers)
    return {provider: (math.fsum(costs), provider in partial,
                       {tool: math.fsum(amounts) for tool, amounts in by_tool[provider].items()
                        if math.fsum(amounts) > 0})
            for provider, costs in totals.items()}


def openai_credit_spend(anchor, costs_day_baseline=None, force=False):
    """Fetch without the cache lock or redirects; cache successes and failures."""
    try:
        if costs_day_baseline is not None:
            credit_number(costs_day_baseline)
        key_path = Path(os.environ.get("OPENAI_ADMIN_KEY_FILE",
                                      "~/.secrets/api-credits/openai-admin.key")).expanduser()
        key = key_path.read_text().strip()
        if not key or any(c.isspace() for c in key):
            return None
    except (OSError, UnicodeError, ValueError, OverflowError):
        return None
    cache_key = (anchor, costs_day_baseline, hashlib.sha256(key.encode()).hexdigest())
    with _credits_lock:
        if (not force and _costs_cache["key"] == cache_key
                and time.time() - _costs_cache["at"] < _costs_cache["ttl"]):
            return _costs_cache["spent"]
    spent = None
    try:
        amounts = []
        page = None
        pages = set()
        while True:
            query = {"start_time": int(anchor), "bucket_width": "1d", "limit": 180}
            if page is not None:
                query["page"] = page
            request = urllib.request.Request(
                "https://api.openai.com/v1/organization/costs?" + urlencode(query),
                headers={"Authorization": "Bearer " + key})
            with _credits_opener.open(request, timeout=20) as response:
                body = json.load(response)
            for bucket in body["data"]:
                end = credit_number(bucket["end_time"])
                if end <= anchor:
                    continue
                bucket_amounts = []
                for result in bucket["results"]:
                    amount = result["amount"]
                    currency = amount.get("currency")
                    if isinstance(currency, str) and currency.lower() == "usd":
                        bucket_amounts.append(credit_number(amount["value"]))
                total = math.fsum(bucket_amounts)
                if costs_day_baseline is not None:
                    start = credit_number(bucket.get("start_time", end - 86400))
                    if start <= anchor < end:
                        total = max(0, total - costs_day_baseline)
                amounts.append(total)
            if not body.get("has_more", False):
                break
            page = body.get("next_page")
            if not isinstance(page, str) or not page or page in pages:
                raise ValueError("invalid costs pagination")
            pages.add(page)
        spent = credit_number(math.fsum(amounts))
    except Exception:
        # HTTP errors can contain request headers. Never log or serialize them.
        pass
    with _credits_lock:
        _costs_cache.update(at=time.time(), key=cache_key, spent=spent,
                            ttl=COSTS_CACHE_SECONDS if spent is not None else COSTS_RETRY_SECONDS)
    return spent


def credit_grants(provider_type, data, anchor_at, now):
    """Build remaining-at-anchor buckets, preserving original grant amounts."""
    try:
        raw_grants = data["grants"]
        if not isinstance(raw_grants, list):
            raise ValueError()
        grants = []
        for grant in raw_grants:
            item = {"name": grant.get("name", "Credit grant"),
                    "date": grant["expires"], "at": credit_timestamp(grant["expires"]),
                    "amount": credit_number(grant["amount"]),
                    "remaining": credit_number(grant.get("remaining", grant["amount"]))}
            if "recurs" in grant:
                recurs = grant["recurs"]
                if (not isinstance(recurs, dict) or type(recurs.get("months")) is not int
                        or not 1 <= recurs["months"] <= 12):
                    raise ValueError()
                credit_number(recurs["amount"])
                item["recurs"] = recurs
            grants.append(item)
    except (AttributeError, KeyError, ValueError, TypeError, OverflowError):
        raise CreditConfigError("invalid grant") from None
    if provider_type == "anthropic":
        try:
            promo = credit_number(data["anchor"]["promo_remaining"])
            extra = credit_number(data["anchor"].get("purchased_remaining", 0))
        except (KeyError, ValueError, TypeError):
            raise CreditConfigError("invalid balance") from None
        for grant in grants:
            grant["remaining"] = 0
        if grants:
            max(grants, key=lambda grant: grant["at"])["remaining"] = promo
    else:
        extra = None
    # Grants already expired at the anchor cannot absorb subsequent spend.
    for grant in grants:
        if grant["at"] <= anchor_at:
            grant["remaining"] = 0
        grant["anchor_remaining"] = grant["remaining"]
    # A console reading already includes renewals at or before its anchor.
    try:
        for grant in grants[:]:
            if "recurs" not in grant or grant["at"] <= anchor_at:
                continue
            for _ in range(24):
                if grant["at"] > now:
                    break
                start = credit_datetime(grant["date"])
                month = start.year * 12 + start.month - 1 + grant["recurs"]["months"]
                year, month = divmod(month, 12)
                month += 1
                expiry = start.replace(year=year, month=month,
                                       day=min(start.day, calendar.monthrange(year, month)[1]))
                amount = grant["recurs"]["amount"]
                grant = {"name": grant["name"], "date": expiry.isoformat(),
                         "at": expiry.timestamp(), "start": start.isoformat(),
                         "amount": amount, "remaining": amount, "anchor_remaining": amount,
                         "synthesized": True, "recurs": grant["recurs"]}
                grants.append(grant)
    except (ValueError, OverflowError):
        raise CreditConfigError("invalid grant") from None
    return sorted(grants, key=lambda grant: grant["at"]), extra


def credit_provider(provider, provider_type, data, anchor_at, grants, extra, ledger, now):
    spent, partial, spent_by_tool = ledger
    source = "ledger_partial" if partial else "ledger"
    if provider_type == "openai":
        exact = openai_credit_spend(anchor_at, data["anchor"].get("costs_day_baseline"))
        if exact is not None:
            spent, partial, source = exact, False, "costs_api"
    unallocated = spent
    for grant in grants:
        used = min(unallocated, grant["remaining"])
        grant["remaining"] -= used
        unallocated -= used
    live = [grant for grant in grants if grant["at"] > now]
    synthesized = [grant for grant in grants if grant.get("synthesized")]
    renewal = next((grant for grant in live if "recurs" in grant), None)
    next_grant = next((grant for grant in live if grant["remaining"] > 0), None)
    note = data.get("note") or ""
    if not isinstance(note, str):
        raise CreditConfigError("invalid note")
    if partial:
        note = (note + " " if note else "") + "Upper bound: ledger is incomplete or includes usage with unknown cost."
    row = {
        "id": provider, "type": provider_type, "label": data["label"],
        "remaining": math.fsum(grant["remaining"] for grant in live),
        "granted": math.fsum(grant["amount"] for grant in live
                             if grant.get("synthesized") or grant["anchor_remaining"] > 0),
        "estimated": any(grant.get("synthesized", False) for grant in live),
        "estimated_since": (min(synthesized, key=lambda grant: credit_timestamp(grant["start"]))["start"]
                            if synthesized else None),
        "renews": {"date": renewal["date"], "amount": renewal["recurs"]["amount"]} if renewal else None,
        "spent_since_anchor": spent, "spend_source": source, "anchor_at": data["anchor"]["at"],
        "next_expiry": ({"date": next_grant["date"], "amount": next_grant["remaining"]} if next_grant else None),
        "console": data["console"], "stale_days": max(0, int((now - anchor_at) // 86400)), "note": note,
    }
    if extra is not None:
        row["extra"] = extra
    if isinstance(data.get("org"), str) and data["org"]:
        row["org"] = data["org"]
    if provider_type == "anthropic":
        account = data.get("ledger_account", "anthropic")
        row["account"] = {"anthropic": "kkpk", "anthropic-pho": "pho",
                          "anthropic-mahidol": "mahidol"}.get(account, account)
        row["anchor_balance"] = data["anchor"]["promo_remaining"]
        row["spent_by_tool"] = spent_by_tool
    else:
        balance = data["anchor"].get("remaining")
        if isinstance(balance, (int, float)) and not isinstance(balance, bool) and math.isfinite(balance):
            row["anchor_balance"] = balance
    return row


def credits_config_path():
    return Path(os.environ.get("CREDITS_CONFIG", str(
        Path.home() / "Dropbox/Macbook Pro/Happlen/agents/infra/fleet/api-credits/credits.json"))).expanduser()


def fetch_credits():
    path = credits_config_path()
    try:
        config = json.loads(path.read_text())
        providers = config["providers"]
        if not isinstance(providers, dict):
            raise ValueError()
    except FileNotFoundError:
        return {"providers": []}
    except (OSError, UnicodeError, ValueError, TypeError, KeyError):
        return {"providers": [], "error": "config unreadable"}
    now = time.time()
    prepared = {}
    errors = {}
    for provider, data in providers.items():
        try:
            if not isinstance(data.get("label"), str) or not isinstance(data.get("console"), str):
                raise CreditConfigError("invalid provider")
            provider_type = data.get("type", provider)
            if provider_type not in ("anthropic", "openai"):
                raise CreditConfigError("invalid type")
            ledger_account = data.get("ledger_account", "anthropic")
            if provider_type == "anthropic" and (not isinstance(ledger_account, str) or not ledger_account):
                raise CreditConfigError("invalid ledger account")
            try:
                anchor_at = credit_timestamp(data["anchor"]["at"])
            except (KeyError, ValueError, TypeError, OverflowError):
                raise CreditConfigError("invalid anchor") from None
            grants, extra = credit_grants(provider_type, data, anchor_at, now)
            prepared[provider] = {"type": provider_type, "anchor_at": anchor_at,
                                  "ledger_account": ledger_account, "grants": grants, "extra": extra}
        except Exception as error:
            errors[provider] = str(error) if isinstance(error, CreditConfigError) else "invalid provider"
    ledger = credit_ledger_spend(prepared)
    result = []
    for provider, data in providers.items():
        provider_type = data.get("type", provider) if isinstance(data, dict) else provider
        try:
            if provider in errors:
                raise CreditConfigError(errors[provider])
            binding = prepared[provider]
            row = credit_provider(provider, binding["type"], data, binding["anchor_at"],
                                  binding["grants"], binding["extra"], ledger[provider], now)
        except Exception as error:
            row = {"id": provider, "label": provider,
                   "error": str(error) if isinstance(error, CreditConfigError) else "invalid provider"}
            if isinstance(provider_type, str) and provider_type in ("anthropic", "openai"):
                row["type"] = provider_type
            if isinstance(data, dict):
                for field in ("label", "console"):
                    if isinstance(data.get(field), str):
                        row[field] = data[field]
        result.append(row)
    return {"providers": result, "updated_at": now}


def update_credit_anchor(update):
    """Record a console reading, preserving unknown config fields and a daily backup."""
    if not isinstance(update, dict) or not isinstance(update.get("id"), str):
        raise CreditConfigError("invalid body")
    try:
        balance = credit_number(update["balance"])
        if balance > 100000:
            raise ValueError()
    except (KeyError, ValueError, OverflowError):
        raise CreditConfigError("invalid balance") from None
    path = credits_config_path()
    with _credits_config_lock:
        try:
            # Dropbox placeholders must be rejected before reading/hydrating.
            if path.stat().st_size == 0:
                raise CreditConfigOffline("config offline")
            config = json.loads(path.read_text(encoding="utf-8"))
            providers = config["providers"]
            if not isinstance(providers, dict):
                raise ValueError()
        except CreditConfigOffline:
            raise
        except FileNotFoundError:
            raise CreditConfigOffline("config offline") from None
        except (OSError, UnicodeError, ValueError, TypeError, KeyError, RecursionError):
            raise CreditConfigError("config unreadable") from None
        provider = update["id"]
        if provider not in providers:
            raise CreditConfigError("unknown provider")
        data = providers[provider]
        now = datetime.fromtimestamp(time.time(), CREDITS_TIMEZONE).replace(microsecond=0)
        today = now.date().isoformat()
        expiry = None
        if "expires" in update:
            try:
                value = update["expires"]
                if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
                    raise ValueError()
                expiry = credit_datetime(value)
                if expiry.date() <= now.date():
                    raise ValueError()
            except (ValueError, OverflowError):
                raise CreditConfigError("invalid expiry") from None
        try:
            provider_type = data.get("type", provider)
            if (provider_type not in ("openai", "anthropic")
                    or not isinstance(data.get("label"), str)
                    or not isinstance(data.get("console"), str)):
                raise CreditConfigError("invalid provider")
            anchor = data["anchor"]
            anchor_at = credit_timestamp(anchor["at"])
            credit_grants(provider_type, data, anchor_at, now.timestamp())
        except (AttributeError, KeyError, ValueError, TypeError, OverflowError) as error:
            if isinstance(error, CreditConfigError):
                raise
            raise CreditConfigError("invalid provider") from None
        grants = data["grants"]
        latest = max(grants, key=lambda grant: credit_timestamp(grant["expires"]), default=None)
        if expiry is not None and (latest is None or expiry.timestamp() > credit_timestamp(latest["expires"])):
            target = {"name": latest.get("name", "Credit grant") if latest else "Credit grant",
                      "amount": latest["recurs"]["amount"] if latest and "recurs" in latest else balance,
                      "remaining": balance, "received": today, "expires": expiry.isoformat()}
            if latest and "recurs" in latest:
                target["recurs"] = latest.pop("recurs")
            grants.append(target)
        else:
            target = max((grant for grant in grants if credit_timestamp(grant["expires"]) > now.timestamp()),
                         key=lambda grant: credit_timestamp(grant["expires"]), default=None)
            if target is None:
                raise CreditConfigError("no live grant")
            target["remaining"] = balance
            if expiry is not None:
                target["expires"] = expiry.isoformat()
        if provider_type == "openai":
            for grant in grants:
                if grant is not target and credit_timestamp(grant["expires"]) > now.timestamp():
                    grant["remaining"] = 0
            anchor["remaining"] = balance
            anchor.pop("costs_day_baseline", None)
            utc_day = now.astimezone(timezone.utc).replace(hour=0, minute=0, second=0)
            baseline = openai_credit_spend(utc_day.timestamp(), force=True)
            if baseline is not None:
                anchor["costs_day_baseline"] = baseline
        else:
            anchor["promo_remaining"] = balance
        anchor.update(at=now.isoformat(timespec="seconds"), source="widget update")
        temp_path = None
        try:
            backup = path.with_name(path.name + ".bak-" + today)
            if not backup.exists():
                shutil.copy2(path, backup)
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                             prefix=path.name + ".", suffix=".tmp", delete=False) as output:
                temp_path = Path(output.name)
                json.dump(config, output, indent=2, ensure_ascii=False)
                output.write("\n")
            os.replace(temp_path, path)
        except (OSError, ValueError, TypeError):
            raise CreditConfigError("config unwritable") from None
        finally:
            if temp_path is not None:
                try:
                    temp_path.unlink()
                except OSError:
                    pass
        with _credits_lock:
            _costs_cache.update(at=0.0, key=None, spent=None, ttl=0.0)
    return next(row for row in fetch_credits()["providers"] if row["id"] == provider)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, code, value):
        self._send(code, json.dumps(value, separators=(",", ":")).encode(),
                   "application/json")

    def _allow_widget_post(self):
        return (self._host_is_local()
                and self.headers.get("X-Widget") == "1"
                and "Origin" not in self.headers)

    def _host_is_local(self):
        # the socket is bound to 127.0.0.1, but a rebound DNS name still resolves
        # there: without this, a page could read the account email over GET
        host = (self.headers.get("Host") or "").split(":")[0].strip("[]")
        return host in ("127.0.0.1", "localhost", "::1", "")

    def do_GET(self):
        if not self._host_is_local():
            self._json(403, {"error": "forbidden"})
            return
        path = urlparse(self.path).path
        if path == "/api/ping":
            self._json(200, {"ok": True, "version": SERVER_VERSION})
        elif path == "/api/accounts":
            try:
                self._json(200, fetch_accounts())
            except Exception:
                self._json(503, {"error": "accounts_unavailable"})
        elif path == "/api/credits":
            try:
                self._json(200, fetch_credits())
            except Exception:
                self._json(503, {"error": "credits_unavailable"})
        elif path == "/api/account":
            try:
                self._json(200, fetch_account())
            except Exception:
                self._json(200, {"logged_in": False})
        elif path == "/api/usage":
            try:
                body = json.dumps(fetch_usage()).encode()
                self._send(200, body, "application/json")
            except Exception as e:
                # carry the upstream status: a bare "HTTPError" cannot tell an
                # expired token from a rate limit when diagnosing over ssh
                detail = {"error": type(e).__name__}
                code = getattr(e, "code", None)
                if code is not None:
                    detail["status"] = code
                reason = getattr(e, "reason", None)
                if reason is not None:
                    detail["reason"] = str(reason)[:120]
                self._send(502, json.dumps(detail).encode(), "application/json")
        elif path in ("/", "/index.html"):
            html = (DIR / "widget.html").read_bytes()
            self._send(200, html, "text/html; charset=utf-8")
        else:
            self._send(404, b"not found", "text/plain")

    def do_POST(self):
        if not self._allow_widget_post():
            self._json(403, {"ok": False, "error": "forbidden"})
            return

        parsed = urlparse(self.path)
        # Any mention of dry means dry. Matching the exact list ["1"] failed
        # open: `?dry=1&dry=1` and `?dry=1&x=y` both parse to something else and
        # would have run the real logout from a URL that visibly says dry=1.
        dry = "dry" in parse_qs(parsed.query, keep_blank_values=True)
        if parsed.path == "/api/credits/anchor":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 4096:
                    raise ValueError()
                body = self.rfile.read(length)
                if len(body) != length:
                    raise ValueError()
                update = json.loads(body)
            except (ValueError, UnicodeError, OverflowError, RecursionError):
                self._json(400, {"ok": False, "error": "invalid body"})
                return
            try:
                self._json(200, {"ok": True, "provider": update_credit_anchor(update)})
            except CreditConfigOffline as error:
                self._json(409, {"ok": False, "error": str(error)})
            except CreditConfigError as error:
                self._json(400, {"ok": False, "error": str(error)})
        elif parsed.path == "/api/quit":
            self._json(200, {"ok": True})
            self.wfile.flush()
            threading.Thread(target=self.server.shutdown, daemon=True).start()
        elif parsed.path == "/api/refresh":
            account_id = parse_qs(parsed.query).get("account", [None])[0]
            account = next((a for a in account_registry() if a["id"] == account_id), None)
            if account is None:
                self._json(404, {"error": "not_found"})
            else:
                self._json(200, fetch_registered_account(account, force=True))
        elif parsed.path == "/api/logout":
            binary = claude_command()
            if binary:
                command = [binary, "auth", "logout"]
                method = "claude"
            else:
                command = ["security", "delete-generic-password", "-s", SERVICE]
                method = "keychain"
            if dry:
                self._json(200, {
                    "ok": True, "dry": True, "would_run": command,
                })
                return
            try:
                # hold the oauth lock so a refresh cannot be mid-flight and
                # write the rotated credentials back after logout removed them
                with _oauth_lock:
                    subprocess.run(command, check=True, capture_output=True,
                                   text=True, timeout=30)
                clear_caches()
                self._json(200, {"ok": True, "method": method})
            except Exception as error:
                self._json(500, {
                    "ok": False, "error": type(error).__name__,
                })
        elif parsed.path == "/api/login":
            binary = claude_command()
            if not binary:
                self._json(404, {"ok": False, "error": "claude_not_found"})
                return
            shell_command = shlex.quote(binary) + " auth login"
            command = [
                "osascript",
                "-e", 'tell application "Terminal" to activate',
                "-e", 'tell application "Terminal" to do script '
                      + json.dumps(shell_command),
            ]
            if dry:
                self._json(200, {
                    "ok": True, "dry": True, "would_run": command,
                })
                return
            try:
                subprocess.run(command, check=True, capture_output=True,
                               text=True, timeout=30)
                clear_caches()
                self._json(200, {"ok": True})
            except Exception as error:
                self._json(500, {
                    "ok": False, "error": type(error).__name__,
                })
        else:
            self._json(404, {"ok": False, "error": "not_found"})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", PORT), Handler) as httpd:
        httpd.serve_forever()
