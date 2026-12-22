import AppKit
import Observation
import UsageKit

@MainActor @Observable
final class SignInSession {
    private let model: AppModel
    private var lifecycle = SignInLifecycle()
    private var closed: Bool { lifecycle.closed }
    private var poll: Task<Void, Never>?
    private var opened = false
    private(set) var busy = false
    private(set) var prepared = false
    private(set) var missingProduct = false
    private(set) var failure: String?
    var current: SignIn? { lifecycle.current }
    private(set) var choices: [SignInBrowser] = [.system, .copy]
    var browser = SignInBrowser.system
    var manual = false
    var notice: String?
    var mode: AccountUse?
    var link: URL? { current?.link(manual: manual) }

    init(model: AppModel) { self.model = model }

    func prepare(_ kind: AccountSheet) async {
        let profiles: [ChromeProfile]
        if model.isQA {
            profiles = ChromeProfile.choices(localState: Data(#"{"profile":{"info_cache":{"Default":{"name":"Personal"},"Profile 1":{"name":"Work"}}}}"#.utf8))
        } else {
            profiles = await Task.detached {
                let file = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
                guard let data = try? Data(contentsOf: file) else { return [ChromeProfile]() }
                return ChromeProfile.choices(localState: data)
            }.value
        }
        guard !closed else { return }
        prepared = true
        choices = SignInBrowser.choices(profiles)
        let saved = model.preferences.defaults.string(forKey: "signInBrowser")
        browser = choices.first { $0.preference == saved } ?? .system
        if model.isQA, case let .sample(route) = kind {
            browser = choices.first { $0.preference == "chrome:Profile 1" } ?? .system
            receive(QAOptions.signInSample(route))
        }
    }

    func start(_ request: SignInRequest, provider: Provider) {
        guard !closed, !busy else { return }
        model.preferences.defaults.set(browser.preference, forKey: "signInBrowser")
        busy = true
        failure = nil
        notice = nil
        missingProduct = false
        opened = false
        manual = false
        Task {
            defer { busy = false }
            if model.isQA {
                let label: String
                switch request {
                case .add(let draft): label = draft.label ?? draft.name
                case .repair(let id): label = model.accounts.first { $0.id == id }?.label ?? id
                default: label = String(localized: "This Mac's Claude Code login")
                }
                receive(QAOptions.signInSample(provider == .gemini ? "signin-code" : "signin-waiting",
                                               provider: provider, label: label))
                return
            }
            do {
                let setup = try await model.accountClient.setup()
                guard !closed else { return }
                model.setup = setup
                if setup.providers[provider.rawValue]?.available == false {
                    missingProduct = true
                    return
                }
                // Let the start request finish even after dismissal so we can cancel its exact ID.
                guard let result = try await model.accountClient.signIn(request) else {
                    failure = String(localized: "Could not start sign-in. Try again.")
                    return
                }
                receive(result)
                startPolling()
            } catch { failure = error.localizedDescription }
        }
    }

    private func startPolling() {
        guard !model.isQA, let current, current.state.polls, !closed else { return }
        poll?.cancel()
        poll = Task {
            do {
                while self.current?.state.polls == true {
                    try await Task.sleep(for: .seconds(1))
                    guard !closed, !Task.isCancelled else { return }
                    let result = try await model.accountClient.signIn(.poll(current.id))
                    guard !closed, !Task.isCancelled else { return }
                    if let result { receive(result) }
                }
            } catch {
                if !Task.isCancelled && !closed { failure = error.localizedDescription }
            }
        }
    }

    func submit(_ action: SignInRequest) {
        guard !closed, !busy, let current else { return }
        poll?.cancel()
        notice = nil
        busy = true
        Task {
            defer { busy = false }
            if model.isQA {
                receive(QAOptions.signInSample("signin-ready", provider: current.provider, label: current.label))
                return
            }
            do {
                let result = try await model.accountClient.signIn(action)
                guard !closed else { return }
                if let result { receive(result) }
            } catch { notice = error.localizedDescription }
            startPolling()
        }
    }

    private func receive(_ result: SignIn) {
        if let id = lifecycle.receive(result), !model.isQA { Task { try? await cancel(id) } }
        guard !closed else { return }
        switch result.state {
        case .waiting:
            if !opened, link != nil {
                opened = true
                if browser == .copy { copyLink() } else { openLink() }
            }
        case .ready:
            mode = result.initialMode(in: model.accounts, store: model.setup?.providers[result.provider.rawValue]?.store)
            notice = nil
            model.accountChanged()
        case .failed, .cancelled:
            failure = result.error.map(accountMessage) ?? String(localized: "Sign-in ended. Try again.")
        default: break
        }
    }

    func updateMode(_ value: AccountUse) {
        guard let id = current?.accountID, !busy else { return }
        busy = true
        Task {
            notice = await model.save(.use(id, value))
            if notice == nil { mode = value }
            busy = false
        }
    }

    func copyLink() {
        guard !model.isQA, let link else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(link.absoluteString, forType: .string)
        notice = String(localized: "Link copied.")
    }

    func openLink() {
        guard !model.isQA, let link else { return }
        notice = nil
        let failed = String(localized: "Could not open the browser. Copy the link and open it yourself.")
        if case .chrome(let profile) = browser {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
                  let binary = Bundle(url: app)?.executableURL else { notice = failed; return }
            let process = Process()
            process.executableURL = binary
            process.arguments = ["--profile-directory=" + profile.id, link.absoluteString]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { notice = failed }
        } else if !NSWorkspace.shared.open(link) { notice = failed }
    }

    func reset(dismissed: Bool = false) {
        poll?.cancel()
        poll = nil
        if let id = lifecycle.end(dismissed: dismissed), !model.isQA {
            Task { try? await cancel(id) }
        }
        mode = nil
        failure = nil
        notice = nil
        missingProduct = false
    }

    private func cancel(_ id: String) async throws {
        try await model.accountClient.signIn(.cancel(id))
    }

    func close() {
        reset(dismissed: true)
    }
}
