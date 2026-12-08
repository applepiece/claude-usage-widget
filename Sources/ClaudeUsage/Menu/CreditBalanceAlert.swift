import Cocoa
import UsageKit
import os

/// Live validation keeps invalid input in the alert using its native Save button.
@MainActor
final class CreditBalanceAlert: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    private let provider: CreditProvider
    private let initialExpiry: Date
    private let balanceField = NSTextField()
    private let expiryPicker = NSDatePicker()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    init(provider: CreditProvider, now: Date = Date()) {
        self.provider = provider
        initialExpiry = CreditBalanceUpdate.initialExpiry(for: provider, now: now)
        super.init()
        alert.messageText = String(localized: "Update \(provider.label)")
        alert.informativeText = String(localized: "Open the billing console and type the available balance it shows.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let save = alert.buttons[0]
        save.keyEquivalent = "\r"
        alert.window.defaultButtonCell = save.cell as? NSButtonCell
        alert.buttons[1].keyEquivalent = "\u{1b}"

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 218))
        let console = NSButton(title: String(localized: "Open Billing Console"),
                               target: self, action: #selector(openConsole))
        console.isBordered = false
        console.alignment = .left
        console.attributedTitle = NSAttributedString(string: console.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        console.frame = NSRect(x: 0, y: 190, width: 300, height: 22)
        console.isEnabled = provider.consoleURL != nil
        accessory.addSubview(console)

        let balanceTitle = String(localized: "Available balance (USD)")
        let balanceLabel = NSTextField(labelWithString: balanceTitle)
        balanceLabel.frame = NSRect(x: 0, y: 162, width: 300, height: 18)
        accessory.addSubview(balanceLabel)
        let remaining = provider.remaining.flatMap { $0.isFinite ? $0 : nil } ?? 0
        balanceField.stringValue = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), remaining)
        balanceField.frame = NSRect(x: 0, y: 130, width: 300, height: 24)
        balanceField.setAccessibilityLabel(balanceTitle)
        balanceField.delegate = self
        accessory.addSubview(balanceField)

        let expiryTitle = String(localized: "Current grant expires")
        let expiryLabel = NSTextField(labelWithString: expiryTitle)
        expiryLabel.frame = NSRect(x: 0, y: 98, width: 300, height: 18)
        accessory.addSubview(expiryLabel)
        expiryPicker.datePickerStyle = .textFieldAndStepper
        expiryPicker.datePickerElements = [.yearMonthDay]
        expiryPicker.datePickerMode = .single
        expiryPicker.calendar = Calendar(identifier: .gregorian)
        expiryPicker.timeZone = .current
        expiryPicker.dateValue = initialExpiry
        expiryPicker.frame = NSRect(x: 0, y: 66, width: 200, height: 24)
        expiryPicker.setAccessibilityLabel(expiryTitle)
        accessory.addSubview(expiryPicker)

        errorLabel.font = NSFont.systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.frame = NSRect(x: 0, y: 4, width: 300, height: 44)
        errorLabel.isHidden = true
        accessory.addSubview(errorLabel)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = balanceField
        console.nextKeyView = balanceField
        balanceField.nextKeyView = expiryPicker
        expiryPicker.nextKeyView = save
        validateBalance()
    }

    func run() -> CreditBalanceUpdate? {
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            // Commit an in-progress date-field edit before comparing calendar days.
            guard alert.window.makeFirstResponder(nil) else { continue }
            if let request = CreditBalanceUpdate(id: provider.id, balanceText: balanceField.stringValue,
                                                 expiry: expiryPicker.dateValue, initialExpiry: initialExpiry) {
                return request
            }
            validateBalance()
        }
        return nil
    }

    func controlTextDidChange(_ notification: Notification) {
        validateBalance()
    }

    private func validateBalance() {
        let valid = CreditBalanceUpdate.balance(from: balanceField.stringValue) != nil
        alert.buttons[0].isEnabled = valid
        errorLabel.stringValue = valid ? "" : String(localized: "Enter a number from 0 to 100000.")
        errorLabel.isHidden = valid
        balanceField.setAccessibilityHelp(valid ? nil : errorLabel.stringValue)
    }

    @objc private func openConsole() {
        guard let url = provider.consoleURL else { return }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
extension AppDelegate {
    @objc func updateCreditsBalance(_ sender: NSMenuItem) {
        guard let provider = sender.representedObject as? CreditProvider else { return }
        showCreditBalanceUpdate(provider)
    }

    func showCreditBalanceUpdate(_ provider: CreditProvider) {
        let dialog = CreditBalanceAlert(provider: provider)
        if qa.enabled, qa.open == "credits-update" {
            qaWindow = dialog.alert.window
            let ready = Timer(timeInterval: 0.15, target: self, selector: #selector(announceQAReady), userInfo: nil, repeats: false)
            RunLoop.main.add(ready, forMode: .common)
            RunLoop.main.add(ready, forMode: .modalPanel)
        }
        guard let update = dialog.run() else { return }
        if qa.enabled {
            Logger(subsystem: "com.heng.claude-usage-widget", category: "QA")
                .info("QA credit balance save skipped; no POST sent")
            return
        }
        Task {
            switch await client.post(update) {
            case .success:
                refreshCredits(force: true)
            case let .failure(message):
                let alert = NSAlert()
                alert.messageText = String(localized: "Could not update balance")
                alert.informativeText = message
                alert.alertStyle = .warning
                alert.addButton(withTitle: String(localized: "OK"))
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }
}
