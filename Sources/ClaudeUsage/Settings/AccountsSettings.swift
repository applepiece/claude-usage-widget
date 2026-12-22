import AppKit
import SwiftUI
import UsageKit

@MainActor
struct AccountsSettings: View {
    let model: AppModel
    @State private var selectedAccount: String?
    @State private var selectedCredit: String?
    @State private var hiddenExpanded = false
    @State private var hiddenUsageExpanded = false
    @State private var saving = false
    @State private var serverError: String?
    @State private var hiding = false
    @State private var removingKey: CreditProvider?
    @State private var editingKey: CreditProvider?

    private var removingAccount: UsageAccount? { model.removal }
    private var hideOnly: Bool { hiding || removingAccount?.removable != true || removingAccount?.origin == "this_mac" }
    private var usageRestoreCount: Int { model.hiddenAccounts.count + model.removed.count }

    private var hiddenCount: Int {
        model.hiddenCredits.count + model.creditSnapshot.archived.count
    }

    var body: some View {
        SettingsForm(clearSelection: clearSelection) {
            Section {
                HStack(spacing: 16) {
                    SettingsControl(title: "Primary", controlWidth: 194) {
                        Picker("Primary account", selection: Binding(get: { model.primary?.id ?? "" }, set: model.makePrimary)) {
                            if model.visibleAccounts.isEmpty { Text("No accounts").tag("") }
                            ForEach(model.visibleAccounts, id: \.id) { Text(verbatim: $0.label + " (" + $0.providerName + ")").tag($0.id) }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }
                    SettingsControl(title: "Secondary", controlWidth: 194) {
                        Picker("Secondary account", selection: Binding(get: { model.secondary?.id ?? "none" }, set: model.setSecondary)) {
                            Text("None").tag("none")
                            ForEach(model.visibleAccounts.filter { $0.id != model.primary?.id }, id: \.id) {
                                Text(verbatim: $0.label + " (" + $0.providerName + ")").tag($0.id)
                            }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }
                }
            } header: { Text("Menu bar shows") }
            Section("Usage accounts") {
                SettingsList {
                    if model.visibleAccounts.isEmpty && usageRestoreCount == 0 {
                        SettingsListRow {
                            HStack {
                                Text("No accounts").foregroundStyle(.secondary)
                                Spacer()
                                Button("Add Account…") { model.accountSheet = .add(.claude) }
                            }
                        }
                    }
                    ForEach(model.visibleAccounts, id: \.id) { account in
                        SettingsSelectableRow(isSelected: selectedAccount == account.id, select: {
                            selectedAccount = selectedAccount == account.id ? nil : account.id
                            selectedCredit = nil
                        }) {
                            SettingsListRow(separator: account.id != model.visibleAccounts.first?.id) {
                                usageRow(account)
                            }
                        }
                        .draggable(account.id)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first else { return false }
                            return move(id, to: account.id)
                        }
                    }
                    if usageRestoreCount > 0 {
                        SettingsListDisclosure(title: "Removed and hidden (\(usageRestoreCount))",
                                               isExpanded: $hiddenUsageExpanded,
                                               separator: !model.visibleAccounts.isEmpty) {
                            ForEach(model.hiddenAccounts, id: \.id) { account in
                                restoreRow(account.label, provider: account.providerName) {
                                    model.setHidden(false, accountID: account.id)
                                }
                            }
                            ForEach(model.removed, id: \.archive) { removed in
                                restoreRow(removed.label, provider: removed.provider.rawValue.capitalized,
                                           removedAt: removed.removedAt.flatMap(parseISO)) {
                                    save(.restoreAccount(removed.archive))
                                }
                            }
                        }
                    }
                } buttons: {
                    HStack {
                        SettingsListButtons(add: {
                            Menu("Add", systemImage: "plus") {
                                Button("Claude…") { model.accountSheet = .add(.claude) }
                                Button("Codex…") { model.accountSheet = .add(.codex) }
                                Button("Gemini…") { model.accountSheet = .add(.gemini) }
                                if model.hosts.isEmpty {
                                    Divider()
                                    Button("Other Macs…") { model.accountSheet = .hosts }
                                }
                            }
                        }, canRemove: model.visibleAccounts.contains { $0.id == selectedAccount }, remove: {
                            hiding = false
                            model.removal = model.visibleAccounts.first { $0.id == selectedAccount }
                        })
                        if !model.hosts.isEmpty {
                            Text(model.hosts.count == 1 ? String(localized: "Also updates 1 Mac")
                                 : String(localized: "Also updates \(model.hosts.count) Macs"))
                                .foregroundStyle(.secondary).fixedSize()
                            Button("Change…") { model.accountSheet = .hosts }
                        }
                    }
                }
            }
            Section("API credit accounts") {
                SettingsList {
                    if model.credits.isEmpty && hiddenCount == 0 {
                        SettingsListRow { Text("No accounts").foregroundStyle(.secondary) }
                    }
                    ForEach(model.credits) { provider in
                        SettingsSelectableRow(isSelected: selectedCredit == provider.id, select: {
                            selectedCredit = selectedCredit == provider.id ? nil : provider.id
                            selectedAccount = nil
                        }) {
                            SettingsListRow(separator: provider.id != model.credits.first?.id) {
                                creditRow(provider)
                            }
                        }
                    }
                    if hiddenCount > 0 {
                        SettingsListDisclosure(title: "Hidden and archived (\(hiddenCount))", isExpanded: $hiddenExpanded,
                                               separator: !model.credits.isEmpty) {
                            hiddenRows
                        }
                    }
                } buttons: {
                    SettingsListButtons(add: {
                        Button("Add", systemImage: "plus") { model.accountSheet = .credit }
                    }, canRemove: model.credits.contains { $0.id == selectedCredit }, remove: {
                        model.removingCredit = model.credits.first { $0.id == selectedCredit }
                    })
                }
            }
            Section {
                HStack {
                    Text(verbatim: model.machineLogin?.email ?? String(localized: "Not signed in"))
                        .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if model.machineLogin == nil { Button("Sign In…", action: model.signIn) }
                    else {
                        Button("Switch Account…", action: model.signIn)
                        Button("Sign Out…", role: .destructive, action: model.signOut)
                    }
                }
            } header: { Text("This Mac's Claude Code login") }
            if let error = model.setupError {
                Section {
                    SettingsError(message: error)
                    Button("Try Again") { Task { await model.loadAccountDetails() } }
                }
            }
        }
        .disabled(saving)
        .task { await model.loadAccountDetails() }
        .onAppear {
            hiddenExpanded = model.qaShowHiddenAccounts
            hiddenUsageExpanded = model.qaShowHiddenAccounts
            selectedAccount = model.qaSelectedAccountID
        }
        .onChange(of: model.visibleAccounts.map(\.id)) { _, ids in
            if let selectedAccount, !ids.contains(selectedAccount) { self.selectedAccount = nil }
        }
        .onChange(of: model.credits.map(\.id)) { _, ids in
            if let selectedCredit, !ids.contains(selectedCredit) { self.selectedCredit = nil }
        }
        .sheet(item: Binding(get: { model.accountSheet }, set: { model.accountSheet = $0 })) { kind in
            switch kind {
            case .hosts: OtherMacsSheet(model: model)
            case .credit: AccountManagementSheet(kind: .credit, model: model)
            default: SignInSheet(kind: kind, model: model)
            }
        }
        .sheet(item: $editingKey) { provider in AdminKeySheet(provider: provider, model: model) }
        .alert("Could not save this change. Please try again.",
               isPresented: Binding(get: { serverError != nil }, set: { if !$0 { serverError = nil } }),
               presenting: serverError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in Text(verbatim: error) }
        .alert(removalTitle, isPresented: Binding(get: { removingAccount != nil }, set: { if !$0 { model.removal = nil } }),
               presenting: removingAccount) { account in
            Button("Cancel", role: .cancel) {}
            if hideOnly {
                Button("Hide") { model.setHidden(true, accountID: account.id) }
            } else {
                Button("Hide Only") { model.setHidden(true, accountID: account.id) }
                Button("Remove", role: .destructive) { save(.removeAccount(account.id)) }
            }
        } message: { account in Text(verbatim: accountRemovalMessage(account)) }
        .alert(model.removingCredit?.removable == true ? String(localized: "Archive API Credit Account?") : String(localized: "Hide API Credit Account?"),
               isPresented: Binding(get: { model.removingCredit != nil }, set: { if !$0 { model.removingCredit = nil } })) {
            Button("Cancel", role: .cancel) { model.removingCredit = nil }
            Button(model.removingCredit?.removable == true ? String(localized: "Archive") : String(localized: "Hide"), role: .destructive) {
                if let provider = model.removingCredit {
                    if provider.removable == true { save(.archiveCredit(provider.id)) }
                    else { model.setHidden(true, creditID: provider.id) }
                }
                model.removingCredit = nil
            }
        } message: {
            if let provider = model.removingCredit {
                Text(provider.removable == true
                     ? String(localized: "\(provider.label) will be archived, also on other Macs that share this list. You can restore it from Hidden and Archived.")
                     : String(localized: "\(provider.label) is managed by envoy and will only be hidden on this Mac. You can restore it from Hidden and Archived."))
            }
        }
        .alert("Remove Admin API Key?", isPresented: Binding(get: { removingKey != nil }, set: { if !$0 { removingKey = nil } })) {
            Button("Cancel", role: .cancel) { removingKey = nil }
            Button("Remove", role: .destructive) {
                if let provider = removingKey {
                    do { try model.removeAdminKey(for: provider) } catch { serverError = error.localizedDescription }
                }
                removingKey = nil
            }
        } message: {
            Text("Automatic balance updates stop on this Mac. The key moves to the local removed folder; you can set it again with Set Admin Key.")
        }
    }

    private func clearSelection() {
        selectedAccount = nil
        selectedCredit = nil
    }

    private func restoreRow(_ label: String, provider: String, removedAt: Date? = nil, action: @escaping () -> Void) -> some View {
        SettingsListRow(separator: true) {
            HStack {
                Text(verbatim: label)
                Text(verbatim: provider).foregroundStyle(.secondary)
                Spacer()
                if let removedAt {
                    Text(removedAt, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(.secondary)
                }
                Button("Restore", action: action).buttonStyle(.borderless)
            }
        }
    }

    @discardableResult
    private func move(_ source: String, to target: String?) -> Bool {
        guard !saving, let target, let ids = model.accountOrder.moving(source, to: target) else { return false }
        save(.order(ids))
        return true
    }

    private func usageRow(_ account: UsageAccount) -> some View {
        let up = model.accountOrder.neighbor(of: account.id, offset: -1)
        let down = model.accountOrder.neighbor(of: account.id, offset: 1)
        return HStack(spacing: 8) {
            Text(verbatim: account.label).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).help(account.label)
            Text(verbatim: account.providerName).settingsSecondaryColumn().frame(width: 65, alignment: .leading)
            Group {
                if SettingsAttention(account.state) != nil {
                    Button("Sign In…") { model.signInAgain(account) }
                        .buttonStyle(.plain).settingsRowForeground(.accentColor)
                        .accessibilityLabel(Text("Sign in to \(account.providerName), \(account.label)"))
                } else { Color.clear.allowsHitTesting(false) }
            }.frame(width: 104, alignment: .trailing)
            if model.accounts.contains(where: { $0.useMode != nil }) ||
                model.setup?.providers.values.contains(where: { $0.store == .envoy }) == true {
                Group {
                    if let mode = account.useMode {
                        UseModePicker(mode: mode, secondary: true) { save(.use(account.id, $0)) }
                    } else { Color.clear.allowsHitTesting(false) }
                }.frame(width: 156, alignment: .trailing)
            }
            SettingsActions {
                Button("Short Name…") { model.shortNameAccountID = account.id }
                Button("Open Usage Page") { if !model.isQA { NSWorkspace.shared.open(usageURL(account)) } }
                Button("Sign In Again…") { model.signInAgain(account) }
                Divider()
                Button("Move Up") { move(account.id, to: up) }.disabled(up == nil)
                Button("Move Down") { move(account.id, to: down) }.disabled(down == nil)
                Divider()
                Button("Hide") { hiding = true; model.removal = account }
                if account.removable && account.origin != "this_mac" {
                    Button("Remove…", role: .destructive) { hiding = false; model.removal = account }
                }
            }
        }.font(.body)
        .popover(isPresented: Binding(get: { model.shortNameAccountID == account.id }, set: { if !$0 { model.shortNameAccountID = nil } })) {
            AccountShortNamePopover(account: account, model: model)
        }
    }

    private func creditRow(_ provider: CreditProvider) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: provider.label).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).help(provider.label)
            Text(provider.providerType == "openai" ? "OpenAI" : "Anthropic").settingsSecondaryColumn()
                .frame(width: 76, alignment: .leading)
            Text(verbatim: provider.hasBalance ? CreditSettingsFormatting.balance(provider.remaining, estimated: provider.estimated == true || provider.spendSource == .ledgerPartial) : String(localized: "Error"))
                .monospacedDigit().settingsRowForeground(provider.hasBalance ? .primary : .red)
                .frame(width: 84, alignment: .trailing)
            Text(verbatim: CreditSettingsFormatting.expiry(provider) ?? "—")
                .settingsSecondaryColumn().lineLimit(1).frame(width: 124, alignment: .trailing)
            Text(model.hasAdminKey(for: provider) ? String(localized: "Auto") : "")
                .lineLimit(1).frame(width: 68)
            SettingsActions {
                Button("Update Balance…") { model.updateBalance(provider) }
                Button("Set Admin Key…") { editingKey = provider }.disabled(provider.ledgerAccount == nil)
                if model.hasAdminKey(for: provider) {
                    Button("Remove Admin Key…", role: .destructive) { removingKey = provider }
                }
                Button("Open Billing Console") {
                    if !model.isQA, let url = provider.consoleURL { NSWorkspace.shared.open(url) }
                }.disabled(provider.consoleURL == nil)
                Button(provider.removable == true ? String(localized: "Archive…") : String(localized: "Hide…"), role: .destructive) {
                    model.removingCredit = provider
                }
            }
        }
    }

    private struct HiddenRow: Identifiable {
        let id: String
        let label: String
        let restore: () -> Void
    }

    private var hiddenRows: some View {
        let rows = model.hiddenCredits.map { provider in
            HiddenRow(id: "credit:" + provider.id, label: provider.label) { model.setHidden(false, creditID: provider.id) }
        } + model.creditSnapshot.archived.map { provider in
            HiddenRow(id: "archived:" + provider.id, label: provider.label) {
                model.setHidden(false, creditID: provider.id)
                save(.restoreCredit(provider.id))
            }
        }
        return ForEach(rows) { row in
            SettingsListRow(separator: true) {
                HStack {
                    Text(verbatim: row.label)
                    Spacer()
                    Button("Restore", action: row.restore)
                }
            }
        }
    }

    private var removalTitle: String {
        guard let label = removingAccount?.label else { return "" }
        return hideOnly ? String(localized: "Hide “\(label)”?") : String(localized: "Remove “\(label)”?")
    }

    private func accountRemovalMessage(_ account: UsageAccount) -> String {
        var lines = [account.providerName]
        if hideOnly {
            lines.append(account.origin == "this_mac" && account.provider == .claude
                ? String(localized: "Claude Code stays signed in. This account is hidden only on this Mac.")
                : String(localized: "This account is hidden only on this Mac."))
        } else {
            lines.append(account.provider == .claude
                ? String(localized: "Usage tracking stops. Your sign-in is saved for restore.")
                : String(localized: "Usage tracking stops. Your sign-in folder stays on this Mac."))
            if account.origin == "envoy" { lines.append(String(localized: "Envoy stops using it too.")) }
            if model.hosts.count == 1 { lines.append(String(localized: "This also applies on 1 other Mac.")) }
            if model.hosts.count > 1 { lines.append(String(localized: "This also applies on \(model.hosts.count) other Macs.")) }
        }
        lines.append(String(localized: "You can restore it from Removed and hidden."))
        return lines.joined(separator: "\n")
    }

    private func usageURL(_ account: UsageAccount) -> URL {
        switch account.provider {
        case .claude: AppURLs.claudeSettings
        case .codex: AppURLs.codexSettings
        case .gemini: AppURLs.geminiSettings
        }
    }

    private func save(_ request: ManagementRequest) {
        saving = true; serverError = nil
        Task { serverError = await model.save(request); saving = false }
    }
}

@MainActor
struct AdminKeySheet: View {
    let provider: CreditProvider
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Admin API Key")
            Form {
                Section {
                    SecureField("Admin API key", text: $key)
                } footer: {
                    Text("Lets the app read the balance by itself. Not available for Team plans.")
                }
            }.formStyle(.columns)
            if let error { SettingsError(message: error) }
            HStack {
                Spacer()
                Button("Cancel") { key = ""; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Key") {
                    do { try model.setAdminKey(key, for: provider); key = ""; dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(key.isEmpty)
            }
        }.padding(20).frame(width: 500)
    }
}
