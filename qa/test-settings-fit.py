"""Synthetic checker tests, not app renders. Retains fixtures under .build/."""
import contextlib
import importlib.util
import io
from pathlib import Path
import struct
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('settings_fit', ROOT / 'qa/settings-fit.py')
fit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fit)


class FitCheckerTests(unittest.TestCase):
    def check(self, route, width, height, *, overflow=0, version=fit.VERSION, content=None, cap=900,
              viewport=None, counts='8 4 2 2 4 3 1 1 1 1', ready=True):
        directory = Path(tempfile.mkdtemp(prefix='settings-fit-checker-', dir=ROOT / '.build'))
        stem = directory / (route + '-light')
        log = f'QA-VERSION {version}\nQA-SIZE {route} {width} {height} 2\n'
        if ready:
            log += f'QA-READY 1234 {route}\n'
        if overflow is not None:
            log += f'QA-OVERFLOW {route} {overflow}\n'
        if route.startswith('settings-'):
            log += f'QA-CONTENT {route} {content if content is not None else height}\n'
            if cap is not None:
                log += f'QA-MAX-CONTENT {route} {cap}\n'
            log += f'QA-VIEWPORT {route} {viewport if viewport is not None else height}\n'
        if route.startswith('settings-accounts'):
            log += f'QA-ACCOUNTS {route} {counts}\n'
        stem.with_suffix('.log').write_text(log)
        stem.with_suffix('.png').write_bytes(b'\x89PNG\r\n\x1a\n' + struct.pack('>I', 13) + b'IHDR' + struct.pack('>II', width * 2, height * 2))
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return fit.check_snapshot(directory, route, 'light')

    def test_tabs_and_new_sheet_routes_at_boundaries(self):
        for route, limit in (('settings-accounts', 780), ('settings-accounts-hidden', 820),
                             ('settings-accounts-selected', 780)):
            with self.subTest(route=route):
                self.assertTrue(self.check(route, 640, 560))
                self.assertTrue(self.check(route, 640, limit))
                self.assertFalse(self.check(route, 640, limit + 1))
                self.assertFalse(self.check(route, 640, 1023))
                self.assertTrue(self.check(route, 640, 600, content=limit, cap=600))
                self.assertTrue(self.check(route, 640, limit, content=1000, cap=limit))  # G4: outer form scrolls past the screen cap
        for route in ('add-credit', 'add-api-credit'):
            with self.subTest(route=route):
                self.assertTrue(self.check(route, 520, 460))
        self.assertTrue(self.check('api-credit-remove-alert', 600, 480))

    def test_sign_in_and_sync_routes(self):
        for route in ("add-account", "signin-waiting", "signin-code", "signin-duplicate",
                      "signin-ready", "signin-failed"):
            with self.subTest(route=route):
                self.assertIn(route, fit.ROUTES)
                self.assertTrue(self.check(route, 460, 480))
                self.assertFalse(self.check(route, 461, 480))
                self.assertFalse(self.check(route, 460, 481))
        for route in ("other-macs", "remove-account"):
            self.assertIn(route, fit.ROUTES)
            self.assertTrue(self.check(route, 480, 400))
            self.assertFalse(self.check(route, 480, 400, overflow=1))
        self.assertIn("settings-accounts-sync", fit.ROUTES)
        self.assertTrue(self.check("settings-accounts-sync", 640, 780))
        self.assertFalse(self.check("settings-accounts-sync", 640, 781))
        self.assertFalse(self.check("settings-accounts", 640, 780, counts="7 3 2 2 4 3 1 1 1 1"))
        self.assertFalse(self.check("settings-accounts", 640, 780, version="3.8.0 383"))

    def test_clipped_form_fails_even_when_window_fits(self):
        self.assertFalse(self.check('settings-accounts', 640, 560, overflow=1))
        self.assertFalse(self.check('settings-accounts', 640, 560, content=580))
        self.assertFalse(self.check('settings-accounts', 640, 560, overflow=None))
        self.assertFalse(self.check('settings-accounts', 640, 560, cap=None))
        self.assertFalse(self.check('settings-accounts', 640, 590, content=640, cap=600))
        self.assertFalse(self.check('settings-accounts', 640, 600, content=640, cap=600, overflow=1))
        self.assertFalse(self.check('settings-accounts', 640, 640, content=600))
        self.assertFalse(self.check('settings-accounts', 640, 600, viewport=640))
        self.assertFalse(self.check('settings-accounts', 640, 600, counts='3 1 1 1 2 1 1 0 1 1'))
        self.assertFalse(self.check('add-api-credit', 520, 460, overflow=1))

    def test_oversize_and_stale_metadata_fail(self):
        for route, width, height in [('settings-accounts', 641, 560), ('settings-layout', 640, 561),
                                     ('add-api-credit', 521, 460), ('add-api-credit', 520, 461),
                                     ('add-credit', 560, 538)]:
            with self.subTest(route=route, width=width, height=height):
                self.assertFalse(self.check(route, width, height))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.7.2 373'))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.8.0 380'))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.8.0 381'))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.8.0 382'))
        self.assertFalse(self.check('settings-about', 640, 260, ready=False))


if __name__ == '__main__':
    unittest.main()
