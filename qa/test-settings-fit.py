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
    def check(self, route, width, height, *, overflow=0, version='3.8.0 381', content=None, ready=True):
        directory = Path(tempfile.mkdtemp(prefix='settings-fit-checker-', dir=ROOT / '.build'))
        stem = directory / (route + '-light')
        log = f'QA-VERSION {version}\nQA-SIZE {route} {width} {height} 2\n'
        if ready:
            log += f'QA-READY 1234 {route}\n'
        if overflow is not None:
            log += f'QA-OVERFLOW {route} {overflow}\n'
        if route.startswith('settings-'):
            log += f'QA-CONTENT {route} {content if content is not None else height}\n'
        stem.with_suffix('.log').write_text(log)
        stem.with_suffix('.png').write_bytes(b'\x89PNG\r\n\x1a\n' + struct.pack('>I', 13) + b'IHDR' + struct.pack('>II', width * 2, height * 2))
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return fit.check_snapshot(directory, route, 'light')

    def test_tabs_and_new_sheet_routes_at_boundaries(self):
        for route in ('settings-accounts', 'settings-accounts-hidden'):
            with self.subTest(route=route):
                self.assertTrue(self.check(route, 640, 560))
        for route in ('add-credit', 'add-api-credit'):
            with self.subTest(route=route):
                self.assertTrue(self.check(route, 520, 460))
        self.assertTrue(self.check('api-credit-remove-alert', 600, 480))

    def test_clipped_form_fails_even_when_window_fits(self):
        self.assertFalse(self.check('settings-accounts', 640, 560, overflow=1))
        self.assertFalse(self.check('settings-accounts', 640, 560, content=580))
        self.assertFalse(self.check('settings-accounts', 640, 560, overflow=None))
        self.assertFalse(self.check('add-api-credit', 520, 460, overflow=1))

    def test_oversize_and_stale_metadata_fail(self):
        for route, width, height in [('settings-accounts', 641, 560), ('settings-layout', 640, 561),
                                     ('add-api-credit', 521, 460), ('add-api-credit', 520, 461),
                                     ('add-credit', 560, 538)]:
            with self.subTest(route=route, width=width, height=height):
                self.assertFalse(self.check(route, width, height))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.7.2 373'))
        self.assertFalse(self.check('settings-about', 640, 260, version='3.8.0 380'))
        self.assertFalse(self.check('settings-about', 640, 260, ready=False))


if __name__ == '__main__':
    unittest.main()
