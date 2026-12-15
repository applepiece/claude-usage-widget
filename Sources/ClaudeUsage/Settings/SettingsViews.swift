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
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

@MainActor
private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage("widgetAccounts") private var widgetAccounts = "primary"
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?

    var body: some View {
        SettingsForm {
            Section("Startup") {
                SettingsControl(title: "Launch at login") {
                    Toggle("Launch at login", isOn: Binding(get: {
                        loginStatus == .enabled || loginStatus == .requiresApproval
                    }, set: setLaunchAtLogin)).labelsHidden().disabled(model.isQA)
                }
                if loginStatus == .requiresApproval && !model.isQA {
                    Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { SettingsError(message: loginError) }
            }
            Section {
                VStack(spacing: 8) {
                    SettingsControl(title: "Show Claw'd on the desktop") {
                        Toggle("Show Claw'd on the desktop", isOn: Binding(get: { model.widgetVisible }, set: model.setWidgetVisible)).labelsHidden()
                    }
                    SettingsControl(title: "Show") {
                        Picker("Show", selection: $widgetAccounts) {
                            Text("Primary account").tag("primary")
                            Text("Primary and secondary").tag("primarySecondary")
                        }.labelsHidden()
                    }
                }
            } header: { Text("Desktop widget") } footer: {
                Text("Click Claw'd's legs to tuck the widget into the menu bar.")
            }
        }.toggleStyle(.checkbox)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !model.isQA { loginStatus = SMAppService.mainApp.status }
            }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !model.isQA else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = String(localized: "Couldn't change the login item: \(error.localizedDescription)") }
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
        SettingsForm {
            Section("Preview") {
                Image(nsImage: StatusRenderer.previewImage(title, appearance: appearance))
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .accessibilityLabel(Text("Menu bar preview"))
                    .accessibilityValue(Text(verbatim: title.accessibilityLabel))
            }
            Section {
                VStack(spacing: 8) {
                    SettingsControl(title: "Show") {
                        Picker("Show", selection: $accounts) {
                            Text("Primary account").tag("primary")
                            Text("Primary and secondary").tag("primarySecondary")
                            Text("All accounts").tag("all")
                        }.labelsHidden()
                    }
                    SettingsControl(title: "Value") {
                        Picker("Value", selection: $metric) {
                            Text("Most used").tag("max")
                            Text("Session").tag("five")
                            Text("Weekly").tag("seven")
                            Text("Session and weekly").tag("both")
                        }.labelsHidden()
                    }
                    SettingsControl(title: "Show percentage") {
                        Toggle("Show percentage", isOn: $numbers).labelsHidden()
                    }
                    SettingsControl(title: "Keep icon in the menu bar") {
                        Toggle("Keep icon in the menu bar", isOn: $always).labelsHidden()
                    }
                }
            } header: { Text("Status item") } footer: {
                Text("When off, the icon appears only while the widget is tucked away.")
            }
        }.toggleStyle(.checkbox)
    }
}

@MainActor
private struct LayoutSettings: View {
    let model: AppModel
    @AppStorage("creditsDisplay") private var creditsDisplay = CreditsDisplay.providers.rawValue
    @AppStorage("creditsWarnDays") private var creditsWarnDays = 7
    @State private var selected: UsageMetric?
    @State private var removing: UsageMetric?
    private var slots: [UsageMetric] { model.barSlots }
    private var available: [UsageMetric] { UsageMetric.available(in: model.visibleAccounts).filter { !slots.contains($0) } }

    var body: some View {
        SettingsForm(clearSelection: { selected = nil }) {
            Section {
                SettingsList {
                    ForEach(slots, id: \.self) { metric in
                        SettingsSelectableRow(isSelected: selected == metric, select: {
                            selected = selected == metric ? nil : metric
                        }) {
                            SettingsListRow(separator: metric != slots.first) {
                                HStack {
                                    Text(verbatim: metric.title)
                                    Spacer()
                                    SettingsActions {
                                        Button("Move Up") { move(metric, by: -1) }.disabled(slots.first == metric)
                                        Button("Move Down") { move(metric, by: 1) }.disabled(slots.last == metric)
                                        Button("Remove…", role: .destructive) { removing = metric }.disabled(slots.count <= 1)
                                    }
                                }
                            }
                        }
                        .draggable(metric.raw)
                        .dropDestination(for: String.self) { values, location in
                            guard let value = values.first, let source = slots.firstIndex(where: { $0.raw == value }),
                                  let target = slots.firstIndex(of: metric) else { return false }
                            model.moveBars(fromOffsets: IndexSet(integer: source),
                                           toOffset: target + (location.y >= 12 ? 1 : 0))
                            return true
                        }
                    }
                } buttons: {
                    SettingsListButtons(add: {
                        Menu("Add", systemImage: "plus") {
                            ForEach(available, id: \.self) { metric in
                                Button { model.addBar(metric); selected = metric } label: { Text(verbatim: metric.title) }
                            }
                        }.disabled(slots.count >= 3 || available.isEmpty)
                    }, canRemove: selected != nil && slots.count > 1, remove: {
                        removing = selected
                    })
                }
            } header: { Text("Bars (\(slots.count) of 3)") }
            Section("Preview") {
                LayoutPreview(account: model.primary, slots: slots)
                    .frame(width: 216, height: UsageBarLayout.widgetHeight(count: slots.count))
                    .frame(maxWidth: .infinity).allowsHitTesting(false)
                    .accessibilityLabel(Text("Desktop widget preview"))
            }
            Section("API credits") {
                VStack(spacing: 8) {
                    SettingsControl(title: "Display") {
                        Picker("Display", selection: $creditsDisplay) {
                            Text("Each provider").tag(CreditsDisplay.providers.rawValue)
                            Text("Total only").tag(CreditsDisplay.total.rawValue)
                            Text("Off").tag(CreditsDisplay.off.rawValue)
                        }.labelsHidden()
                    }
                    SettingsControl(title: "Warn before expiry") {
                        Picker("Warn before expiry", selection: $creditsWarnDays) {
                            Text("3 days").tag(3)
                            Text("7 days").tag(7)
                            Text("14 days").tag(14)
                        }.labelsHidden().disabled(creditsDisplay == CreditsDisplay.off.rawValue)
                    }
                }
            }
        }
        .alert("Remove Bar?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Cancel", role: .cancel) { removing = nil }
            Button("Remove", role: .destructive) {
                if let removing, let index = slots.firstIndex(of: removing) { model.removeBar(at: index) }
                selected = nil; removing = nil
            }
        } message: { Text("This bar is removed from the widget and menu; you can add it again with Add.") }
    }

    private func move(_ metric: UsageMetric, by offset: Int) {
        if let index = slots.firstIndex(of: metric) { model.moveBar(from: index, to: index + offset) }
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
struct AccountShortNamePopover: View {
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
            Text("Short name for \(account.label)").font(.body)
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
                } label: { Text("Suggestions") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(Text("Short name suggestions for \(account.label)"))
            }
            if let duplicate {
                Text("Same as \(duplicate.label)").font(.footnote).foregroundStyle(Color(nsColor: .systemOrange))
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
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.8.0" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "383" }
    var body: some View {
        SettingsForm {
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                    Text("Claude Usage")
                    Text("Version \(version) (\(build))")
                    Link("Source code", destination: AppURLs.sourceCode)
                    Text("Reads usage limits from Anthropic, OpenAI and Google. Sends nothing anywhere else.")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity)
            }
        }
    }
}
