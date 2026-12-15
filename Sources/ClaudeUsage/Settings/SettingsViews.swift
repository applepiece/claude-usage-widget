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
            case .claudeApps: ClaudeAppsSettings(model: model.claudeApps)
            case .about: AboutSettings()
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .measureSettingsPage()
        .frame(maxHeight: .infinity, alignment: .top)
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
        SettingsPage {
            SettingsGroup {
                Toggle("Launch at login", isOn: Binding(get: {
                    loginStatus == .enabled || loginStatus == .requiresApproval
                }, set: setLaunchAtLogin))
                .disabled(model.isQA)
                if loginStatus == .requiresApproval && !model.isQA {
                    Text("Allow Claude Usage in Login Items to launch it at login.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { SettingsError(message: loginError) }
            }
            SettingsGroup {
                Text("Desktop widget").font(.headline)
                Toggle("Show Claw'd on the desktop", isOn: Binding(get: { model.widgetVisible }, set: model.setWidgetVisible))
                HStack {
                    Text("Show")
                    Spacer()
                    Picker("Show", selection: $widgetAccounts) {
                        Text("Primary account").tag("primary")
                        Text("Primary and secondary").tag("primarySecondary")
                    }.labelsHidden().frame(width: 240)
                }
                Text("Tip: click Claw'd's legs to tuck the widget into the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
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
        SettingsPage {
            SettingsGroup {
                Image(nsImage: StatusRenderer.previewImage(title, appearance: appearance))
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .accessibilityLabel(Text("Menu bar preview"))
                    .accessibilityValue(Text(verbatim: title.accessibilityLabel))
            }
            SettingsGroup {
                HStack {
                    Text("Show")
                    Spacer()
                    Picker("Show", selection: $accounts) {
                        Text("Primary account").tag("primary")
                        Text("Primary and secondary").tag("primarySecondary")
                        Text("All accounts").tag("all")
                    }.labelsHidden().frame(width: 240)
                }
                HStack {
                    Text("Value")
                    Spacer()
                    Picker("Value", selection: $metric) {
                        Text("Most used").tag("max")
                        Text("Session").tag("five")
                        Text("Weekly").tag("seven")
                        Text("Session and weekly").tag("both")
                    }.labelsHidden().frame(width: 240)
                }
                Divider()
                HStack {
                    Toggle("Show percentage", isOn: $numbers)
                    Text("Off shows Claw'd alone.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Keep icon in the menu bar", isOn: $always)
                Text("When off, the icon appears only while the widget is tucked away.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.toggleStyle(.checkbox)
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
        SettingsPage {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    SettingsGroup {
                        Text(String(localized: "Bars · \(slots.count) of 3")).font(.headline)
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
                        HStack {
                            Text("Usage bars").font(.caption).foregroundStyle(.secondary)
                            SettingsHelp(text: String(localized: "Bars show on each account in the menu and on the desktop widget."))
                        }
                        LayoutPreview(account: model.primary, slots: slots)
                            .frame(width: 216, height: UsageBarLayout.widgetHeight(count: slots.count))
                            .frame(maxWidth: .infinity)
                            .allowsHitTesting(false)
                            .accessibilityLabel(Text("Desktop widget preview"))
                    }
                    SettingsGroup {
                        Text("API credits").font(.headline)
                        Picker("API credits", selection: Binding(get: {
                            CreditsDisplay(rawValue: creditsDisplay) ?? .providers
                        }, set: { creditsDisplay = $0.rawValue })) {
                            Text("Each provider").tag(CreditsDisplay.providers)
                            Text("Total only").tag(CreditsDisplay.total)
                            Text("Off").tag(CreditsDisplay.off)
                        }.labelsHidden()
                        Picker("Warn before expiry", selection: Binding(get: {
                            [3, 7, 14].contains(creditsWarnDays) ? creditsWarnDays : 7
                        }, set: { creditsWarnDays = $0 })) {
                            Text("3 days").tag(3)
                            Text("7 days").tag(7)
                            Text("14 days").tag(14)
                        }.disabled(creditsDisplay == CreditsDisplay.off.rawValue)
                    }
                }.frame(maxWidth: .infinity)
                SettingsGroup {
                    HStack {
                        Text("Add a bar").font(.headline)
                        Spacer()
                        SettingsHelp(text: String(localized: "Per-model limits such as Fable come only from the account signed in to Claude Code on this Mac. Other accounts show –."))
                    }
                    ForEach(available, id: \.self) { metric in
                        metricRow(metric) {
                            Button { model.addBar(metric) } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(slots.count == 3 ? Color.secondary : Color.green)
                            }.disabled(slots.count == 3)
                                .accessibilityLabel(Text(String(localized: "Add \(metric.title)")))
                        }
                    }
                    if slots.count == 3 {
                        Text("Limit reached (3).").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity)
            }
        }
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
private struct LayoutPreview: NSViewRepresentable {
    let account: UsageAccount?
    let slots: [UsageMetric]

    func makeNSView(context: Context) -> WidgetView {
        let view = WidgetView(frame: .zero)
        view.nightOverride = false
        view.offline = false
        view.reduceMotion = true
        return view
    }

    func updateNSView(_ view: WidgetView, context: Context) {
        view.signedOut = account == nil
        view.configureBars(account: account, slots: slots)
        view.needsDisplay = true
    }
}

@MainActor
private struct AccountsSettings: View {
    let model: AppModel
    @AppStorage("primaryAccount") private var primary = ""
    @AppStorage("secondaryAccount") private var secondary = "none"
    @State private var saving = false
    @State private var serverError: String?

    @State private var expandedSection: String?

    private func expansion(_ section: String) -> Binding<Bool> {
        Binding(get: { expandedSection == section }, set: { expandedSection = $0 ? section : nil })
    }

    private func identity(_ account: UsageAccount) -> String {
        [model.shortNames[account.id], account.label, account.providerName, account.email]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        SettingsPage(spacing: 12) {
            SettingsGroup {
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Primary account").font(.caption).foregroundStyle(.secondary)
                        Picker("Primary account", selection: Binding(get: {
                            model.visibleAccounts.contains { $0.id == primary } ? primary : model.primary?.id ?? ""
                        }, set: model.makePrimary)) {
                            if model.visibleAccounts.isEmpty { Text("No accounts").tag("") }
                            ForEach(model.visibleAccounts, id: \.id) { Text(verbatim: identity($0)).tag($0.id) }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }.frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Secondary account").font(.caption).foregroundStyle(.secondary)
                        Picker("Secondary account", selection: Binding(get: {
                            model.visibleAccounts.contains { $0.id == secondary && $0.id != model.primary?.id } ? secondary : "none"
                        }, set: model.setSecondary)) {
                            Text("None").tag("none")
                            ForEach(model.visibleAccounts.filter { $0.id != model.primary?.id }, id: \.id) {
                                Text(verbatim: identity($0)).tag($0.id)
                            }
                        }.labelsHidden().disabled(model.visibleAccounts.isEmpty)
                    }.frame(maxWidth: .infinity)
                }
            }
            SettingsGroup {
                HStack {
                    Text("Accounts").font(.headline)
                    Spacer()
                    if saving { ProgressView().controlSize(.small).accessibilityLabel(Text("Saving…")) }
                    Menu {
                        Button("Claude Subscription…") { model.accountSheet = .claude }
                        Button("Codex…") { model.accountSheet = .codex }
                        Button("Gemini…") { model.accountSheet = .gemini }
                        Button("API Credit…") { model.accountSheet = .credit }
                    } label: { Label("Add Account", systemImage: "plus") }
                        .menuStyle(.button).fixedSize().controlSize(.small)
                        .accessibilityLabel(Text("Add Account"))
                }
                SettingsItemList(count: model.visibleAccounts.count, limit: 8, rowHeight: 26) {
                    VStack(spacing: 0) {
                        ForEach(model.visibleAccounts, id: \.id) { account in
                            AccountSettingsRow(account: account, model: model) { confirmRemoval(account) }
                        }
                    }
                }
                if !model.hiddenAccounts.isEmpty {
                    DisclosureGroup(String(localized: "Hidden (\(model.hiddenAccounts.count))"), isExpanded: expansion("accounts")) {
                        SettingsPages(items: model.hiddenAccounts, id: \.id, pageSize: 2) { account in
                            AccountSettingsRow(account: account, model: model, hidden: true) { confirmRemoval(account) }
                        }
                    }.font(.callout)
                }
            }.disabled(saving)
            if !model.credits.isEmpty || !model.hiddenCredits.isEmpty || !model.creditSnapshot.archived.isEmpty {
                SettingsGroup {
                    DisclosureGroup(isExpanded: expansion("credits")) {
                        SettingsPages(items: model.credits, id: \.id, pageSize: 4) { provider in
                            CreditSettingsRow(provider: provider, model: model) { confirmArchive(provider) }
                        }
                    } label: {
                        HStack {
                            Text("API credits").font(.headline)
                            Spacer()
                            Text("\(model.credits.count) providers").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !model.hiddenCredits.isEmpty {
                        DisclosureGroup(String(localized: "Hidden (\(model.hiddenCredits.count))"), isExpanded: expansion("hiddenCredits")) {
                            SettingsPages(items: model.hiddenCredits, id: \.id) { provider in
                                CreditSettingsRow(provider: provider, model: model, hidden: true) { confirmArchive(provider) }
                            }
                        }
                    }
                    if !model.creditSnapshot.archived.isEmpty {
                        DisclosureGroup(String(localized: "Archived (\(model.creditSnapshot.archived.count))"), isExpanded: expansion("archived")) {
                            SettingsPages(items: model.creditSnapshot.archived, id: \.id) { provider in
                                HStack {
                                    Text(verbatim: provider.label).lineLimit(1)
                                    Spacer()
                                    Button("Restore") { save(.restoreCredit(provider.id)) }
                                        .accessibilityLabel(Text("Restore \(provider.label)"))
                                }.frame(height: 26).controlSize(.small)
                            }
                        }
                    }
                }.disabled(saving)
            }
            if let serverError { SettingsError(message: serverError) }
            SettingsGroup {
                Text("This Mac's Claude Code login").font(.headline)
                HStack {
                    Text(verbatim: model.machineLogin?.email ?? String(localized: "Not signed in"))
                        .foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if model.machineLogin == nil {
                        Button("Sign In…", action: model.signIn)
                    } else {
                        Button("Switch Account…", action: model.signIn)
                        Button("Sign Out…", role: .destructive, action: model.signOut)
                    }
                }.controlSize(.small)
            }
            HStack(spacing: 20) {
                Link("Open Claude usage page", destination: AppURLs.claudeSettings)
                if model.accounts.contains(where: \.isCodex) {
                    Link("Open Codex usage page", destination: AppURLs.codexSettings)
                }
            }.font(.caption)
        }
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
                .foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: provider.label).fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: presentation.balanceSummary).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(presentation.balanceSummary)
            Circle().fill(provider.hasBalance ? Color.green : Color.orange)
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(provider.hasBalance ? String(localized: "Up to date") : String(localized: "Error"))
                .font(.caption).lineLimit(1)
            AccountRowActions(label: provider.label, hidden: hidden, removable: provider.removable == true, credit: true,
                              show: { model.setHidden(false, creditID: provider.id) },
                              hide: { model.setHidden(true, creditID: provider.id) }, remove: remove)
        }.frame(height: 26).help(String(localized: "Shared by all Macs"))
            .accessibilityElement(children: .contain)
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
            Text(verbatim: model.shortNames[account.id] ?? account.provider.tagPrefix)
                .font(.caption.weight(.semibold)).lineLimit(1).frame(width: 44, height: 20)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                .help(account.providerName)
            Text(verbatim: account.label).fontWeight(.medium).lineLimit(1)
                .help([account.providerName, detail, origin].joined(separator: " · "))
                .accessibilityLabel(Text(verbatim: [account.label, account.providerName, detail, origin].joined(separator: ", ")))
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Circle().fill(statusColor).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(status).font(.caption).lineLimit(1)
            }
            AccountRowActions(label: account.label, hidden: hidden, removable: account.removable,
                              show: { model.setHidden(false, accountID: account.id) },
                              hide: { model.setHidden(true, accountID: account.id) }, remove: remove,
                              editShortName: { model.shortNameAccountID = account.id },
                              copyRenewal: account.state == .tokenRejected ? { copyRenewal() } : nil)
        }
        .frame(height: 26)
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
        SettingsPage {
            SettingsGroup {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                    Text("Claude Usage").font(.title2).fontWeight(.semibold)
                    Text("Version \(version) (\(build))").foregroundStyle(.secondary)
                    Text("Claude Usage reads your limits directly from Anthropic and OpenAI. It collects nothing and sends nothing anywhere else.")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 440)
                    Link("Source code", destination: AppURLs.sourceCode)
                }.frame(maxWidth: .infinity)
            }
        }
    }
}
