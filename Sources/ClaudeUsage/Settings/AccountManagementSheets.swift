import Cocoa
import SwiftUI
import UsageKit

enum AccountSheet: String, Identifiable {
    case claude, codex, gemini, credit
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: String(localized: "Add Claude Subscription")
        case .codex: String(localized: "Add Codex Account")
        case .gemini: String(localized: "Add Gemini Account")
        case .credit: String(localized: "Add API Credit Provider")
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

/// Type selection happens in the Add Account menu; each sheet only asks for
/// that provider's details. Draft validation and wire formats live in UsageKit.
@MainActor
struct AccountManagementSheet: View {
    let kind: AccountSheet
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var account: AccountDraft
    @State private var credit: CreditProviderDraft
    @State private var saving = false
    @State private var serverError: String?
    @FocusState private var labelFocused: Bool

    init(kind: AccountSheet, model: AppModel) {
        self.kind = kind
        self.model = model
        var account = AccountDraft(provider: kind.provider)
        var credit = CreditProviderDraft()
        if model.isQA {
            account.label = "work"
            // Deliberately invalid and kept inside a SecureField for QA.
            account.token = "sample-invalid"
            credit.label = "personal"
            credit.org = "org-example"
            credit.balance = "125.00"
        }
        _account = State(initialValue: account)
        _credit = State(initialValue: credit)
    }

    private var errors: [DraftField: String] { kind == .credit ? credit.validate() : account.validate() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: kind.title).font(.title2).fontWeight(.semibold)
            Form {
                if kind == .credit { creditFields }
                else { accountFields }
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(saving)
            if let serverError {
                Text(verbatim: serverError).font(.caption).foregroundStyle(.red)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if saving { ProgressView().controlSize(.small).accessibilityLabel(Text("Saving…")) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(saving || !errors.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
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
                Text("Run claude setup-token in Terminal, then paste the token that starts with sk-ant-oat01-.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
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
                Text(kind == .codex
                     ? String(localized: "Choose the Codex home folder containing auth.json.")
                     : String(localized: "Choose the home folder with the .gemini/antigravity-cli sign-in."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var creditFields: some View {
        Section {
            Picker("Provider", selection: $credit.type) {
                Text("OpenAI").tag(CreditProviderType.openai)
                Text("Anthropic").tag(CreditProviderType.anthropic)
            }
            .onChange(of: credit.type) { _, type in credit.consoleURL = type.consoleURL }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Label", text: $credit.label).focused($labelFocused)
                validation(.label, show: !credit.label.isEmpty)
            }
            TextField("Organization (optional)", text: $credit.org)
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Billing console URL") {
                    MiddleTruncatingTextField(text: $credit.consoleURL, title: String(localized: "Billing console URL"))
                }
                validation(.consoleURL, show: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Available balance (USD)", text: $credit.balance)
                validation(.balance, show: !credit.balance.isEmpty)
            }
            Toggle("Grant expires", isOn: Binding(get: { credit.expires != nil }, set: {
                credit.expires = $0 ? CreditProviderDraft.defaultExpiry() : nil
                if !$0 { credit.renewsMonthly = false }
            }))
            if credit.expires != nil {
                VStack(alignment: .leading, spacing: 4) {
                    DatePicker("Expiry date", selection: Binding(get: { credit.expires ?? CreditProviderDraft.defaultExpiry() }, set: {
                        credit.expires = $0
                    }), in: CreditProviderDraft.minimumExpiry()..., displayedComponents: .date)
                    .environment(\.timeZone, CreditProviderDraft.expiryTimeZone)
                    validation(.expires, show: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Renews monthly", isOn: $credit.renewsMonthly).disabled(credit.expires == nil)
                if credit.expires == nil {
                    Text("Needs an expiry date").font(.caption).foregroundStyle(.secondary)
                }
            }
            if credit.renewsMonthly {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Monthly amount (USD)", text: $credit.monthlyAmount)
                    validation(.monthlyAmount, show: true)
                }
            }
        } footer: {
            Text("Shared by all Macs")
        }
    }

    @ViewBuilder private func validation(_ field: DraftField, show: Bool) -> some View {
        if show, let message = errors[field] {
            Text(verbatim: message).font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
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
        saving = true
        serverError = nil
        let request: UsageClient.ManagementRequest = kind == .credit ? .addCredit(credit) : .addAccount(account)
        Task {
            serverError = await model.save(request)
            saving = false
            if serverError == nil { dismiss() }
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
