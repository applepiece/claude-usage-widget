"""Console-only native Settings and localization contracts. Never launches an app."""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def localized_keys():
    files = [*sorted((ROOT / 'Sources/ClaudeUsage/Settings').glob('*.swift')),
             ROOT / 'Packages/UsageKit/Sources/UsageKit/CreditSettings.swift',
             ROOT / 'Packages/UsageKit/Sources/UsageKit/AccountManagement.swift']
    keys = set()
    pattern = r'(?:String\(localized:|(?:Text|Button|Toggle|Section|Menu|Picker|SecureField|TextField|Label|Link|LabeledContent|DisclosureGroup)\(|title:|\.alert\()\s*"((?:\\.|[^"\\])*)"'
    for path in files:
        for match in re.finditer(pattern, path.read_text()):
            key = match[1]
            if not key:
                continue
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
                number = expression.endswith('.count') or expression in ('hiddenCount', 'usageRestoreCount', 'host.pending', 'currentPage + 1', 'lastPage + 1')
                key = key[:start] + ('%lld' if number else '%@') + key[cursor:]
            keys.add(key)
    return keys


def main():
    catalog = json.loads((ROOT / 'Resources/Localizable.xcstrings').read_text())['strings']
    missing = []
    for key in sorted(localized_keys()):
        for language in ('en', 'th'):
            if not catalog.get(key, {}).get('localizations', {}).get(language, {}).get('stringUnit', {}).get('value'):
                missing.append((key, language))
    assert not missing, 'Missing Settings translations: ' + repr(missing)
    layout = (ROOT / 'Sources/ClaudeUsage/Settings/SettingsLayout.swift').read_text()
    assert 'Form { content }' in layout and '.formStyle(.grouped)' in layout
    for path in (ROOT / 'Sources/ClaudeUsage/Settings').glob('*.swift'):
        source = path.read_text()
        for obsolete in ('SettingsGroup', 'SettingsHelp', 'Tip:', '.shadow(', 'plus.circle.fill', 'minus.circle.fill'):
            assert obsolete not in source, (path, obsolete)
    assert 'settingsList(' not in layout and '.scrollDisabled(true)' not in layout
    form = layout[layout.index('struct SettingsForm<'):layout.index('private struct SettingsFormLayout')]
    assert '.controlSize(.small)' not in form
    for name in ('AccountsSettings', 'ClaudeAppsSettings', 'SettingsViews'):
        source = (ROOT / f'Sources/ClaudeUsage/Settings/{name}.swift').read_text()
        assert 'List(selection:' not in source and '.settingsList(' not in source
    accounts = (ROOT / 'Sources/ClaudeUsage/Settings/AccountsSettings.swift').read_text()
    assert '.font(.callout)' not in accounts and '.font(.footnote)' not in accounts
    model = (ROOT / 'Sources/ClaudeUsage/App/AppModel.swift').read_text()
    assert 'self.adminKeys = isQA ? nil :' in model
    assert 'guard !isQA else { return }' in model
    draft = (ROOT / 'Packages/UsageKit/Sources/UsageKit/AccountManagement.swift').read_text()
    assert 'adminKey' not in draft and 'admin_key' not in draft
    qa = (ROOT / 'Sources/ClaudeUsage/Debug/QAOptions.swift').read_text()
    routes = (ROOT / 'qa/settings-fit.py').read_text()
    for route in ('add-api-credit', 'api-credit-remove-alert', 'settings-accounts-hidden', 'settings-accounts-selected'):
        assert route in qa and route in routes, route
    print(f'Native Settings source checks passed; {len(localized_keys())} English/Thai keys verified.')


if __name__ == '__main__':
    main()
