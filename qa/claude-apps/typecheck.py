"""Type-check only: no app build, linking, GUI, server, or profile access."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
module = root / 'Packages/UsageKit/.build/out/Products/Debug'
if not (module / 'UsageKit.swiftmodule').exists():
    raise SystemExit('Run UsageKit swift test first to produce its module.')
command = [
    '/usr/bin/xcrun', 'swiftc', '-typecheck', '-target', 'arm64-apple-macosx14.0',
    '-swift-version', '6', '-strict-concurrency=complete', '-warnings-as-errors',
    '-Xfrontend', '-disable-sandbox',
    '-Xfrontend', '-in-process-plugin-server-path', '-Xfrontend',
    '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/libSwiftInProcPluginServer.dylib',
    '-module-cache-path', str(root / '.build/clang-cache'), '-I', str(module),
    *map(str, sorted((root / 'Sources/ClaudeUsage').rglob('*.swift'))),
]
log = root / '.build/claude-apps-typecheck.log'
with log.open('w') as output:
    result = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT)
print(log.read_text()[-20000:] if result.returncode else 'Swift 6 strict-concurrency typecheck passed (warnings as errors).')
raise SystemExit(result.returncode)
