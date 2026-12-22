import Cocoa
import UsageKit

// Development-only offscreen rendering. No window, panel, status item, app
// launch callback, login registration or network request is created here.
@MainActor
func sampleAccounts(now: Date = Date(), longNames: Bool = false) -> [UsageAccount] {
    func limit(_ value: Double, hours: Double, kind: String? = nil, model: String? = nil,
               status: String? = nil) -> LimitInfo {
        LimitInfo(utilization: value, resetsAt: UsageFormatting.iso.string(from: now.addingTimeInterval(hours * 3600)),
                  kind: kind, scope: model.map { LimitScope(model: LimitModel(displayName: $0)) }, status: status)
    }
    return [
        UsageAccount(id: "personal", label: "personal", email: "personal@example.invalid", plan: "max",
                     source: "keychain", machineLogin: true, sevenDay: limit(47, hours: 96),
                     fetchedAt: now.timeIntervalSince1970, provider: .claude),
        UsageAccount(id: "work", label: longNames ? "Workspace with a deliberately long display name" : "work",
                     email: "work@example.invalid", plan: "max",
                     fiveHour: limit(0, hours: 5), sevenDay: limit(37, hours: 120),
                     fetchedAt: now.timeIntervalSince1970, provider: .claude),
        UsageAccount(id: "team", label: longNames ? "บัญชีตัวอย่างสำหรับตรวจชื่อภาษาไทยที่ยาวเป็นพิเศษ" : "team",
                     email: "team@example.invalid", plan: "team",
                     fiveHour: limit(4, hours: 4), sevenDay: limit(100, hours: 48),
                     fetchedAt: now.timeIntervalSince1970, provider: .claude),
        UsageAccount(id: "research", label: "research", plan: "pro",
                     fiveHour: limit(100, hours: 4, status: "rejected"),
                     sevenDay: limit(41, hours: 72, status: "rejected"), limits: [
                        limit(100, hours: 4, kind: "session", status: "rejected"),
                        limit(41, hours: 72, kind: "weekly_all", status: "rejected"),
                        limit(41, hours: 72, kind: "weekly_scoped", model: "Fable"),
                        limit(63, hours: 72, kind: "weekly_scoped", model: "Opus"),
                        LimitInfo(kind: "extra_usage", percent: 12),
                     ],
                     fetchedAt: now.timeIntervalSince1970, provider: .claude),
        UsageAccount(id: "codex-work", label: "workspace", email: "workspace@example.invalid", plan: "pro lite",
                     source: "codex", sevenDay: limit(12, hours: 96), fetchedAt: now.timeIntervalSince1970,
                     provider: .codex, asOf: now.timeIntervalSince1970 - 120, quotaSource: "live"),
        UsageAccount(id: "codex-personal", label: "learning", email: "learning@example.invalid", plan: "edu",
                     source: "codex", fiveHour: limit(1, hours: 4), sevenDay: limit(0, hours: 168),
                     fetchedAt: now.timeIntervalSince1970, provider: .codex,
                     asOf: now.timeIntervalSince1970, quotaSource: "live"),
        UsageAccount(id: "gemini-personal", label: "personal", source: "gemini",
                     fiveHour: limit(1, hours: 5), sevenDay: limit(1, hours: 168), limits: [
                        limit(1, hours: 5, kind: "session"),
                        limit(1, hours: 168, kind: "weekly_all"),
                        LimitInfo(kind: "weekly_scoped", group: "Claude and GPT models", percent: 0,
                                  scope: LimitScope(model: LimitModel(displayName: "Claude and GPT models"))),
                     ], fetchedAt: now.timeIntervalSince1970, expiresAt: "2026-12-19", provider: .gemini,
                     asOf: now.timeIntervalSince1970, quotaSource: "live"),
        UsageAccount(id: "gemini-work", label: "sandbox", source: "gemini",
                     fiveHour: limit(6, hours: 2), sevenDay: limit(4, hours: 96), provider: .gemini),
    ]
}

@MainActor
final class PreviewCanvas: NSView {
    var statusRows: [(String, StatusTitle)] = []
    var transparent = false
    override func draw(_ dirtyRect: NSRect) {
        if !transparent { NSColor.windowBackgroundColor.setFill(); bounds.fill() }
        for (index, row) in statusRows.enumerated() {
            let y = bounds.height - CGFloat(index + 1) * 32
            NSColor.controlBackgroundColor.setFill()
            NSRect(x: 0, y: y + 4, width: bounds.width, height: 24).fill()
            (row.0 as NSString).draw(at: NSPoint(x: 10, y: y + 8),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: 11),
                                                    .foregroundColor: NSColor.labelColor])
            StatusRenderer.drawPreview(row.1, in: NSRect(x: 220, y: y + 4,
                                                       width: StatusRenderer.previewSize(row.1).width, height: 24))
        }
    }
}

/// Approximates only native menu rows; the card uses its actual custom views.
@MainActor
private final class MenuPreviewRow: NSView {
    let item: NSMenuItem

    init(item: NSMenuItem, frame: NSRect) {
        self.item = item
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 13)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: item.isEnabled ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        let title = item.attributedTitle ?? NSAttributedString(string: item.title, attributes: attributes)
        title.draw(in: NSRect(x: MenuMetrics.leading, y: 4,
                              width: bounds.width - MenuMetrics.leading - MenuMetrics.trailing, height: bounds.height - 8))
        if item.state == .on {
            NSAttributedString(string: "✓", attributes: attributes).draw(at: NSPoint(x: 6, y: 4))
        } else if item.state == .mixed {
            item.mixedStateImage?.draw(in: NSRect(x: 6, y: 6, width: 12, height: 12))
        }
        if item.submenu != nil {
            NSAttributedString(string: "›", attributes: attributes)
                .draw(at: NSPoint(x: bounds.width - 14, y: 4))
        }
    }
}

@MainActor
func writePreview(_ canvas: NSView, path: String) -> Int32 {
    canvas.layoutSubtreeIfNeeded()
    guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return 1 }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
        canvas.displayIgnoringOpacity(canvas.bounds, in: context)
        @MainActor func children(_ parent: NSView) {
            for view in parent.subviews where !view.isHidden {
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: view.frame.minX, yBy: view.frame.minY)
                transform.concat()
                view.displayIgnoringOpacity(view.bounds, in: context)
                children(view)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        children(canvas)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { return 1 }
    do { try data.write(to: URL(fileURLWithPath: path)); return 0 } catch { return 1 }
}

@MainActor
func renderPreview(kind: String, path: String, dark: Bool, signedOut: Bool, two: Bool) -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    registerPixelFont()
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return 1 }
    guard let previewNow = parseISO("2026-11-20T03:00:00Z") else { return 1 }
    let samples = sampleAccounts(now: previewNow)
    let canvas: PreviewCanvas
    switch kind {
    case "--preview-statusbar":
        canvas = PreviewCanvas(frame: NSRect(x: 0, y: 0, width: 580, height: 16 * 32))
        let names = AccountShortNames.effective(in: samples, custom: [:])
        for mode in BarAccounts.allCases {
            for metric in BarMetric.allCases {
                let shown: [UsageAccount] = mode == .all ? samples : (mode == .primarySecondary ? [samples[0], samples[4]] : [samples[0]])
                let title = StatusTitle(accounts: shown, shortNames: names, metric: metric, numbers: true)
                canvas.statusRows.append((mode.rawValue + " · " + metric.rawValue, title))
            }
        }
        var error = samples[0]; error.state = .tokenRejected
        canvas.statusRows.append(("token rejected", StatusTitle(accounts: [error], shortNames: names)))
        var rejected = samples; rejected[4].state = .tokenRejected
        canvas.statusRows.append(("all · codex rejected", StatusTitle(accounts: rejected, shortNames: names)))
        canvas.statusRows.append(("six Thai characters", StatusTitle(
            accounts: [samples[0]], shortNames: ["personal": "กิขีคุฆูง่จ้"])))
        canvas.statusRows.append(("percentage off", StatusTitle(accounts: samples, numbers: false)))
    case "--preview-widget":
        let slots = UsageMetric.defaultSlots
        let rowHeight = CGFloat(UsageBarLayout.widgetHeight(count: slots.count))
        canvas = PreviewCanvas(frame: NSRect(x: 0, y: 0, width: 216, height: rowHeight * (two ? 2 : 1)))
        canvas.transparent = true
        let shownSamples: [UsageAccount] = two ? [samples[0], samples[4]] : [samples[0]]
        for (index, account) in shownSamples.enumerated() {
            let widget = WidgetView(frame: NSRect(x: 0, y: canvas.bounds.height - CGFloat(index + 1) * rowHeight,
                                                  width: 216, height: rowHeight))
            widget.accountTag = two ? (accountTags(samples)[account.id] ?? "") : ""
            widget.showsMascot = index == 0
            widget.nightOverride = false
            widget.offline = false
            widget.configureBars(account: account, slots: slots)
            widget.bars = widget.bars.map { bar in
                (bar.metric, bar.data.map { ($0.pct, bar.metric == .session ? "14:00" : "FRI 14:00") })
            }
            canvas.addSubview(widget)
        }
    case "--preview-menu":
        // Registration defaults are volatile: previewing never changes the
        // user's selected accounts or their saved menu preferences.
        guard let defaults = UserDefaults(suiteName: "ClaudeUsage.preview." + UUID().uuidString) else { return 1 }
        defaults.register(defaults: ["primaryAccount": "personal", "secondaryAccount": "codex-work"])
        let delegate = AppDelegate(preferences: Preferences(defaults))
        delegate.accounts = signedOut ? [] : samples
        delegate.model.creditSnapshot = CreditSnapshot(providers: CreditSamples.providers(now: previewNow), updatedAt: previewNow)
        delegate.model.lastUpdate = delegate.accounts.compactMap(MenuFormatting.timestamp).max()
        delegate.model.widgetVisible = true
        var menu = NSMenu()
        // Resolve attachment colors in the requested preview appearance.
        appearance.performAsCurrentDrawingAppearance { menu = delegate.buildMenu(now: previewNow) }
        let items = menu.items.filter { !$0.isAlternate && !$0.isHidden }
        let heights: [CGFloat] = items.map {
            $0.view?.frame.height ?? ($0.isSeparatorItem ? 10 : max(24, ceil($0.attributedTitle?.size().height ?? 16) + 8))
        }
        let height = heights.reduce(16, +)
        canvas = PreviewCanvas(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: height))
        var y = height - 8
        for (index, item) in items.enumerated() {
            y -= heights[index]
            if let view = item.view {
                item.view = nil
                view.frame.origin = NSPoint(x: 0, y: y)
                canvas.addSubview(view)
            } else if item.isSeparatorItem {
                let line = NSBox(frame: NSRect(x: 14, y: y + 4, width: MenuMetrics.width - 28, height: 1))
                line.boxType = .separator; canvas.addSubview(line)
            } else {
                canvas.addSubview(MenuPreviewRow(item: item, frame: NSRect(x: 0, y: y, width: MenuMetrics.width, height: heights[index])))
            }
        }
    default: return 2
    }
    canvas.appearance = appearance
    return writePreview(canvas, path: path)
}
