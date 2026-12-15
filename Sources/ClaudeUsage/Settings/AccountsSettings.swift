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
    @State private var removingAccount: UsageAccount?
    @State private var removingKey: CreditProvider?
    @State private var editingKey: CreditProvider?

    private var hiddenCount: Int {
        model.hiddenCredits.count + model.creditSnapshot.archived.count
    }

    var body: some View {
        SettingsForm(clearSelection: clearSelection) {
            Section {
                VStack(spacing: 4) {
                    SettingsControl(title: "Primary account") {
                        Picker("Primary account", selection: Binding(get: { model.primary?.id ?? "" }, set: model.makePrimary)) {
                            if model.visibleAccounts.isEmpty { Text("No accounts").tag("") }
                            ForEach(model.visibleAccounts, id: \.id) { Text(verbatim: $0.label + " · " + $0.providerName).tag($0.id) }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }
                    SettingsControl(title: "Secondary account") {
                        Picker("Secondary account", selection: Binding(get: { model.secondary?.id ?? "none" }, set: model.setSecondary)) {
                            Text("None").tag("none")
                            ForEach(model.visibleAccounts.filter { $0.id != model.primary?.id }, id: \.id) {
                                Text(verbatim: $0.label + " · " + $0.providerName).tag($0.id)
                            }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }
                }
            } header: { Text("Menu bar shows") }
            Section("Usage accounts") {
                SettingsList {
                    ForEach(model.visibleAccounts, id: \.id) { account in
                        SettingsSelectableRow(isSelected: selectedAccount == account.id, select: {
                            selectedAccount = selectedAccount == account.id ? nil : account.id
                            selectedCredit = nil
                        }) {
                            SettingsListRow(separator: account.id != model.visibleAccounts.first?.id) {
                                usageRow(account)
                            }
                        }
                    }
                    if !model.hiddenAccounts.isEmpty {
                        SettingsListDisclosure(title: "Hidden accounts (\(model.hiddenAccounts.count))",
                                               isExpanded: $hiddenUsageExpanded,
                                               separator: !model.visibleAccounts.isEmpty) {
                            ForEach(model.hiddenAccounts, id: \.id) { account in
                                SettingsListRow(separator: true) {
                                    HStack {
                                        Text(verbatim: account.label)
                                        Spacer()
                                        Button("Restore") { model.setHidden(false, accountID: account.id) }
                                    }
                                }
                            }
                        }
                    }
                } buttons: {
                    SettingsListButtons(add: {
                        Menu("Add", systemImage: "plus") {
                            Button("Claude…") { model.accountSheet = .claude }
                            Button("Codex…") { model.accountSheet = .codex }
                            Button("Gemini…") { model.accountSheet = .gemini }
                        }
                    }, canRemove: model.visibleAccounts.contains { $0.id == selectedAccount }, remove: {
                        removingAccount = model.visibleAccounts.first { $0.id == selectedAccount }
                    })
                }
            }
            Section("API credit accounts") {
                SettingsList {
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
            if let serverError { Section { SettingsError(message: serverError) } }
        }
        .disabled(saving)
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
            AccountManagementSheet(kind: kind, model: model)
        }
        .sheet(item: $editingKey) { provider in AdminKeySheet(provider: provider, model: model) }
        .alert(removingAccount?.removable == true ? String(localized: "Remove Account?") : String(localized: "Hide Account?"),
               isPresented: Binding(get: { removingAccount != nil }, set: { if !$0 { removingAccount = nil } })) {
            Button("Cancel", role: .cancel) { removingAccount = nil }
            Button(removingAccount?.removable == true ? String(localized: "Remove") : String(localized: "Hide"), role: .destructive) {
                if let account = removingAccount {
                    if account.removable { save(.removeAccount(account.id)) }
                    else { model.setHidden(true, accountID: account.id) }
                }
                removingAccount = nil
            }
        } message: { Text(verbatim: accountRemovalMessage) }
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
                     ? String(localized: "\(provider.label) will be archived on all Macs. You can restore it from Hidden and Archived.")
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

    private func usageRow(_ account: UsageAccount) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: account.label).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: account.providerName).settingsSecondaryColumn().frame(width: 70, alignment: .leading)
            if let attention = SettingsAttention(account.state) {
                Text(verbatim: attention.title).settingsRowForeground(attention == .error ? .red : .secondary)
                    .lineLimit(1)
            }
            SettingsActions {
                Button("Short Name…") { model.shortNameAccountID = account.id }
                Button("Open Usage Page") { if !model.isQA { NSWorkspace.shared.open(usageURL(account)) } }
                Button(account.removable ? String(localized: "Remove…") : String(localized: "Hide…"), role: .destructive) {
                    removingAccount = account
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
                .frame(width: 67, alignment: .leading)
            Text(verbatim: provider.hasBalance ? CreditSettingsFormatting.balance(provider.remaining, estimated: provider.estimated == true || provider.spendSource == .ledgerPartial) : String(localized: "Error"))
                .monospacedDigit().settingsRowForeground(provider.hasBalance ? .primary : .red)
                .frame(width: 84, alignment: .trailing)
            Text(verbatim: CreditSettingsFormatting.expiry(provider) ?? "—")
                .settingsSecondaryColumn().lineLimit(1).frame(width: 118, alignment: .trailing)
            Text(model.hasAdminKey(for: provider) ? String(localized: "Auto") : "")
                .lineLimit(1).frame(width: 44)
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

    private var accountRemovalMessage: String {
        guard let account = removingAccount else { return "" }
        if !account.removable {
            return account.origin == "this_mac"
                ? String(localized: "\(account.label) will only be hidden on this Mac; the Claude Code login stays signed in. You can restore it from Hidden accounts.")
                : String(localized: "\(account.label) is managed by envoy and will only be hidden on this Mac. You can restore it from Hidden accounts.")
        }
        return account.provider == .claude
            ? String(localized: "\(account.label) will be removed on this Mac and its token moved to removed/. Add it again to restore it.")
            : String(localized: "\(account.label) will be removed on this Mac; its sign-in folder stays. Add that folder again to restore it.")
    }

    private func usageURL(_ account: UsageAccount) -> URL {
        switch account.provider {
        case .claude: AppURLs.claudeSettings
        case .codex: AppURLs.codexSettings
        case .gemini: AppURLs.geminiSettings
        }
    }

    private func save(_ request: UsageClient.ManagementRequest) {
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
