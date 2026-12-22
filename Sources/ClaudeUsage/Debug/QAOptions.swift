import Cocoa
import SwiftUI
import UsageKit

struct QAOptions {
    var enabled = false
    var state = "normal"
    var appearance: String?
    var open: String?
    var defaults: [(String, String)] = []
    var quitAfter: TimeInterval = 20

    @MainActor var requestedAppearance: NSAppearance? {
        guard enabled, let appearance else { return nil }
        return NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
    }

    init(arguments: [String] = []) {
        enabled = arguments.contains("--qa")
        guard enabled else { return }
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            guard index + 1 < arguments.count else { break }
            let value = arguments[index + 1]
            switch argument {
            case "--qa-state": state = value
            case "--qa-appearance": appearance = value
            case "--qa-open": open = value
            case "--qa-quit-after":
                if let seconds = Double(value), seconds.isFinite, seconds > 0 { quitAfter = seconds }
            case "--qa-defaults":
                if let equal = value.firstIndex(of: "=") {
                    defaults.append((String(value[..<equal]), String(value[value.index(after: equal)...])))
                }
            default: index += 1; continue
            }
            index += 2
        }
    }

    @MainActor func apply(to defaults: UserDefaults) {
        for (key, value) in self.defaults {
            if key == "accountShortNames" {
                if let names = try? JSONDecoder().decode([String: String].self, from: Data(value.utf8)) {
                    defaults.set(names, forKey: key)
                }
            } else if ["barSlots", "hiddenAccountIDs", "hiddenCreditIDs"].contains(key) {
                defaults.set(value.components(separatedBy: ",").map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }, forKey: key)
            } else if key == "creditsWarnDays", let days = Int(value) {
                defaults.set(days, forKey: key)
            } else if ["barNumbers", "menuBarAlways", "minimized", "showAPICredits"].contains(key) {
                defaults.set(["true", "1", "yes"].contains(value.lowercased()), forKey: key)
            } else { defaults.set(value, forKey: key) }
        }
    }

    static let accountSheets = ["add-account", "signin-waiting", "signin-code", "signin-duplicate",
                                "signin-ready", "signin-failed", "remove-account", "other-macs"]

    var accountSetup: AccountSetup {
        let sync = ["settings-accounts-sync", "remove-account", "other-macs"].contains(open)
        let hosts = sync ? """
        [{"host":"sample-a.invalid","pending":0,"error":null},
         {"host":"sample-b.invalid","pending":2,"error":"\(String(localized: "Mac is offline."))"}]
        """ : "[]"
        return try! JSONDecoder().decode(AccountSetup.self, from: Data("""
        {"providers":{"claude":{"available":true,"store":"envoy"},"codex":{"available":true,"store":"envoy"},
                      "gemini":{"available":true,"store":"envoy"}},"sync":{"hosts":\(hosts)}}
        """.utf8))
    }

    static func signInSample(_ route: String, provider: Provider = .claude, label: String = "team") -> SignIn {
        let state: String
        switch route {
        case "signin-duplicate": state = "duplicate"
        case "signin-ready": state = "ready"
        case "signin-failed": state = "failed"
        default: state = "waiting"
        }
        let product = route == "signin-code" ? Provider.gemini : provider
        var fields: [String: Any] = [
            "id": "sample", "provider": product.rawValue, "label": label, "state": state,
            "url": "https://example.invalid/sample", "manual_url": "https://example.invalid/manual",
            "needs_code": product == .gemini, "organization_new": state == "ready" && product == .claude,
            "account_id": label, "same_as": state == "duplicate" ? ["personal"] : []
        ]
        if state == "failed" { fields["error"] = String(localized: "That is a different account from before.") }
        if state == "ready" && product == .claude { fields["expires_at"] = "2027-12-22T00:00:00Z" }
        if state == "ready" && product == .codex {
            fields["email"] = "sample@example.invalid"
            fields["plan"] = "Pro"
        }
        return try! JSONDecoder().decode(SignIn.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    var usesAccountFixtures: Bool {
        Self.accountSheets.contains(open ?? "") || ["settings-accounts-sync", "settings-accounts", "settings-accounts-hidden", "settings-accounts-selected",
         "api-credit-remove-alert", "add-api-credit", "add-account-claude", "add-account-codex",
         "add-account-gemini", "add-credit", "account-shortname"].contains(open ?? "")
    }

    @MainActor func accounts() -> [UsageAccount] {
        var accounts = sampleAccounts(longNames: state == "long-names")
        let manualIDs: Set<String> = ["team", "codex-personal"]
        for index in accounts.indices {
            if accounts[index].machineLogin { accounts[index].origin = "this_mac" }
            else {
                accounts[index].removable = true
                accounts[index].useMode = manualIDs.contains(accounts[index].id) ? .manual : .automatic
            }
        }
        if usesAccountFixtures {
            accounts.append(UsageAccount(id: "hidden-sample", label: "sample-hidden",
                                         email: "hidden@example.invalid", provider: .claude, origin: "envoy"))
        }
        switch state {
        case "signedout": return []
        case "single": return Array(accounts.prefix(1))
        case "no-claude": return accounts.filter { $0.provider != .claude }
        case "past-reset":
            accounts[0].sevenDay = LimitInfo(resetsAt: UsageFormatting.iso.string(from: Date().addingTimeInterval(-60)),
                                             kind: "weekly_all", percent: 47)
        case "stale":
            for index in accounts.indices {
                accounts[index].state = .stale
                accounts[index].fetchedAt = Date().timeIntervalSince1970 - 720
                accounts[index].asOf = accounts[index].fetchedAt
            }
        case "rejected", "error":
            for index in accounts.indices where index == 0 || accounts[index].isBridgeAccount {
                accounts[index].state = state == "rejected" ? .tokenRejected : .error
            }
        case "limits":
            if !accounts.isEmpty {
                accounts[0].limits = [
                    LimitInfo(kind: "session", percent: 100, status: "rejected"),
                    LimitInfo(kind: "weekly_all", percent: 41, status: "rejected"),
                    LimitInfo(kind: "weekly_scoped", scope: LimitScope(model: LimitModel(displayName: "Fable"))),
                    LimitInfo(kind: "weekly_scoped", percent: 0,
                              scope: LimitScope(model: LimitModel(displayName: "Sonnet"))),
                ]
                accounts[0].fiveHour = accounts[0].limits?.first
                accounts[0].sevenDay = accounts[0].limits?.dropFirst().first
            }
        default: break
        }
        return accounts
    }
}

@MainActor
extension AppDelegate {
    func scheduleQA() {
        guard qa.enabled else { return }
        let stop = Timer(timeInterval: qa.quitAfter, target: self, selector: #selector(finishQA), userInfo: nil, repeats: false)
        RunLoop.main.add(stop, forMode: .common)
        RunLoop.main.add(stop, forMode: .modalPanel)
        if qa.open != nil {
            let start = Timer(timeInterval: 1.5, target: self, selector: #selector(openQAUI), userInfo: nil, repeats: false)
            RunLoop.main.add(start, forMode: .common)
        }
    }

    @objc private func openQAUI() {
        guard let kind = qa.open else { return }
        if kind == "menu" {
            if statusItem == nil { minimizeToMenuBar() }
            openStatusMenu()
        } else if kind == "credits-card" {
            showQACreditCards()
        } else if kind == "credits-update" {
            if let provider = CreditSamples.providers().first { showCreditBalanceUpdate(provider) }
        } else {
            let tab: SettingsTab
            switch kind {
            case "settings-general": tab = .general
            case "settings-menubar": tab = .menuBar
            case "settings-layout": tab = .layout
            case _ where qa.usesAccountFixtures: tab = .accounts
            case "settings-claude-apps", "settings-claude-apps-empty", "add-claude-app", "edit-claude-app", "add-claude-app-progress", "claude-app-permissions": tab = .claudeApps
            case "settings-about": tab = .about
            default: return
            }
            model.claudeApps.configureQA(target: kind)
            model.qaShowHiddenAccounts = kind == "settings-accounts-hidden"
            model.qaSelectedAccountID = kind == "settings-accounts-selected" ? model.visibleAccounts.dropFirst().first?.id : nil
            showSettings(tab: tab)
            if kind == "api-credit-remove-alert" { model.removingCredit = model.credits.last }
            if ["add-account", "add-account-claude"].contains(kind) { model.accountSheet = .add(.claude) }
            if kind == "add-account-codex" { model.accountSheet = .add(.codex) }
            if kind == "add-account-gemini" { model.accountSheet = .add(.gemini) }
            if kind.hasPrefix("signin-") { model.accountSheet = .sample(kind) }
            if kind == "other-macs" { model.accountSheet = .hosts }
            if kind == "remove-account" { model.removal = model.visibleAccounts.first { $0.id == "team" } }
            if kind == "add-credit" || kind == "add-api-credit" { model.accountSheet = .credit }
            if ["add-claude-app", "add-claude-app-progress"].contains(kind) { model.claudeApps.showAddSheet = true }
            if kind == "edit-claude-app" { model.claudeApps.editing = model.claudeApps.profiles.first }
            if kind == "account-shortname" { model.shortNameAccountID = model.visibleAccounts.first?.id }
            let ready = Timer(timeInterval: 0.25, target: self, selector: #selector(announceQAReady), userInfo: nil, repeats: true)
            qaReadinessTimer = ready
            RunLoop.main.add(ready, forMode: .common)
        }
    }

    @objc func announceQAReady() {
        guard qa.enabled, !qaReadySent, let kind = qa.open else { return }
        let visible: Bool
        switch kind {
        case "menu":
            visible = trackingMenu != nil
            if let menu = trackingMenu {
                let count = menu.items.filter { $0.isEnabled && !$0.isHidden && !$0.isSeparatorItem && !$0.isAlternate }.count
                FileHandle.standardOutput.write(Data("QA-MENU selectable \(count)\n".utf8))
            }
        case "credits-card", "credits-update", "account-shortname": visible = qaWindow?.isVisible == true
        case _ where QAOptions.accountSheets.contains(kind): visible = settingsController?.window?.attachedSheet?.isVisible == true
        case "add-account-claude", "add-account-codex", "add-account-gemini", "add-credit", "add-api-credit", "api-credit-remove-alert", "add-claude-app", "edit-claude-app", "add-claude-app-progress", "claude-app-permissions": visible = settingsController?.window?.attachedSheet?.isVisible == true
        default: visible = settingsController?.window?.isVisible == true
        }
        guard visible else { return }
        let settingsWindow = settingsController?.window
        let snapshotWindow = qaWindow ?? settingsWindow?.attachedSheet ?? settingsWindow
        // Settings resize to their intrinsic content. Let two layout passes settle
        // before recording dimensions; never accept a placeholder host height.
        if settingsWindow != nil, let view = snapshotWindow?.contentView {
            guard settingsController?.measuredContentHeight != nil else { return }
            view.layoutSubtreeIfNeeded()
            if qaSnapshotSize != view.bounds.size {
                qaSnapshotSize = view.bounds.size
                qaSnapshotStableSince = Date()
                return
            }
            guard let since = qaSnapshotStableSince, Date().timeIntervalSince(since) >= 0.5 else { return }
        }
        qaReadySent = true
        qaReadinessTimer?.invalidate()
        qaReadinessTimer = nil
        // Screen capture needs a TCC grant; render the QA window offscreen instead.
        if let path = ProcessInfo.processInfo.environment["CLAUDE_USAGE_QA_SNAPSHOT"],
           let view = snapshotWindow?.contentView {
            view.layoutSubtreeIfNeeded()
            // Fixed 2× output makes point measurements independent of the display.
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(ceil(view.bounds.width * 2)),
                                         pixelsHigh: Int(ceil(view.bounds.height * 2)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                let allowsScrolling = kind.hasPrefix("settings-") &&
                    (settingsController?.measuredContentHeight ?? 0) > (settingsController?.maximumContentHeight ?? .infinity)
                let overflow = qaOverflowCount(in: view, allowsOuterScrolling: allowsScrolling)
                FileHandle.standardOutput.write(Data("QA-OVERFLOW \(kind) \(overflow)\n".utf8))
                let size = "QA-SIZE \(kind) \(view.bounds.width) \(view.bounds.height) 2\n"
                FileHandle.standardOutput.write(Data(size.utf8))
                if kind.hasPrefix("settings-"), let height = settingsController?.measuredContentHeight {
                    FileHandle.standardOutput.write(Data("QA-CONTENT \(kind) \(height)\n".utf8))
                    if let maximum = settingsController?.maximumContentHeight {
                        FileHandle.standardOutput.write(Data("QA-MAX-CONTENT \(kind) \(maximum)\n".utf8))
                    }
                    if let viewport = settingsController?.viewportHeight {
                        FileHandle.standardOutput.write(Data("QA-VIEWPORT \(kind) \(viewport)\n".utf8))
                    }
                }
                if kind.hasPrefix("settings-accounts") {
                    let usage = model.visibleAccounts
                    let credits = model.credits
                    var counts = [usage.count]
                    for provider in [Provider.claude, .codex, .gemini] {
                        counts.append(usage.filter { $0.provider == provider }.count)
                    }
                    counts.append(credits.count)
                    for provider in ["anthropic", "openai"] {
                        counts.append(credits.filter { $0.providerType == provider }.count)
                    }
                    counts.append(credits.filter { model.hasAdminKey(for: $0) }.count)
                    counts.append(model.hiddenAccounts.count)
                    counts.append(model.creditSnapshot.archived.count)
                    FileHandle.standardOutput.write(Data("QA-ACCOUNTS \(kind) \(counts.map(String.init).joined(separator: " "))\n".utf8))
                }
            }
        }
        // Write directly to the stdout file descriptor, without a stdio buffer.
        // QA-READY is a machine protocol; operational diagnostics use os.Logger.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        FileHandle.standardOutput.write(Data("QA-VERSION \(version) \(build)\n".utf8))
        let line = "QA-READY \(ProcessInfo.processInfo.processIdentifier) \(kind)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    /// Only the outer form may scroll, and only after reaching the screen cap.
    /// Inner overflow, horizontal overflow, and an ancestor clipping the viewport
    /// always fail, even when the window's numeric dimensions appear correct.
    private func qaOverflowCount(in view: NSView, allowsOuterScrolling: Bool, insideScroll: Bool = false) -> Int {
        guard !view.isHidden else { return 0 }
        var count = 0
        let scroll = view as? NSScrollView
        if let scroll, let document = scroll.documentView {
            let viewport = scroll.contentView
            if document.bounds.width > viewport.bounds.width + 1 { count += 1 }
            if viewport.visibleRect.height + 1 < viewport.bounds.height { count += 1 }
            if document.bounds.height > viewport.bounds.height + 1 {
                let atScreenCap = viewport.bounds.height + 1 >= (settingsController?.maximumContentHeight ?? .infinity)
                if insideScroll || !allowsOuterScrolling || !atScreenCap || !scroll.hasVerticalScroller { count += 1 }
            }
        }
        return count + view.subviews.reduce(0) {
            $0 + qaOverflowCount(in: $1, allowsOuterScrolling: allowsOuterScrolling,
                                 insideScroll: insideScroll || scroll != nil)
        }
    }

    @objc private func finishQA() {
        if NSApp.modalWindow != nil { NSApp.abortModal() }
        trackingMenu?.cancelTracking()
        statusItem?.menu?.cancelTracking()
        for window in NSApp.windows { window.close() }
        NSApp.terminate(nil)
    }

    private func showQACreditCards() {
        let now = Date()
        let rows = CreditSamples.providers(now: now).map { provider in
            CreditRowPresentation(provider, updatedAt: now, now: now, checker: CreditSamples.checker(now: now))
        }
        let cards = rows.map { CreditCardView(presentation: $0.card, warning: $0.warning) }
        let height = cards.reduce(CGFloat(12)) { $0 + $1.frame.height + 30 }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 308, height: height))
        var y = height - 12
        for (row, card) in zip(rows, cards) {
            y -= 18
            let label = NSTextField(labelWithString: row.provider.label)
            label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            label.frame = NSRect(x: 28, y: y, width: 252, height: 18)
            content.addSubview(label)
            y -= card.frame.height
            card.setFrameOrigin(NSPoint(x: 14, y: y))
            content.addSubview(card)
            y -= 12
        }
        let window = NSWindow(contentRect: content.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "API credits")
        window.isReleasedWhenClosed = false
        window.contentView = content
        qaWindow = window
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let ready = Timer(timeInterval: 0.15, target: self, selector: #selector(announceQAReady), userInfo: nil, repeats: false)
        RunLoop.main.add(ready, forMode: .common)
    }
}

/// Reports the actual SwiftUI popover window so QA snapshots include its content.
@MainActor
struct QAWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? WindowView)?.onWindow = onWindow
    }

    private final class WindowView: NSView {
        var onWindow: (NSWindow) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
