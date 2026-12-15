import Cocoa
import SwiftUI

enum SettingsTab: Int, CaseIterable {
    case general, menuBar, layout, accounts, claudeApps, about

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .menuBar: String(localized: "Menu Bar")
        case .layout: String(localized: "Layout")
        case .accounts: String(localized: "Accounts")
        case .claudeApps: String(localized: "Claude Apps")
        case .about: String(localized: "About")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .layout: "slider.horizontal.3"
        case .accounts: "person.2"
        case .claudeApps: "app.badge"
        case .about: "info.circle"
        }
    }
}

@MainActor
private final class SettingsTabsController: NSTabViewController {
    var selectionChanged: ((SettingsTab) -> Void)?
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard let tab = SettingsTab(rawValue: selectedTabViewItemIndex) else { return }
        selectionChanged?(tab)
    }
}

/// Measure the intrinsic form height, including its margins. QA separately checks
/// native scroll-document extents so a clipped form cannot pass on window size alone.
struct SettingsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let tabs = SettingsTabsController()
    private var heights: [SettingsTab: CGFloat] = [:]
    private var firstOpen = true
    private var restoredPosition = false
    private var centerAfterFirstMeasurement = false
    private var selected: SettingsTab = .general

    var measuredContentHeight: CGFloat? { heights[selected] }
    var viewportHeight: CGFloat? {
        tabs.tabViewItems[selected.rawValue].viewController?.view.bounds.height
    }
    var maximumContentHeight: CGFloat {
        guard let window else { return 820 }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let chrome = window.frame.height - window.contentLayoutRect.height
        return max(1, (visible?.height ?? 900) - chrome - 80)
    }

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsGeometry.width, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = SettingsTab.general.title
        super.init(window: window)
        window.delegate = self
        if !model.isQA {
            restoredPosition = window.setFrameUsingName("ClaudeUsage.Settings")
            window.setFrameAutosaveName("ClaudeUsage.Settings")
        }
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for tab in SettingsTab.allCases {
            let content = SettingsContent(tab: tab, model: model)
                .defaultAppStorage(model.preferences.defaults)
                .frame(width: SettingsGeometry.width)
                .onPreferenceChange(SettingsHeightKey.self) { [weak self] height in
                    guard height.isFinite else { return }
                    Task { @MainActor [weak self] in self?.contentMeasured(height, tab: tab) }
                }
            let host = NSHostingController(rootView: content)
            // The window controls sizing; each page reports its intrinsic form height.
            host.sizingOptions = []
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = tab == .claudeApps ? ClaudeAppIcon.chromeImage("\u{ea42}") :
                NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        tabs.selectionChanged = { [weak self] tab in self?.select(tab) }
        window.contentViewController = tabs
    }

    required init?(coder: NSCoder) { nil }

    func windowDidChangeScreen(_ notification: Notification) { resize(animated: false) }

    func show(tab: SettingsTab? = nil) {
        guard let window else { return }
        let tab = tab ?? selected
        tabs.selectedTabViewItemIndex = tab.rawValue
        select(tab)
        if firstOpen {
            if !restoredPosition {
                window.center()
                centerAfterFirstMeasurement = heights[tab] == nil
            }
            firstOpen = false
        }
        if model.isQA { window.orderFrontRegardless() }
        else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func contentMeasured(_ height: CGFloat, tab: SettingsTab) {
        guard height > 0 else { return }
        let desired = ceil(height)
        guard abs((heights[tab] ?? 0) - desired) > 0.5 else { return }
        heights[tab] = desired
        if selected == tab {
            resize(animated: window?.isVisible == true)
            if centerAfterFirstMeasurement {
                window?.center()
                centerAfterFirstMeasurement = false
            }
        }
    }

    private func select(_ tab: SettingsTab) {
        selected = tab
        window?.title = tab.title
        resize(animated: window?.isVisible == true)
    }

    private func resize(animated: Bool) {
        guard let window else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let chrome = window.frame.height - window.contentLayoutRect.height
        let height = min(heights[selected] ?? 360, maximumContentHeight)
        // Include the toolbar above the consistently wide page and preserve
        // the window's top edge while animating between tabs.
        var frame = window.frame
        let newHeight = height + chrome
        frame.origin.y += frame.height - newHeight
        frame.size = NSSize(width: SettingsGeometry.width, height: newHeight)
        if let visible {
            frame.origin.y = max(visible.minY, min(frame.origin.y, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true,
                        animate: animated && !model.isQA && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}
