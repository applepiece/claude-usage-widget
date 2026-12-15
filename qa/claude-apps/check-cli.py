"""Verify real CLI code via a QA-only console harness; never launch a GUI."""
import json
from pathlib import Path
import struct
import subprocess
import sys
import zlib

root = Path(sys.argv[1])
binary = root / 'claude-apps-check'
listing = json.loads((root / 'list.json').read_text())
assert listing['main']['id'] == 'main'
assert listing['main']['bundleIdentifier'] == 'com.anthropic.claudefordesktop'
assert listing['main']['signingMode'] is None
assert listing['main']['menuBarEnabled'] is True
assert {p['id'] for p in listing['profiles']} == {'work', 'personal'}
assert listing['legacyLaunchers'][0]['slug'] == 'team'
assert listing['main']['signedIn'] is True
assert listing['main']['signature'] is None  # The original keeps its official signature.
for profile in listing['profiles']:
    assert profile['signature'] == 'adhoc-ok'
    assert profile['bundleIdentifier'] == 'com.anthropic.claudefordesktop.account.' + profile['id']
    assert profile['signingMode'] == 'adhoc'
    assert profile['sourceVersion'] == '19.9903.1'
    assert profile['updateReady'] is True
    assert profile['signedIn'] == (profile['id'] == 'work')
assert all(p['dataDirectory'].startswith('/ClaudeApps-QA/') for p in listing['profiles'])
def pixels(png):
    # Decode the five PNG scanline filters using only the Python standard library.
    offset, encoded = 8, bytearray()
    width, height = struct.unpack('>II', png[16:24])
    assert png[24:26] == bytes([8, 6]), 'Expected RGBA8'
    while offset < len(png):
        size = struct.unpack('>I', png[offset:offset + 4])[0]
        if png[offset + 4:offset + 8] == b'IDAT':
            encoded.extend(png[offset + 8:offset + 8 + size])
        offset += size + 12
    raw = zlib.decompress(encoded)
    stride, rows, previous = width * 4, [], bytearray(width * 4)
    for y in range(height):
        start = y * (stride + 1)
        kind, row = raw[start], bytearray(raw[start + 1:start + stride + 1])
        for x in range(stride):
            left = row[x - 4] if x >= 4 else 0
            above = previous[x]
            upper_left = previous[x - 4] if x >= 4 else 0
            if kind == 1: prediction = left
            elif kind == 2: prediction = above
            elif kind == 3: prediction = (left + above) // 2
            elif kind == 4:
                p = left + above - upper_left
                distances = [abs(p - left), abs(p - above), abs(p - upper_left)]
                prediction = [left, above, upper_left][distances.index(min(distances))]
            else:
                assert kind == 0
                prediction = 0
            row[x] = (row[x] + prediction) & 255
        rows.append(row)
        previous = row
    return rows

for name in ['star', 'ph']:
    data = (root / f'{name}.png').read_bytes()
    assert data[:8] == b'\x89PNG\r\n\x1a\n'
    assert struct.unpack('>II', data[16:24]) == (1024, 1024)
    rows = pixels(data)
    assert all(row[x] == 255 for row in rows for x in range(3, len(row), 4)), 'Canvas must be opaque'
    expected = (255, 138, 0, 255) if name == 'star' else (62, 99, 221, 255)
    assert tuple(rows[870][724 * 4:724 * 4 + 4]) == expected, 'Badge must use the exact sRGB swatch'
    assert tuple(rows[910][724 * 4:724 * 4 + 4]) == (255, 255, 255, 255), 'Badge needs the white ring'
for args in [[], ['unknown'], ['render', '--glyph', 'star-line', '--color', 'FF8A00', '--out', str(root / 'invalid.png')],
             ['render', '--letters', 'ABC', '--color', 'FF8A00', '--out', str(root / 'invalid.png')],
             ['render', '--letters', 'PH', '--color', '000000', '--out', str(root / 'invalid.png')],
             ['render', '--letters', 'PH', '--color', '##FF8A00', '--out', str(root / 'invalid.png')],
             ['render', '--glyph', 'star-fill', '--letters', 'PH'], ['render', '--glyph', 'star-fill', '--glyph', 'heart-fill'],
             ['render', '--letters', 'PH', '--color', '3E63DD', '--out', '/Applications/Claude.app/Contents/Resources/electron.icns'],
             ['list', 'extra'], ['install', 'work'], ['convert', 'Team'], ['menubar', 'main', 'off'], ['repair'], ['rebuild', 'work'], ['open', 'work'], ['permissions', 'work']]:
    result = subprocess.run([str(binary), *args], capture_output=True, text=True)
    assert result.returncode != 0, args
    assert not result.stdout, args
    assert len(result.stderr.splitlines()) == 1, (args, result.stderr)
assert not (root / 'invalid.png').exists()
print('QA CLI passed: 2 opaque sRGB PNGs, JSON list, 17 one-line error/QA isolation checks, signing/update/sign-in/permissions fields.')
