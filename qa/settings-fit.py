"""Check retained 2× Settings snapshots; this program never launches an app."""
import math
from pathlib import Path
import re
import struct
import sys

CONFIG = (Path(__file__).resolve().parents[1] / "Config/Shared.xcconfig").read_text()
VERSION = " ".join(re.search(rf"^{key}\s*=\s*(\S+)", CONFIG, re.M)[1]
                   for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION"))

ROUTES = (
    "settings-general", "settings-menubar", "settings-layout", "settings-accounts",
    "settings-claude-apps", "settings-claude-apps-empty", "settings-about",
    "add-claude-app", "edit-claude-app", "add-claude-app-progress",
    "claude-app-permissions", "add-account-claude", "add-account-codex",
    "add-account-gemini", "add-credit", "account-shortname",
    "add-api-credit", "api-credit-remove-alert", "settings-accounts-hidden",
    "settings-accounts-selected", "settings-accounts-sync", "add-account",
    "signin-waiting", "signin-code", "signin-duplicate", "signin-ready", "signin-failed",
    "remove-account", "other-macs",
)


def check_snapshot(directory, route, appearance):
    stem = directory / f"{route}-{appearance}"
    width = height = 0
    try:
        log = stem.with_suffix(".log").read_text()
        assert re.search(rf"^QA-READY \d+ {re.escape(route)}$", log, re.M), "missing QA-READY"
        assert f"QA-VERSION {VERSION}\n" in log, f"build {VERSION} first"
        overflow = re.search(rf"^QA-OVERFLOW {re.escape(route)} (\d+)$", log, re.M)
        assert overflow, "missing native form/list overflow metadata"
        assert int(overflow[1]) == 0, "native form content is clipped or an inner view scrolls"
        size = re.search(rf"^QA-SIZE {re.escape(route)} ([\d.]+) ([\d.]+) 2$", log, re.M)
        assert size, "missing 2× point-size metadata"
        point_width, point_height = map(float, size.groups())
        with stem.with_suffix(".png").open("rb") as image:
            header = image.read(24)
        assert header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR", "invalid PNG"
        pixels_wide, pixels_high = struct.unpack(">II", header[16:24])
        width, height = pixels_wide / 2, pixels_high / 2
        assert (pixels_wide, pixels_high) == (math.ceil(point_width * 2), math.ceil(point_height * 2)), "PNG scale mismatch"
        if route.startswith("settings-"):
            accounts = route.startswith("settings-accounts")
            assert width == 640 and height > 0, "tab must be 640 pt wide with positive height"
            height_limit = 820 if route == "settings-accounts-hidden" else 780 if accounts else 560  # 8+4 real rows; fits a 13" Air
            assert height <= height_limit, f"tab exceeds 640 × {height_limit} pt"
            content = re.search(rf"^QA-CONTENT {re.escape(route)} ([\d.]+)$", log, re.M)
            assert content, "missing intrinsic page height"
            maximum = re.search(rf"^QA-MAX-CONTENT {re.escape(route)} ([\d.]+)$", log, re.M)
            assert maximum, "missing screen height limit"
            viewport = re.search(rf"^QA-VIEWPORT {re.escape(route)} ([\d.]+)$", log, re.M)
            assert viewport, "missing form viewport height"
            natural, cap = float(content[1]), float(maximum[1])
            assert natural > 0 and cap > 0, "invalid content height"
            expected = min(natural, cap)
            assert abs(float(viewport[1]) - expected) <= 1, "form is clipped or exceeds its content/screen limit"
            assert float(viewport[1]) <= point_height + 0.5, "viewport is clipped by the window"
            if accounts:
                counts = re.search(rf"^QA-ACCOUNTS {re.escape(route)} ([\d ]+)$", log, re.M)
                assert counts and list(map(int, counts[1].split())) == [8, 4, 2, 2, 4, 3, 1, 1, 1, 1], "incorrect Accounts sample counts"
        elif route == "add-account" or route.startswith("signin-") or route.startswith("add-account-"):
            assert width == 460 and 0 < height <= 480, "sign-in sheet exceeds 460 × 480 pt"
        elif route in ("add-credit", "add-api-credit"):
            assert width == 520 and 0 < height <= 460, "API credit sheet exceeds 520 × 460 pt"
        else:
            assert 0 < width <= 600 and 0 < height <= 480, "sheet exceeds 600 × 480 pt"
    except (OSError, ValueError, struct.error, AssertionError) as error:
        print(f"{route} {width:g} {height:g} FAIL")
        print(f"{appearance}/{route}: {error}", file=sys.stderr)
        return False
    print(f"{route} {width:g} {height:g} PASS")
    return True


def main():
    if sys.argv[1:] == ["--routes"]:
        print("\n".join(ROUTES))
        return 0
    if len(sys.argv) != 2:
        print("Usage: python3 qa/settings-fit.py SNAPSHOT_DIRECTORY | --routes", file=sys.stderr)
        return 2
    directory = Path(sys.argv[1])
    passed = True
    for appearance in ("light", "dark"):
        print(f"# {appearance}: route width height PASS|FAIL (points)")
        for route in ROUTES:
            passed = check_snapshot(directory, route, appearance) and passed
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
