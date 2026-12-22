import Cocoa
import UsageKit

@MainActor
extension AppDelegate: NSMenuDelegate {
    func action(_ title: String, _ selector: Selector, value: Any? = nil,
                checked: Bool = false, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.representedObject = value
        item.state = checked ? .on : .off
        return item
    }

    func buildMenu(now: Date = Date()) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = 300
        menu.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        if let appearance = qa.requestedAppearance { menu.appearance = appearance }
        menu.delegate = self
        for item in UsageMenuViews.items(account: model.primary, now: now) { menu.addItem(item) }
        let accountAnchor = NSMenuItem.separator()
        accountAnchor.identifier = NSUserInterfaceItemIdentifier("accounts.anchor")
        menu.addItem(accountAnchor)
        updateAccountMenu(in: menu, now: now)
        let widget = action(String(localized: "Show Widget"), #selector(toggleWidget), checked: model.widgetVisible)
        widget.identifier = NSUserInterfaceItemIdentifier("widget")
        menu.addItem(widget)
        addClaudeAppsMenu(to: menu, before: widget)
        updateCreditsMenu(in: menu, now: now)
        let refresh = action(model.refreshing ? String(localized: "Refreshing…") : String(localized: "Refresh"),
                             #selector(refreshNow), key: "r")
        refresh.identifier = NSUserInterfaceItemIdentifier("refresh")
        refresh.isEnabled = !model.refreshing
        menu.addItem(refresh)
        menu.addItem(action(String(localized: "Settings…"), #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(action(String(localized: "Quit"), #selector(quit), key: "q"))
        return menu
    }

    private func addClaudeAppsMenu(to parent: NSMenu, before widget: NSMenuItem) {
        let apps = model.claudeApps
        let rows = apps.rows.filter { $0.isMain || $0.profile != nil }
        let title = String(localized: "Claude Apps")
        let count = String(localized: "\(rows.filter(\.running).count) running")
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.identifier = NSUserInterfaceItemIdentifier("claudeApps.header")
        header.badge = NSMenuItemBadge(string: count)
        header.setAccessibilityLabel(title + ", " + count)
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        header.submenu = menu
        parent.insertItem(header, at: parent.index(of: widget))
        parent.insertItem(.separator(), at: parent.index(of: widget))
        for row in rows {
            let item = action(row.name, #selector(openClaudeApp(_:)), value: row.id)
            item.identifier = NSUserInterfaceItemIdentifier("claudeApps." + row.id)
            if let original = apps.icons[row.id], let icon = original.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            let title = NSMutableAttributedString(string: row.name)
            if row.running {
                title.append(NSAttributedString(string: "  ●", attributes: [.foregroundColor: NSColor.systemGreen,
                                                                           .font: NSFont.systemFont(ofSize: 9)]))
            }
            item.attributedTitle = title
            item.setAccessibilityLabel(row.name + " · " + (row.running ? String(localized: "Running") : String(localized: "Not running")))
            menu.addItem(item)
        }
        if !rows.isEmpty { menu.addItem(.separator()) }
        menu.addItem(action(String(localized: "Manage Claude Apps…"), #selector(manageClaudeApps)))
    }

    @objc private func openClaudeApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let row = model.claudeApps.rows.first(where: { $0.id == id }) else { return }
        Task {
            await model.claudeApps.open(row.profile)
            if model.claudeApps.error != nil { showSettings(tab: .claudeApps) }
        }
    }

    @objc private func manageClaudeApps() { showSettings(tab: .claudeApps) }

    func updateAccountMenu(in menu: NSMenu, now: Date = Date(), force: Bool = false) {
        if !force, trackingMenu === menu,
           let caption = menu.items.first(where: { $0.identifier?.rawValue == "accounts.row.caption" }),
           let state = caption.representedObject as? AccountMenuState, state == preferences.accountMenuState {
            return
        }
        for item in menu.items where item.identifier?.rawValue.hasPrefix("accounts.row.") == true {
            menu.removeItem(item)
        }
        guard let anchor = menu.items.first(where: { $0.identifier?.rawValue == "accounts.anchor" }) else { return }
        let slots = preferences.barSlots
        var index = menu.index(of: anchor) + 1
        func insert(_ item: NSMenuItem, id: String) {
            item.identifier = NSUserInterfaceItemIdentifier("accounts.row." + id)
            menu.insertItem(item, at: index)
            index += 1
        }
        defer {
            insert(action(String(localized: "Add Account…"), #selector(addAccount)), id: "add")
            insert(.separator(), id: "separator")
        }
        guard model.visibleAccounts.count >= 2 || model.visibleAccounts.first?.state == .tokenRejected else { return }
        let caption = NSMenuItem(title: String(localized: "Usage bars"), action: nil, keyEquivalent: "")
        caption.isEnabled = false
        caption.attributedTitle = AccountMenuTitle.caption(slots: slots)
        caption.representedObject = preferences.accountMenuState
        caption.setAccessibilityLabel(slots.map(\.title).joined(separator: ", "))
        insert(caption, id: "caption")
        let ordered = accountsByProvider(model.visibleAccounts)
        for account in ordered {
            let selector = account.state == .tokenRejected ? #selector(repairAccount(_:)) : #selector(makePrimary(_:))
            let item = action(account.label, selector, value: account.id,
                              checked: account.id == model.primary?.id)
            item.attributedTitle = AccountMenuTitle.make(account, slots: slots)
            let isSecondary = account.id == model.secondary?.id
            var detail = MenuFormatting.accountTooltip(account, now: now, slots: slots, weekdayLocale: MenuMetrics.locale)
            if isSecondary {
                item.state = .mixed
                if let symbol = NSImage(systemSymbolName: "2.circle", accessibilityDescription: String(localized: "Secondary account"))?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)) {
                    symbol.isTemplate = true
                    symbol.size = NSSize(width: 12, height: 12)
                    item.mixedStateImage = symbol
                }
                detail += " · " + String(localized: "Secondary account")
            }
            if account.state == .tokenRejected {
                detail = [account.providerName, account.label, String(localized: "Sign In Again…")].joined(separator: ", ")
            }
            item.toolTip = detail
            item.setAccessibilityLabel(detail)
            item.setAccessibilityHelp(detail)
            insert(item, id: account.id)
            let alternateTitle = isSecondary
                ? String(localized: "Stop Using \(account.label) as Secondary")
                : String(localized: "Use \(account.label) as Secondary")
            let alternate = action(alternateTitle, #selector(makeSecondary(_:)), value: isSecondary ? "none" : account.id)
            alternate.attributedTitle = AccountMenuTitle.alternate(alternateTitle)
            alternate.toolTip = alternateTitle + " · " + detail
            alternate.setAccessibilityLabel(alternateTitle + " · " + detail)
            alternate.isAlternate = true
            alternate.keyEquivalentModifierMask = .option
            alternate.isEnabled = account.id != model.primary?.id
            insert(alternate, id: "alternate." + account.id)
        }
    }

    @objc private func showCreditAccounts() { showSettings(tab: .accounts) }

    @objc private func addAccount() {
        showSettings(tab: .accounts)
        if model.accountSheet == nil { model.accountSheet = .add(.claude) }
    }

    @objc private func repairAccount(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let account = model.visibleAccounts.first(where: { $0.id == id }) else { return }
        showSettings(tab: .accounts)
        if model.accountSheet == nil { model.signInAgain(account) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        trackingMenu = menu
        refreshCredits()
        if qa.enabled, qa.open == "menu", !qaReadySent {
            // Common mode runs after AppKit has laid out and displayed the tracking menu.
            let timer = Timer(timeInterval: 0.15, target: self, selector: #selector(announceQAReady), userInfo: nil, repeats: false)
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if trackingMenu === menu { trackingMenu = nil }
    }

    func updateCreditsMenu(in menu: NSMenu, now: Date = Date()) {
        let currentHeader = menu.items.first { $0.identifier?.rawValue == "credits.header" }
        let currentStructure = currentHeader?.representedObject as? CreditMenuStructure
        // A display-mode change takes effect on the next open, preserving the tracked submenu.
        let display = trackingMenu === menu ? (currentStructure?.display ?? preferences.creditsDisplay) : preferences.creditsDisplay
        let presentation = CreditsMenuPresentation(providers: model.credits, display: display,
                                                  updatedAt: model.creditsUpdatedAt, now: now,
                                                  checker: model.creditSnapshot.checker,
                                                  warnDays: preferences.creditsWarnDays, locale: MenuMetrics.locale)
        let amountColumnWidth = CreditMenuTitle.amountColumnWidth(presentation)
        if let header = currentHeader, currentStructure == presentation.structure {
            updateCreditHeader(header, presentation: presentation)
            let providerMenu = presentation.display == .total ? header.submenu : menu
            for row in presentation.rows {
                if let item = providerMenu?.items.first(where: { $0.identifier?.rawValue == "credits.provider." + row.provider.id }) {
                    updateCreditProviderItem(item, row: row, amountColumnWidth: amountColumnWidth)
                }
            }
            if let warning = menu.items.first(where: { $0.identifier?.rawValue == "credits.warning" }) {
                updateCreditWarning(warning, title: presentation.warning)
            }
            return
        }
        for item in menu.items where item.identifier?.rawValue.hasPrefix("credits.") == true {
            menu.removeItem(item)
        }
        guard presentation.showsSection,
              let apps = menu.items.first(where: { $0.identifier?.rawValue == "claudeApps.header" }) else { return }
        var index = menu.index(of: apps)
        func insert(_ item: NSMenuItem, id: String) {
            item.identifier = NSUserInterfaceItemIdentifier("credits." + id)
            menu.insertItem(item, at: index)
            index += 1
        }
        let header = NSMenuItem(title: String(localized: "API credits"), action: nil, keyEquivalent: "")
        updateCreditHeader(header, presentation: presentation)
        if presentation.display == .total {
            let providers = NSMenu(title: header.title)
            providers.autoenablesItems = false
            for row in presentation.rows {
                providers.addItem(creditProviderItem(row, amountColumnWidth: amountColumnWidth))
            }
            header.submenu = providers
        }
        insert(header, id: "header")
        for row in presentation.mainRows {
            insert(creditProviderItem(row, amountColumnWidth: amountColumnWidth), id: "provider." + row.provider.id)
        }
        // Keep this item even when hidden so a new warning cannot reset native menu tracking.
        let warning = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        updateCreditWarning(warning, title: presentation.warning)
        insert(warning, id: "warning")
    }

    private func updateCreditHeader(_ item: NSMenuItem, presentation: CreditsMenuPresentation) {
        let opensSubmenu = presentation.display == .total
        item.isEnabled = opensSubmenu
        item.badge = opensSubmenu ? NSMenuItemBadge(string: presentation.totalAmount) : nil
        item.attributedTitle = opensSubmenu ? nil : CreditMenuTitle.header(total: presentation.totalAmount)
        item.setAccessibilityLabel(item.title + " · " + presentation.totalAmount)
        item.representedObject = presentation.structure
    }

    private func updateCreditWarning(_ item: NSMenuItem, title: String?) {
        item.title = title ?? ""
        // Enabled: a disabled row fades below readable contrast in light mode.
        item.target = self
        item.action = #selector(showCreditAccounts)
        item.isHidden = title == nil
        item.attributedTitle = title.map(CreditMenuTitle.warning)
        item.setAccessibilityLabel(title)
    }

    private func creditProviderItem(_ row: CreditRowPresentation, amountColumnWidth: CGFloat) -> NSMenuItem {
        let item = NSMenuItem(title: row.shortLabel, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("credits.provider." + row.provider.id)
        updateCreditProviderItem(item, row: row, amountColumnWidth: amountColumnWidth)
        return item
    }

    private func updateCreditProviderItem(_ item: NSMenuItem, row: CreditRowPresentation, amountColumnWidth: CGFloat) {
        let provider = row.provider
        item.title = row.shortLabel
        item.attributedTitle = CreditMenuTitle.make(provider, row: row, amountColumnWidth: amountColumnWidth)
        // No tooltip: this row opens a submenu card on hover, and a tooltip would cover it.
        item.toolTip = nil
        item.setAccessibilityLabel(row.accessibilityLabel)
        item.setAccessibilityHelp(provider.note)
        let submenu = item.submenu ?? NSMenu(title: row.shortLabel)
        if item.submenu == nil { item.submenu = submenu }
        submenu.title = row.shortLabel
        submenu.autoenablesItems = false
        func stableItem(_ id: String, title: String = "", selector: Selector? = nil) -> NSMenuItem {
            let identifier = NSUserInterfaceItemIdentifier(id)
            let child: NSMenuItem
            if let existing = submenu.items.first(where: { $0.identifier == identifier }) {
                child = existing
            } else {
                child = NSMenuItem(title: title, action: selector, keyEquivalent: "")
                child.identifier = identifier
                child.target = self
                submenu.addItem(child)
            }
            child.title = title
            return child
        }
        let card = stableItem("credits.card")
        card.isEnabled = false
        if let view = card.view as? CreditCardView {
            view.update(presentation: row.card, warning: row.warning)
        } else {
            card.view = CreditCardView(presentation: row.card, warning: row.warning)
        }
        if !submenu.items.contains(where: \.isSeparatorItem) {
            submenu.addItem(.separator())
        }
        let update = stableItem("credits.update", title: String(localized: "Update Balance…"),
                                selector: #selector(updateCreditsBalance(_:)))
        update.representedObject = provider
        update.isEnabled = true
        let console = stableItem("credits.console", title: String(localized: "Open Billing Console"),
                                 selector: #selector(openCreditsConsole(_:)))
        console.representedObject = provider.console
        console.isEnabled = provider.consoleURL != nil
        let disclosure = stableItem("credits.details", title: String(localized: "Details"))
        disclosure.isEnabled = true
        let details = disclosure.submenu ?? NSMenu(title: disclosure.title)
        if disclosure.submenu == nil { disclosure.submenu = details }
        details.autoenablesItems = false
        let detailIDs = Set(row.detailItems.indices.map { "credits.detail." + String($0) })
        for detail in details.items {
            if let id = detail.identifier?.rawValue, !detailIDs.contains(id) {
                details.removeItem(detail)
            }
        }
        for (index, title) in row.detailItems.enumerated() {
            let id = NSUserInterfaceItemIdentifier("credits.detail." + String(index))
            if let detail = details.items.first(where: { $0.identifier == id }) {
                detail.title = title
            } else {
                let detail = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                detail.identifier = id
                detail.isEnabled = false
                details.insertItem(detail, at: index)
            }
        }
    }

    @objc func openCreditsConsole(_ sender: NSMenuItem) {
        guard !qa.enabled, let url = CreditFormatting.consoleURL(sender.representedObject as? String) else { return }
        NSWorkspace.shared.open(url)
    }

    func updateRefreshMenuItem() {
        guard let item = trackingMenu?.items.first(where: { $0.identifier?.rawValue == "refresh" }) else { return }
        item.attributedTitle = nil
        item.title = model.refreshing ? String(localized: "Refreshing…") : String(localized: "Refresh")
        item.isEnabled = !model.refreshing
    }

    @objc func makePrimary(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model.makePrimary(id)
        updateUI(persistWidgetResize: true)
    }
    @objc func makeSecondary(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        model.setSecondary(id)
        updateUI(persistWidgetResize: true)
    }
    @objc func toggleWidget() { model.setWidgetVisible(!model.widgetVisible) }
    @objc func openSettings() { showSettings() }

    func showSettings(tab: SettingsTab? = nil) {
        if settingsController == nil { settingsController = SettingsWindowController(model: model) }
        settingsController?.show(tab: tab)
    }

    func installApplicationMenu() {
        let main = NSMenu()
        let application = NSMenuItem()
        let actions = NSMenu()
        actions.addItem(action(String(localized: "Settings…"), #selector(openSettings), key: ","))
        actions.addItem(action(String(localized: "Refresh"), #selector(refreshNow), key: "r"))
        actions.addItem(.separator())
        actions.addItem(action(String(localized: "Quit Claude Usage"), #selector(quit), key: "q"))
        application.submenu = actions
        main.addItem(application)
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        let window = NSMenuItem()
        window.title = String(localized: "Window")
        let windows = NSMenu(title: String(localized: "Window"))
        windows.addItem(NSMenuItem(title: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.submenu = windows
        main.addItem(window)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }
}
