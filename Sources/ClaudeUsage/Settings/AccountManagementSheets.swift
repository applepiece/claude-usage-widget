import Cocoa
import SwiftUI
import UsageKit

enum AccountSheet: Identifiable {
    case add(Provider), repair(UsageAccount), thisMac, credit, hosts, sample(String)
    var id: String {
        switch self {
        case .add(let provider): "add:" + provider.rawValue
        case .repair(let account): "repair:" + account.id
        case .thisMac: "thisMac"
        case .credit: "credit"
        case .hosts: "hosts"
        case .sample(let route): route
        }
    }
}

enum AccountKind: String, Identifiable {
    case claude, codex, gemini, credit
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: String(localized: "Add Claude Subscription")
        case .codex: String(localized: "Add Codex Account")
        case .gemini: String(localized: "Add Gemini Account")
        case .credit: String(localized: "Add API Credit Account")
        }
    }

    var provider: Provider {
        switch self {
        case .codex: .codex
        case .gemini: .gemini
        default: .claude
        }
    }
}

/// The credit editor and the optional token or folder alternatives.
@MainActor
struct AccountManagementSheet: View {
    let kind: AccountKind
    let model: AppModel
    let back: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var account: AccountDraft
    @State private var credit: CreditProviderDraft
    @State private var adminKey = ""
    @State private var creationCompleted = false
    @State private var createdProvider: CreditProvider?
    @State private var saving = false
    @State private var serverError: String?
    @FocusState private var labelFocused: Bool

    init(kind: AccountKind, model: AppModel, name: String = "", back: (() -> Void)? = nil) {
        self.kind = kind
        self.model = model
        self.back = back
        var account = AccountDraft(provider: kind.provider)
        account.label = name
        var credit = CreditProviderDraft()
        if model.isQA {
            account.label = "work"
            // Deliberately invalid and kept inside a SecureField for QA.
            account.token = "sample-invalid"
            credit.label = "personal"
            credit.org = "org-example"
            credit.balance = "125.00"
            credit.expires = CreditProviderDraft.defaultExpiry()
            credit.renewsMonthly = true
            credit.monthlyAmount = "200.00"
        }
        _account = State(initialValue: account)
        _credit = State(initialValue: credit)
    }

    private var errors: [DraftField: String] { kind == .credit ? credit.validate() : account.validate() }

    var body: some View {
        VStack(alignment: .leading, spacing: kind == .credit ? 0 : 12) {
            HStack {
                if let back {
                    Button("Back", systemImage: "chevron.left", action: back)
                        .buttonStyle(.plain).disabled(saving || creationCompleted)
                    Spacer()
                }
                Text(verbatim: kind.title).font(.body)
            }
            .padding(.horizontal, kind == .credit ? 20 : 0)
            .padding(.top, kind == .credit ? 16 : 0)
            if kind == .credit {
                SettingsForm { creditFields }
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .toggleStyle(.checkbox)
                    .disabled(saving)
            } else {
                Form { accountFields }
                    .formStyle(.columns)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(saving || creationCompleted)
            }
            if let serverError {
                SettingsError(message: serverError)
                    .padding(.horizontal, kind == .credit ? 20 : 0)
            }
            HStack {
                if saving { ProgressView().controlSize(.small).accessibilityLabel(Text("Saving…")) }
                Spacer()
                Button("Cancel") { adminKey = ""; dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(!creationCompleted ? String(localized: "Add") : createdProvider != nil ? String(localized: "Set Key") : String(localized: "Done"), action: save).keyboardShortcut(.defaultAction)
                    .disabled(saving || !errors.isEmpty)
            }
            .padding(.horizontal, kind == .credit ? 20 : 0)
            .padding(.bottom, kind == .credit ? 16 : 0)
        }
        .padding(kind == .credit ? 0 : 20)
        .frame(width: kind == .credit && back == nil ? 520 : 460)
        .interactiveDismissDisabled(saving)
        .onAppear { labelFocused = true }
    }

    @ViewBuilder private var accountFields: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Label", text: $account.label).focused($labelFocused)
                validation(.label, show: !account.label.isEmpty)
            }
            if kind == .claude {
                VStack(alignment: .leading, spacing: 4) {
                    SecureField("Token", text: $account.token)
                    validation(.token, show: !account.token.isEmpty)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Folder") {
                        HStack {
                            Text(verbatim: account.home.isEmpty ? String(localized: "No folder chosen") : account.home)
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .help(account.home).textSelection(.enabled)
                            Button("Choose…", action: chooseFolder)
                                .accessibilityLabel(Text("Choose account folder"))
                        }
                    }
                    validation(.home, show: true)
                }
            }
        } footer: {
            Text(kind == .claude
                 ? String(localized: "Run claude setup-token in Terminal, then paste the token that starts with sk-ant-oat01-.")
                 : kind == .codex ? String(localized: "Choose the Codex home folder containing auth.json.")
                 : String(localized: "Choose the home folder with the .gemini/antigravity-cli sign-in."))
        }
    }

    @ViewBuilder private var creditFields: some View {
        Section {
            VStack(spacing: 2) {
                SettingsControl(title: "Provider", controlWidth: back == nil ? 240 : 206) {
                    Picker("Provider", selection: $credit.type) {
                        Text("OpenAI").tag(CreditProviderType.openai)
                        Text("Anthropic").tag(CreditProviderType.anthropic)
                    }.labelsHidden()
                        .onChange(of: credit.type) { _, type in credit.consoleURL = type.consoleURL }
                }
                SettingsControl(title: "Label", controlWidth: back == nil ? 240 : 206) {
                    TextField("Label", text: $credit.label).labelsHidden().focused($labelFocused)
                }
                validation(.label, show: !credit.label.isEmpty)
                SettingsControl(title: "Organization (optional)", controlWidth: back == nil ? 240 : 206) {
                    TextField("Organization (optional)", text: $credit.org).labelsHidden()
                }
            }.disabled(creationCompleted)
        }
        Section {
            VStack(spacing: 2) {
                SettingsControl(title: "Available balance (USD)", controlWidth: back == nil ? 240 : 206) {
                    TextField("Available balance (USD)", text: $credit.balance).labelsHidden()
                }
                validation(.balance, show: !credit.balance.isEmpty)
                SettingsControl(title: "Expires", controlWidth: back == nil ? 240 : 206) {
                    HStack(spacing: 8) {
                        Toggle("Expires", isOn: Binding(get: { credit.expires != nil }, set: {
                            credit.expires = $0 ? CreditProviderDraft.defaultExpiry() : nil
                            if !$0 { credit.renewsMonthly = false }
                        })).labelsHidden().fixedSize()
                        if credit.expires != nil {
                            DatePicker("Expiry date", selection: Binding(get: { credit.expires ?? CreditProviderDraft.defaultExpiry() }, set: {
                                credit.expires = $0
                            }), in: CreditProviderDraft.minimumExpiry()..., displayedComponents: .date)
                                .datePickerStyle(.field).labelsHidden().fixedSize()
                                .environment(\.timeZone, CreditProviderDraft.expiryTimeZone)
                        }
                        Spacer(minLength: 0)
                    }
                }
                validation(.expires, show: true)
                SettingsControl(title: "Renews monthly", controlWidth: back == nil ? 240 : 206) {
                    Toggle("Renews monthly", isOn: $credit.renewsMonthly).labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading).disabled(credit.expires == nil)
                }
                if credit.renewsMonthly {
                    SettingsControl(title: "Monthly amount (USD)", controlWidth: back == nil ? 240 : 206) {
                        TextField("Monthly amount (USD)", text: $credit.monthlyAmount).labelsHidden()
                    }
                    validation(.monthlyAmount, show: true)
                }
            }.disabled(creationCompleted)
        }
        Section {
            VStack(spacing: 2) {
                SettingsControl(title: "Billing console URL", controlWidth: back == nil ? 240 : 206) {
                    MiddleTruncatingTextField(text: $credit.consoleURL, title: String(localized: "Billing console URL"))
                }.disabled(creationCompleted)
                validation(.consoleURL, show: true)
                SettingsControl(title: "Admin API key (optional)", controlWidth: back == nil ? 240 : 206) {
                    SecureField("Admin API key (optional)", text: $adminKey).labelsHidden()
                }
            }
        } footer: {
            Text("Lets the app read the balance by itself. Not available for Team plans.")
        }
    }

    @ViewBuilder private func validation(_ field: DraftField, show: Bool) -> some View {
        if show, let message = errors[field] {
            Text(verbatim: message).font(.footnote).foregroundStyle(.red)
                .lineLimit(1).help(message)
        }
    }

    private func chooseFolder() {
        guard !model.isQA, let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Choose")
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { account.home = url.path }
        }
    }

    private func save() {
        guard !saving, errors.isEmpty else { return }
        if creationCompleted && createdProvider == nil { adminKey = ""; dismiss(); return }
        saving = true
        serverError = nil
        Task {
            if kind == .credit {
                if !creationCompleted {
                    switch await model.createCredit(credit) {
                    case let .success(provider):
                        creationCompleted = true
                        createdProvider = provider
                        if provider == nil { serverError = String(localized: "The account was added, but its details could not be read. Set the key from its Actions menu.") }
                    case let .failure(message): serverError = message
                    }
                }
                if let provider = createdProvider, !adminKey.isEmpty {
                    do { try model.setAdminKey(adminKey, for: provider) }
                    catch { serverError = String(localized: "The account was added. The key was not saved; try Set Key again.") }
                }
            } else {
                serverError = await model.save(.addAccount(account))
            }
            saving = false
            if serverError == nil { adminKey = ""; dismiss() }
        }
    }
}

/// AppKit truncates the unfocused cell in the middle while the field editor
/// scrolls normally during editing; the tooltip always retains the full URL.
@MainActor
private struct MiddleTruncatingTextField: NSViewRepresentable {
    @Binding var text: String
    let title: String

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.alignment = .left
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byTruncatingMiddle
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel(title)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        field.toolTip = text
        field.setAccessibilityLabel(title)
        field.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 240, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
