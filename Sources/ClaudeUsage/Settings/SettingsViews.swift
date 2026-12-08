import Cocoa
import ServiceManagement
import SwiftUI
import UsageKit
import os

@MainActor
struct SettingsContent: View {
    let tab: SettingsTab
    let model: AppModel
    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings(model: model)
            case .menuBar: MenuBarSettings(model: model)
            case .layout: LayoutSettings(model: model)
            case .accounts: AccountsSettings(model: model)
            case .about: AboutSettings()
            }
        }
        .monospacedDigit()
        .coordinateSpace(name: "settingsForm")
    }
}

@MainActor
private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage("widgetAccounts") private var widgetAccounts = "primary"
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    private let logger = Logger(subsystem: "com.heng.claude-usage-widget", category: "LoginItems")

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: {
                    loginStatus == .enabled || loginStatus == .requiresApproval
                }, set: setLaunchAtLogin))
                .disabled(model.isQA)
                if loginStatus == .requiresApproval && !model.isQA {
                    Text("Allow Claude Usage in Login Items to launch it at login.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }.measureSettingsSection()
            Section {
                Toggle("Show Claw'd on the desktop", isOn: Binding(get: { model.widgetVisible }, set: model.setWidgetVisible))
                Picker("Show", selection: $widgetAccounts) {
                    Text("Primary account").tag("primary")
                    Text("Primary and secondary").tag("primarySecondary")
                }.pickerStyle(.menu)
            } header: {
                Text("Desktop widget").measureSettingsSection()
            } footer: {
                Text("Tip: click Claw'd's legs to tuck the widget into the menu bar.").measureSettingsSection()
            }.measureSettingsSection()
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !model.isQA else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            logger.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
            loginError = String(localized: "Couldn't change the login item: \(error.localizedDescription)")
        }
        loginStatus = SMAppService.mainApp.status
    }
}

@MainActor
private struct MenuBarSettings: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("barAccounts") private var accounts = "primary"
    @AppStorage("barMetric") private var metric = "max"
    @AppStorage("barNumbers") private var numbers = true
    @AppStorage("menuBarAlways") private var always = true

    private var appearance: NSAppearance { NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance }
    private var shownAccounts: [UsageAccount] {
        if accounts == "all" { return model.visibleAccounts }
        return [model.primary, accounts == "primarySecondary" ? model.secondary : nil].compactMap { $0 }
    }
    private var title: StatusTitle {
        StatusTitle(accounts: shownAccounts, shortNames: model.shortNames,
                    metric: BarMetric(rawValue: metric) ?? .max, numbers: numbers)
    }

    var body: some View {
        Form {
            Section {
                Image(nsImage: StatusRenderer.previewImage(title, appearance: appearance))
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .accessibilityLabel(Text("Menu bar preview"))
                    .accessibilityValue(Text(verbatim: title.accessibilityLabel))
            }.measureSettingsSection()
            Section {
                Picker("Show", selection: $accounts) {
                    Text("Primary account").tag("primary")
                    Text("Primary and secondary").tag("primarySecondary")
                    Text("All accounts").tag("all")
                }.pickerStyle(.menu)
                Picker("Value", selection: $metric) {
                    Text("Most used").tag("max")
                    Text("Session").tag("five")
                    Text("Weekly").tag("seven")
                    Text("Session and weekly").tag("both")
                }.pickerStyle(.menu)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show percentage", isOn: $numbers)
                    Text("Off shows Claw'd alone.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Keep icon in the menu bar", isOn: $always)
            } footer: {
                Text("When off, the icon appears only while the widget is tucked away.").measureSettingsSection()
            }.measureSettingsSection()
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct LayoutSettings: View {
    let model: AppModel
    @AppStorage("creditsDisplay") private var creditsDisplay = CreditsDisplay.providers.rawValue
    @AppStorage("creditsWarnDays") private var creditsWarnDays = 7

    private var slots: [UsageMetric] { model.barSlots }
    private var available: [UsageMetric] { UsageMetric.available(in: model.visibleAccounts).filter { !slots.contains($0) } }

    var body: some View {
        Form {
            Section {
                ForEach(Array(slots.enumerated()), id: \.element) { index, metric in
                    metricRow(metric) {
                        Button { model.moveBar(from: index, to: index - 1) } label: {
                            Image(systemName: "chevron.up")
                        }.disabled(index == 0)
                            .accessibilityLabel(Text(String(localized: "Move \(metric.title) up")))
                        Button { model.moveBar(from: index, to: index + 1) } label: {
                            Image(systemName: "chevron.down")
                        }.disabled(index == slots.count - 1)
                            .accessibilityLabel(Text(String(localized: "Move \(metric.title) down")))
                        Button { model.removeBar(at: index) } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }.disabled(slots.count == 1)
                            .accessibilityLabel(Text(String(localized: "Remove \(metric.title)")))
                    }
                }
            } header: {
                Text(String(localized: "Bars · \(slots.count) of 3")).measureSettingsSection()
            } footer: {
                Text(String(localized: "Bars show on each account in the menu and on the desktop widget."))
                    .measureSettingsSection()
            }.measureSettingsSection()
            Section {
                ForEach(available, id: \.self) { metric in
                    metricRow(metric) {
                        Button { model.addBar(metric) } label: {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(slots.count == 3 ? Color.secondary : Color.green)
                        }.disabled(slots.count == 3)
                            .accessibilityLabel(Text(String(localized: "Add \(metric.title)")))
                    }
                }
            } header: {
                Text(String(localized: "Add a bar")).measureSettingsSection()
            } footer: {
                Text(slots.count == 3 ? String(localized: "Limit reached (3).") :
                     String(localized: "Per-model limits such as Fable come only from the account signed in to Claude Code on this Mac. Other accounts show –."))
                    .measureSettingsSection()
            }.measureSettingsSection()
            Section {
                Picker(String(localized: "API credits"), selection: Binding(get: {
                    CreditsDisplay(rawValue: creditsDisplay) ?? .providers
                }, set: { creditsDisplay = $0.rawValue })) {
                    Text(String(localized: "Each provider")).tag(CreditsDisplay.providers)
                    Text(String(localized: "Total only")).tag(CreditsDisplay.total)
                    Text(String(localized: "Off")).tag(CreditsDisplay.off)
                }.pickerStyle(.menu)
                Picker(String(localized: "Warn before expiry"), selection: Binding(get: {
                    [3, 7, 14].contains(creditsWarnDays) ? creditsWarnDays : 7
                }, set: { creditsWarnDays = $0 })) {
                    Text(String(localized: "3 days")).tag(3)
                    Text(String(localized: "7 days")).tag(7)
                    Text(String(localized: "14 days")).tag(14)
                }.pickerStyle(.menu).disabled(creditsDisplay == CreditsDisplay.off.rawValue)
            } header: {
                Text(String(localized: "API credits")).measureSettingsSection()
            }.measureSettingsSection()
        }
        .formStyle(.grouped)
    }

    private func metricRow<Controls: View>(_ metric: UsageMetric, @ViewBuilder controls: () -> Controls) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Color(nsColor: metric.barColor)).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(verbatim: metric.title)
            Spacer()
            controls()
        }
        .font(.body)
        .controlSize(.regular)
        .frame(height: 24)
        .buttonStyle(.borderless)
    }
}

@MainActor
private struct AccountsSettings: View {
    let model: AppModel
    @AppStorage("primaryAccount") private var primary = ""
    @AppStorage("secondaryAccount") private var secondary = "none"
    @State private var saving = false
    @State private var serverError: String?

    private func identity(_ account: UsageAccount) -> String {
        [model.shortNames[account.id], account.label, account.providerName, account.email]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Form {
            Section {
                Picker("Primary account", selection: Binding(get: {
                    model.visibleAccounts.contains { $0.id == primary } ? primary : model.primary?.id ?? ""
                }, set: model.makePrimary)) {
                    if model.visibleAccounts.isEmpty { Text("No accounts").tag("") }
                    ForEach(model.visibleAccounts, id: \.id) { Text(verbatim: identity($0)).tag($0.id) }
                }.pickerStyle(.menu).disabled(model.visibleAccounts.isEmpty)
                Picker("Secondary account", selection: Binding(get: {
                    model.visibleAccounts.contains { $0.id == secondary && $0.id != model.primary?.id } ? secondary : "none"
                }, set: model.setSecondary)) {
                    Text("None").tag("none")
                    ForEach(model.visibleAccounts.filter { $0.id != model.primary?.id }, id: \.id) {
                        Text(verbatim: identity($0)).tag($0.id)
                    }
                }.pickerStyle(.menu).disabled(model.visibleAccounts.isEmpty)
            }.measureSettingsSection()
            Section {
                ForEach(Provider.allCases, id: \.self) { provider in
                    let accounts = model.visibleAccounts.filter { $0.provider == provider }
                    if let first = accounts.first {
                        Text(verbatim: first.providerName).font(.subheadline).foregroundStyle(.secondary)
                        ForEach(accounts, id: \.id) { account in
                            AccountSettingsRow(account: account, model: model) { confirmRemoval(account) }
                        }
                    }
                }
                if !model.credits.isEmpty {
                    Text("API credits").font(.subheadline).foregroundStyle(.secondary)
                    ForEach(model.credits) { provider in
                        CreditSettingsRow(provider: provider, model: model) { confirmArchive(provider) }
                    }
                }
                let hiddenCount = model.hiddenAccounts.count + model.hiddenCredits.count
                if hiddenCount > 0 {
                    DisclosureGroup(String(localized: "Hidden (\(hiddenCount))")) {
                        ForEach(model.hiddenAccounts, id: \.id) { account in
                            AccountSettingsRow(account: account, model: model, hidden: true) { confirmRemoval(account) }
                        }
                        ForEach(model.hiddenCredits) { provider in
                            CreditSettingsRow(provider: provider, model: model, hidden: true) { confirmArchive(provider) }
                        }
                    }
                }
                if !model.creditSnapshot.archived.isEmpty {
                    DisclosureGroup(String(localized: "Archived (\(model.creditSnapshot.archived.count))")) {
                        ForEach(model.creditSnapshot.archived) { provider in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: provider.label)
                                    Text("Shared by all Macs").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") { save(.restoreCredit(provider.id)) }
                                    .accessibilityLabel(Text("Restore \(provider.label)"))
                            }
                        }
                    }
                }
                if let serverError {
                    Text(verbatim: serverError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                HStack {
                    Menu {
                        Button("Claude Subscription…") { model.accountSheet = .claude }
                        Button("Codex…") { model.accountSheet = .codex }
                        Button("Gemini…") { model.accountSheet = .gemini }
                        Button("API Credit…") { model.accountSheet = .credit }
                    } label: { Label("Add Account", systemImage: "plus") }
                        .menuStyle(.button).buttonStyle(.bordered).fixedSize()
                        .accessibilityLabel(Text("Add Account"))
                    if saving { ProgressView().controlSize(.small).accessibilityLabel(Text("Saving…")) }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } header: { Text("Accounts").measureSettingsSection() }
                .disabled(saving).measureSettingsSection()
            Section {
                Text(verbatim: model.machineLogin?.email ?? String(localized: "Not signed in"))
                    .foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    if model.machineLogin == nil {
                        Button("Sign In…", action: model.signIn)
                    } else {
                        Button("Switch Account…", action: model.signIn)
                        Button("Sign Out…", role: .destructive, action: model.signOut)
                    }
                }
            } header: { Text("This Mac's Claude Code login").measureSettingsSection() }.measureSettingsSection()
            Section {
                Link("Open Claude usage page", destination: AppURLs.claudeSettings)
                if model.accounts.contains(where: \.isCodex) {
                    Link("Open Codex usage page", destination: AppURLs.codexSettings)
                }
            }.measureSettingsSection()
        }
        .formStyle(.grouped)
        .sheet(item: Binding(get: { model.accountSheet }, set: { model.accountSheet = $0 })) { kind in
            AccountManagementSheet(kind: kind, model: model)
        }
    }

    private func confirmRemoval(_ account: UsageAccount) {
        guard account.removable else { return }
        let message = account.provider == .claude
            ? String(localized: "Claude Usage stops showing this account on this Mac. Its token file is moved to the removed folder, not deleted.")
            : String(localized: "Claude Usage stops showing this account on this Mac. The folder is not changed.")
        confirm(title: String(localized: "Remove \(account.label)?"),
                message: message,
                action: String(localized: "Remove"), request: .removeAccount(account.id))
    }

    private func confirmArchive(_ provider: CreditProvider) {
        guard provider.removable == true else { return }
        confirm(title: String(localized: "Archive \(provider.label)?"),
                message: String(localized: "This provider is hidden on all three Macs. You can restore it from Archived."),
                action: String(localized: "Archive"), request: .archiveCredit(provider.id))
    }

    private func confirm(title: String, message: String, action: String, request: UsageClient.ManagementRequest) {
        guard let window = NSApp.keyWindow else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        alert.window.defaultButtonCell = alert.buttons[1].cell as? NSButtonCell
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { save(request) }
        }
    }

    private func save(_ request: UsageClient.ManagementRequest) {
        saving = true
        serverError = nil
        Task {
            serverError = await model.save(request)
            saving = false
        }
    }
}

@MainActor
private struct AccountRowActions: View {
    let label: String
    let hidden: Bool
    let removable: Bool
    var credit = false
    let show: () -> Void
    let hide: () -> Void
    let remove: () -> Void
    var editShortName: (() -> Void)?
    var copyRenewal: (() -> Void)?

    var body: some View {
        Menu {
            Button(hidden ? String(localized: "Show in Menu") : String(localized: "Hide from Menu"),
                   action: hidden ? show : hide)
            if let editShortName { Button("Short Name…", action: editShortName) }
            if let copyRenewal { Button("Copy renewal command", action: copyRenewal) }
            if removable {
                Button(credit ? String(localized: "Archive…") : String(localized: "Remove…"),
                       role: .destructive, action: remove)
            }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text("More actions for \(label)"))
    }
}

@MainActor
private struct CreditSettingsRow: View {
    let provider: CreditProvider
    let model: AppModel
    var hidden = false
    let remove: () -> Void

    private var presentation: CreditCardPresentation { CreditCardPresentation(provider, now: Date()) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: provider.type == "openai" ? "sparkles" : "creditcard")
                .font(.title2).foregroundStyle(.secondary).frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: provider.label).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: presentation.balanceSummary).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(presentation.balanceSummary)
                Text("Shared by all Macs").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Circle().fill(provider.hasBalance ? Color.green : Color.orange)
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(provider.hasBalance ? String(localized: "Up to date") : String(localized: "Error")).font(.caption)
            AccountRowActions(label: provider.label, hidden: hidden, removable: provider.removable == true, credit: true,
                              show: { model.setHidden(false, creditID: provider.id) },
                              hide: { model.setHidden(true, creditID: provider.id) }, remove: remove)
        }.accessibilityElement(children: .contain)
    }
}

@MainActor
private struct AccountSettingsRow: View {
    let account: UsageAccount
    let model: AppModel
    var hidden = false
    let remove: () -> Void
    private var origin: String {
        switch account.origin {
        case "app": String(localized: "Added in Claude Usage")
        case "this_mac": String(localized: "This Mac's login")
        default: String(localized: "From envoy")
        }
    }
    private var detail: String {
        if let email = account.email, !email.isEmpty { return email }
        if account.provider == .gemini, let date = account.expiresAt { return String(localized: "Plan ends \(date)") }
        return account.plan ?? account.providerName
    }
    private var status: String {
        switch account.state {
        case .ok: String(localized: "Up to date")
        case .stale: String(localized: "Stale")
        case .tokenRejected: MenuFormatting.rejectedAccountText(account.provider)
        case .error: String(localized: "Error")
        }
    }
    private var statusColor: Color {
        switch account.state {
        case .ok: .green
        case .stale, .error: .orange
        case .tokenRejected: .red
        }
    }
    private var renewal: String {
        if account.isCodex { return "bridge-accounts/login-all.sh codex" }
        // Quote labels with shell metacharacters so the copyable command is safe.
        let label = account.label
        let safe = !label.isEmpty && label.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }
        let argument = safe ? label : "'" + label.replacingOccurrences(of: "'", with: "'\\''") + "'"
        if account.provider == .gemini { return "bridge-accounts/gemini-accounts.sh login " + argument }
        return "scripts/add-account.sh " + argument
    }
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: accountAvatar(account, size: 32)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: account.label).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(detail)
                Text(verbatim: origin).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Circle().fill(statusColor).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(status).font(.caption)
            }
            AccountRowActions(label: account.label, hidden: hidden, removable: account.removable,
                              show: { model.setHidden(false, accountID: account.id) },
                              hide: { model.setHidden(true, accountID: account.id) }, remove: remove,
                              editShortName: { model.shortNameAccountID = account.id },
                              copyRenewal: account.state == .tokenRejected ? { copyRenewal() } : nil)
        }
        .accessibilityElement(children: .contain)
        .popover(isPresented: Binding(get: { model.shortNameAccountID == account.id }, set: { presented in
            if presented { model.shortNameAccountID = account.id }
            else if model.shortNameAccountID == account.id { model.shortNameAccountID = nil }
        }), arrowEdge: .trailing) {
            AccountShortNamePopover(account: account, model: model)
        }
    }

    private func copyRenewal() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(renewal, forType: .string)
    }
}

@MainActor
private struct AccountShortNamePopover: View {
    let account: UsageAccount
    let model: AppModel
    @FocusState private var fieldFocused: Bool

    private var automaticName: String { accountTags(model.accounts)[account.id] ?? "?" }
    private var duplicate: UsageAccount? {
        model.accounts.first { $0.id != account.id && model.shortNames[$0.id] == model.shortNames[account.id] }
    }
    private var suggestions: [String] {
        var values = [account.label, account.label.uppercased(), String(account.label.prefix(2)).uppercased()]
        if account.isBridgeAccount { values.append(account.provider.tagPrefix + account.label.uppercased()) }
        return values
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Short name for \(account.label)").font(.headline)
            HStack(spacing: 4) {
                TextField(text: Binding(get: {
                    model.customShortName(for: account.id)
                }, set: { model.setShortName($0, for: account.id) }), prompt: Text(verbatim: automaticName)) {
                    Text("Short name for \(account.label)")
                }
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                .frame(width: 100).focused($fieldFocused)
                .accessibilityLabel(Text("Short name for \(account.label)"))
                Menu {
                    Button("Automatic (\(automaticName))") { model.setShortName("", for: account.id) }
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                        Button { model.setShortName(suggestion, for: account.id) } label: {
                            Text(verbatim: suggestion)
                        }
                    }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(Text("Short name suggestions for \(account.label)"))
            }
            if let duplicate {
                Text("Same as \(duplicate.label)").font(.caption).foregroundStyle(Color(nsColor: .systemOrange))
            }
            HStack {
                Spacer()
                Button("Done") { model.shortNameAccountID = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 280)
        .onAppear { fieldFocused = true }
        .onExitCommand { model.shortNameAccountID = nil }
        .background {
            if model.isQA { QAWindowReader(onWindow: model.shortNameWindowAction).frame(width: 0, height: 0) }
        }
    }
}

@MainActor
private struct AboutSettings: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.0" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "300" }
    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                    Text("Claude Usage").font(.title2).fontWeight(.semibold)
                    Text("Version \(version) (\(build))").foregroundStyle(.secondary)
                    Text("Claude Usage reads your limits directly from Anthropic and OpenAI. It collects nothing and sends nothing anywhere else.")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Link("Source code", destination: AppURLs.sourceCode)
                }.frame(maxWidth: .infinity)
            }.measureSettingsSection()
        }.formStyle(.grouped)
    }
}
