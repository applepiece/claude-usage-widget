"""Read-only checks for the feature's wiring, translations, and bundled glyphs."""
import hashlib
import json
from pathlib import Path
import re

root = Path(__file__).resolve().parents[2]
catalog = json.loads((root / 'Resources/Localizable.xcstrings').read_text())['strings']
files = [root / 'Packages/UsageKit/Sources/UsageKit/ClaudeApps.swift',
         *sorted((root / 'Sources/ClaudeUsage/Services').glob('ClaudeApp*.swift')),
         *sorted((root / 'Sources/ClaudeUsage/Settings').glob('ClaudeApp*.swift'))]
keys = set()
for path in files:
    for match in re.finditer(r'String\(localized: "((?:\\.|[^"\\])*)"', path.read_text()):
        key = match.group(1)
        while '\\(' in key:
            start = key.index('\\(')
            cursor, depth = start + 2, 1
            while depth:
                if key[cursor] == '(':
                    depth += 1
                elif key[cursor] == ')':
                    depth -= 1
                cursor += 1
            expression = key[start + 2:cursor - 1]
            placeholder = '%lld' if expression.endswith('.count') else '%d' if expression == 'process.terminationStatus' else '%@'
            key = key[:start] + placeholder + key[cursor:]
        keys.add(key)
keys.update(['Claude Apps', 'Manage Claude Apps…', 'Desktop widget preview', '%lld providers',
             'Previous page', 'Next page', 'Page %lld of %lld', 'Help'])
for key in keys:
    assert key in catalog, f'Missing localization: {key}'
    for language in ['en', 'th']:
        assert catalog[key].get('localizations', {}).get(language, {}).get('stringUnit', {}).get('value'), (key, language)
link = root / 'Sources/ClaudeUsage/Localizable.xcstrings'
assert link.is_symlink() and link.resolve() == root / 'Resources/Localizable.xcstrings'
assert 'MARKETING_VERSION = 3.8.0' in (root / 'Config/Shared.xcconfig').read_text()
assert 'CURRENT_PROJECT_VERSION = 383' in (root / 'Config/Shared.xcconfig').read_text()
assert 'SERVER_VERSION = "3.8.0"' in (root / 'server.py').read_text()
assert 'settings-claude-apps' in (root / 'Sources/ClaudeUsage/Debug/QAOptions.swift').read_text()
assert 'claude-app-permissions' in (root / 'Sources/ClaudeUsage/Debug/QAOptions.swift').read_text()
assert 'add-claude-app' in (root / 'Sources/ClaudeUsage/Debug/QAOptions.swift').read_text()
main = (root / 'Sources/ClaudeUsage/App/main.swift').read_text()
assert main.index('ClaudeAppCLI.run') < main.index('NSApplication.shared')
css = Path('/Users/heng/opt/pulse/node_modules/remixicon/fonts/remixicon.css').read_text()
profiles = files[0].read_text()
glyphs = re.findall(r'\.init\(name: "([a-z-]+)", codePoint: (0x[0-9a-f]+)\)', profiles)
assert len(glyphs) == len(set(name for name, _ in glyphs)) == 24
for name, code in glyphs:
    assert f'.ri-{name}:before {{ content: "\\{int(code, 16):x}"; }}' in css, name
for path in files:
    assert 'removeItem(' not in path.read_text(), f'Unexpected deletion: {path}'
font = (root / 'Resources/Fonts/remixicon.ttf').read_bytes()
original = Path('/Users/heng/opt/pulse/node_modules/remixicon/fonts/remixicon.ttf').read_bytes()
assert hashlib.sha256(font).digest() == hashlib.sha256(original).digest()
print(f'Static checks passed: {len(keys)} localized keys (English/Thai), 24 glyphs, version 3.8.0/383, font copy, CLI order, symlink.')
