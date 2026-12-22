import AppKit
import SwiftUI
import UsageKit

struct UseModePicker: View {
    let mode: AccountUse
    var secondary = false
    let change: @MainActor (AccountUse) -> Void

    private var help: String {
        [
            String(localized: "Automatic"),
            String(localized: "Used in turn when work is sent out"),
            "",
            String(localized: "Only when named"),
            String(localized: "Used only when a job asks for this account by name"),
        ].joined(separator: "\n")
    }

    var body: some View {
        Menu {
            Picker("Used by envoy", selection: Binding(get: { mode }, set: { change($0) })) {
                Text("Automatic").tag(AccountUse.automatic)
                Text("Only when named").tag(AccountUse.manual)
            }.pickerStyle(.inline)
        } label: {
            Text(mode == .automatic ? String(localized: "Automatic") : String(localized: "Only when named"))
                .font(.body.weight(.regular))
                .settingsRowForeground(secondary ? .secondary : .primary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(Text("Used by envoy"))
        .accessibilityValue(mode == .automatic ? Text("Automatic") : Text("Only when named"))
        .help(help)
    }
}

private extension Provider {
    var product: String {
        switch self {
        case .claude: String(localized: "Claude Code")
        case .codex: String(localized: "Codex CLI")
        case .gemini: String(localized: "Google Antigravity CLI")
        }
    }

    var install: URL? {
        switch self {
        case .claude: URL(string: "https://code.claude.com/docs/en/setup")
        case .codex: URL(string: "https://developers.openai.com/codex/cli/")
        case .gemini: URL(string: "https://antigravity.google/docs/getting-started/?app=antigravity&tab=cli")
        }
    }
}

@MainActor
struct SignInSheet: View {
    let kind: AccountSheet
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var session: SignInSession
    @State private var selection: AccountKind
    @State private var alternative: AccountKind?
    @State private var name: String
    @State private var code = ""
    @FocusState private var nameFocused: Bool

    init(kind: AccountSheet, model: AppModel) {
        self.kind = kind
        self.model = model
        _session = State(initialValue: SignInSession(model: model))
        let provider: Provider
        var name = model.isQA ? "design" : ""
        switch kind {
        case .repair(let account): provider = account.provider; name = account.label
        case .add(let value): provider = value
        case .sample(let route):
            provider = route == "signin-code" ? .gemini : .claude
            name = "team"
        default: provider = .claude
        }
        _selection = State(initialValue: AccountKind(rawValue: provider.rawValue) ?? .claude)
        _name = State(initialValue: name)
    }

    private var adding: Bool {
        switch kind {
        case .add, .sample: true
        default: false
        }
    }

    private var machineLogin: Bool {
        if case .thisMac = kind { return true }
        return false
    }

    private var provider: Provider { selection.provider }
    private var draft: SignInDraft {
        SignInDraft(provider: provider, name: name, store: model.setup?.providers[provider.rawValue]?.store ?? .app)
    }

    private var identity: String {
        if case .thisMac = kind { return String(localized: "This Mac's Claude Code login") }
        let label = session.current?.label ?? name
        return String(localized: "\(provider.rawValue.capitalized) account “\(label)”")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let alternative {
                AccountManagementSheet(kind: alternative, model: model, name: name) { self.alternative = nil }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if session.failure != nil || session.missingProduct { failed }
                    else if let result = session.current { progress(result) }
                    else if session.busy { working(Text("Starting sign-in…")) }
                    else { form }
                }
                .padding(20)
            }
        }
        .frame(width: 460, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .task { await session.prepare(kind); nameFocused = adding }
        .onDisappear { code = ""; session.close() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            if adding {
                Text("Add account").font(.headline)
                Picker("Provider", selection: Binding(get: { selection }, set: { value in
                    if value == .credit { alternative = value } else { selection = value }
                })) {
                    Text("Claude").tag(AccountKind.claude)
                    Text("Codex").tag(AccountKind.codex)
                    Text("Gemini").tag(AccountKind.gemini)
                    Text("API Credit").tag(AccountKind.credit)
                }.pickerStyle(.segmented).labelsHidden()
                SettingsControl(title: "Name", controlWidth: 276) {
                    TextField("Name", text: $name).labelsHidden().focused($nameFocused)
                }
                if !name.isEmpty, draft.label == nil {
                    Text("Use 1–24 letters, numbers, spaces, periods, underscores or hyphens.").foregroundStyle(.red)
                } else if let label = draft.label, name != label {
                    Text("Saved as \(label)").foregroundStyle(.secondary)
                }
            } else {
                Text(verbatim: identity).font(.headline).lineLimit(2)
                if case .repair(let account) = kind, let email = account.email {
                    Text(verbatim: email).lineLimit(1).truncationMode(.middle).help(email)
                }
            }
            SettingsControl(title: "Sign in with", controlWidth: 276) {
                Picker("Sign in with", selection: $session.browser) {
                    ForEach(session.choices, id: \.self) { choice in
                        Text(verbatim: browserTitle(choice)).tag(choice)
                    }
                }.labelsHidden().lineLimit(1)
            }
            if adding {
                Button(provider == .claude ? String(localized: "Paste a token instead")
                       : String(localized: "Choose a folder instead")) { alternative = selection }
                    .buttonStyle(.link)
            }
            HStack {
                Spacer()
                cancel
                Button("Sign In", action: start).keyboardShortcut(.defaultAction)
                    .disabled(!session.prepared || (adding && draft.label == nil))
            }
        }
    }

    private func browserTitle(_ choice: SignInBrowser) -> String {
        switch choice {
        case .system: String(localized: "Default browser")
        case .chrome(let profile): String(localized: "Chrome, \(profile.name)")
        case .copy: String(localized: "Copy link only")
        }
    }

    private func start() {
        switch kind {
        case .repair(let account): session.start(.repair(account.id), provider: provider)
        case .thisMac: session.start(.thisMac, provider: .claude)
        default: session.start(.add(draft), provider: provider)
        }
    }

    @ViewBuilder private func progress(_ result: SignIn) -> some View {
        switch result.state {
        case .starting: working(Text("Starting sign-in…"))
        case .verifying: working(Text("Checking the account…"))
        case .waiting: waiting(result)
        case .duplicate:
            Text(verbatim: identity).font(.headline)
            let matches = (result.sameAs ?? []).joined(separator: ", ")
            if result.provider == .claude {
                Text("This is the same organization as \(matches).").lineLimit(4).help(matches)
            } else {
                Text("This is the same account as \(matches).").lineLimit(4).help(matches)
            }
            notice
            HStack {
                cancel
                Spacer()
                Button("Sign In Again") { code = ""; session.reset() }.disabled(session.busy)
                Button("Add Anyway") { session.submit(.confirm(result.id)) }
                    .keyboardShortcut(.defaultAction).disabled(session.busy)
            }
        case .ready: ready(result)
        case .failed, .cancelled: failed
        }
    }

    private func working(_ text: Text) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: identity).font(.headline)
            HStack {
                ProgressView().controlSize(.small)
                text
                Spacer()
                cancel
            }
        }
    }

    private func waiting(_ result: SignIn) -> some View {
        let needsCode = result.needsCode == true || session.manual || result.provider == .gemini
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                ProgressView().controlSize(.small)
                Group {
                    if session.browser == .copy { Text("Open the copied link in your browser") }
                    else if session.browser == .system { Text("Finish signing in with your default browser") }
                    else { Text("Finish signing in with \(browserTitle(session.browser))") }
                }.font(.headline).lineLimit(3).help(browserTitle(session.browser))
            }
            Text(verbatim: identity).lineLimit(2)
            Text("Check which account that page shows before you approve.").foregroundStyle(.secondary)
            HStack {
                Button("Copy Link", action: session.copyLink)
                Button("Open Again", action: session.openLink)
            }.disabled(session.link == nil)
            if needsCode {
                SecureField("Sign-in code", text: $code).textFieldStyle(.roundedBorder)
            } else if result.provider == .claude, result.link(manual: true) != nil {
                Button("Enter a code instead") {
                    session.manual = true
                    if session.browser == .copy { session.copyLink() } else { session.openLink() }
                }.buttonStyle(.link)
            }
            notice
            HStack {
                Spacer()
                cancel
                if needsCode {
                    Button("Continue") {
                        session.submit(.code(result.id, code.trimmingCharacters(in: .whitespacesAndNewlines)))
                        code = ""
                    }.keyboardShortcut(.defaultAction)
                        .disabled(session.busy || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    @ViewBuilder private func ready(_ result: SignIn) -> some View {
        if case .thisMac = kind {
            Text("Claude Code is ready on this Mac").font(.headline)
        } else {
            Text("\(result.label) is ready").font(.headline)
            Text(verbatim: result.provider.rawValue.capitalized).foregroundStyle(.secondary)
        }
        if let email = result.email { Text(verbatim: email).lineLimit(1).truncationMode(.middle).help(email) }
        if let plan = result.plan { Text(verbatim: plan).lineLimit(1).help(plan) }
        if result.email == nil, result.organizationNew == true {
            Text("New organization, not used by your other accounts")
        }
        if let expiry = result.expiry {
            Text("Expires \(expiry.formatted(date: .long, time: .omitted))")
        }
        if let mode = session.mode, !machineLogin,
           model.setup?.providers[result.provider.rawValue]?.store == .envoy {
            SettingsControl(title: "Used by envoy") {
                UseModePicker(mode: mode, change: session.updateMode).disabled(session.busy)
            }
        }
        notice
        HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(session.busy)
        }
    }

    @ViewBuilder private var failed: some View {
        Text(verbatim: identity).font(.headline)
        if session.missingProduct {
            Text("\(provider.product) isn’t installed on this Mac.")
            Button("Install \(provider.product)") {
                if !model.isQA, let url = provider.install { NSWorkspace.shared.open(url) }
            }.buttonStyle(.link)
        } else if let failure = session.failure {
            Text(verbatim: failure)
                .font(.body)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            cancel
            Button("Try Again") { code = ""; session.reset() }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var notice: some View {
        if let message = session.notice { Text(verbatim: message).lineLimit(3).help(message) }
    }

    private var cancel: some View {
        Button("Cancel") { session.close(); dismiss() }.keyboardShortcut(.cancelAction)
    }
}
