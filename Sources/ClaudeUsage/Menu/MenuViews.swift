import Cocoa
import UsageKit

@MainActor
func providerAccent(_ provider: Provider) -> NSColor {
    switch provider {
    case .claude: clawdSalmon
    case .codex: NSColor(red: 0.27, green: 0.31, blue: 0.38, alpha: 1)
    case .gemini: NSColor(red: 0.29, green: 0.48, blue: 0.85, alpha: 1)
    }
}

@MainActor
extension UsageMetric {
    var barColor: NSColor {
        switch colorKey {
        case .orange: usageOrange
        case .purple: usagePurple
        case .teal: .systemTeal
        case .pink: .systemPink
        case .blue: .systemBlue
        case .brown: .systemBrown
        case .green: .systemGreen
        }
    }
}

// The card shares the native item grid: text starts where item titles start
// (after the state column) and right-aligned content ends where the account
// rows' last number column ends, measured on macOS 27 without key equivalents.
enum MenuMetrics {
    static let width: CGFloat = 320
    static let leading: CGFloat = 30
    static let trailing: CGFloat = 35
    // Native title coordinates leave room for the submenu arrow.
    static let submenuValueTab = CGFloat(UsageBarLayout.menuNumberEnd)

    static var locale: Locale {
        let current = Locale.current
        guard let name = Bundle.main.preferredLocalizations.first else { return current }
        let language = Locale.Language(identifier: name)
        guard language.languageCode != current.language.languageCode else { return current }
        return Locale(components: .init(languageCode: language.languageCode, script: language.script,
                                        languageRegion: language.region ?? current.region))
    }
}

@MainActor
func accountAvatar(_ account: UsageAccount?, size: CGFloat) -> NSImage {
    // Draw lazily: a lockFocus bitmap would freeze dynamic colors in whatever
    // appearance is current when the menu is built (the menu bar's, which is
    // dark over a dark wallpaper while the menu itself is light).
    let color = account.map { providerAccent($0.provider) } ?? .tertiaryLabelColor
    let isBridgeAccount = account?.isBridgeAccount == true
    let glyph = account?.provider == .gemini ? "✦" : "›_"
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    color.setFill()
    NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: size, height: size)).fill()
    if isBridgeAccount {
        let text = NSAttributedString(string: glyph, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size / 2, weight: .bold),
            .foregroundColor: NSColor.white,
        ])
        text.draw(at: NSPoint(x: (size - text.size().width) / 2, y: (size - text.size().height) / 2))
    } else {
        drawClawdGlyph(in: NSRect(x: size * 0.1875, y: size * 0.28125,
                                 width: size * 0.625, height: size * 0.4375), color: .white, eyeColor: color)
    }
        return true
    }
    image.isTemplate = false
    return image
}

@MainActor
private func menuLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.cell?.usesSingleLineMode = true
    label.setAccessibilityElement(false)
    return label
}

@MainActor
final class AccountHeaderView: NSView {
    private let avatar: NSImage
    private let plan: String?
    private let status: String?
    private let statusColor: NSColor
    private let statusSymbol: String
    private let signedOut: Bool

    init(account: UsageAccount?, now: Date = Date()) {
        signedOut = account == nil
        avatar = accountAvatar(account, size: account == nil ? 32 : 28)
        plan = MenuFormatting.planTitle(account?.plan)
        switch account?.state {
        case .stale:
            status = MenuFormatting.updated(since: account.flatMap(MenuFormatting.timestamp), now: now)
            statusColor = .systemOrange
            statusSymbol = "exclamationmark.triangle.fill"
        case .tokenRejected:
            status = account?.provider == .gemini
                ? String(localized: "Signed out. Click the account to sign in.")
                : String(localized: "Sign-in expired. Click the account to renew.")
            statusColor = .systemRed
            statusSymbol = "xmark.octagon.fill"
        case .error:
            status = String(localized: "Couldn't load usage")
            statusColor = .systemOrange
            statusSymbol = "exclamationmark.triangle.fill"
        default:
            status = nil
            statusColor = .secondaryLabelColor
            statusSymbol = ""
        }
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: signedOut ? 44 : (status == nil ? 46 : 71)))
        autoresizingMask = [.width]
        // Preserve the existing 10pt gap above a 15pt status line.
        let extra: CGFloat = status == nil ? 0 : 25
        let name = account?.label ?? String(localized: "No accounts")
        let detail = account == nil ? String(localized: "Sign in to Claude Code to see your usage") : account?.email ?? ""
        let nameLabel = menuLabel(name, size: 13, weight: .semibold)
        let tagWidth = plan.map { ceil(Self.tagText($0).size().width) + 14 } ?? 0
        let textX: CGFloat = MenuMetrics.leading + (signedOut ? 42 : 38)
        let textY: CGFloat = signedOut || status != nil ? 4 : 8
        nameLabel.frame = NSRect(x: textX, y: textY + 16 + extra,
                                width: bounds.width - MenuMetrics.trailing - textX - (plan == nil ? 0 : tagWidth + 8), height: 17)
        nameLabel.autoresizingMask = [.width]
        addSubview(nameLabel)
        let email = menuLabel(detail, size: 11, color: .secondaryLabelColor)
        email.lineBreakMode = .byTruncatingMiddle
        email.frame = NSRect(x: textX, y: textY + extra, width: bounds.width - MenuMetrics.trailing - textX, height: 15)
        email.autoresizingMask = [.width]
        addSubview(email)
        if let status {
            let label = menuLabel(status, size: 11)
            label.frame = NSRect(x: MenuMetrics.leading + 16, y: 4,
                                 width: bounds.width - MenuMetrics.trailing - MenuMetrics.leading - 16, height: 15)
            label.autoresizingMask = [.width]
            addSubview(label)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let identity = [account?.providerName, plan].compactMap { $0 }.joined(separator: " ")
        setAccessibilityLabel([name, identity, detail, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    private static func tagText(_ plan: String) -> NSAttributedString {
        NSAttributedString(string: plan, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let extra: CGFloat = status == nil ? 0 : 25
        avatar.draw(in: NSRect(x: MenuMetrics.leading, y: (signedOut ? 2 : (status == nil ? 9 : 5)) + extra,
                              width: signedOut ? 32 : 28, height: signedOut ? 32 : 28))
        if let plan {
            let text = Self.tagText(plan)
            let width = ceil(text.size().width) + 14
            let rect = NSRect(x: bounds.width - MenuMetrics.trailing - width, y: (status == nil ? 23.5 : 19.5) + extra,
                              width: width, height: 18)
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
            text.draw(at: NSPoint(x: rect.minX + 7, y: rect.midY - text.size().height / 2))
        }
        if status != nil, let symbol = NSImage(systemSymbolName: statusSymbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [statusColor]))
            symbol.withSymbolConfiguration(config)?.draw(in: NSRect(x: MenuMetrics.leading, y: 6, width: 12, height: 12))
        }
    }
}

@MainActor
final class UsageLimitRowView: NSView {
    private let limit: LimitInfo
    private let bottomPadding: CGFloat
    private let nameText: NSAttributedString
    private let valueText: NSAttributedString
    private let fullReset: String
    private let shortReset: String
    private static let resetFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init(limit: LimitInfo, now: Date, first: Bool, last: Bool) {
        self.limit = limit
        bottomPadding = last ? 8 : 10
        let locale = MenuMetrics.locale
        let name = MenuFormatting.limitName(limit, locale: locale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        nameText = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
        let percent = limit.value.map { String(localized: "\(Int($0.rounded()))%") } ?? String(localized: "–")
        let reset = limit.resetsAt.flatMap(parseISO)
        shortReset = MenuFormatting.shortResetText(value: limit.value, reset: reset, now: now, weekdayLocale: locale)
        fullReset = shortReset.isEmpty ? "" :
            MenuFormatting.resetCaption(value: limit.value, reset: reset, now: now, weekdayLocale: locale)
        valueText = NSAttributedString(string: percent, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: limit.value.map { $0 >= 90 ? usageRed : NSColor.labelColor } ?? NSColor.secondaryLabelColor,
        ])
        // Text 16, gap 6, bar 4; 6 after the header, 10 between rows, 8 at the end.
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 26 + (first ? 6 : 0) + bottomPadding))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel(name)
        setAccessibilityValue(limit.value.map { String(localized: "\(Int($0.rounded())) percent") }
                              ?? String(localized: "Not reported for this plan"))
        let help = MenuFormatting.resetHelp(value: limit.value, reset: reset, now: now, weekdayLocale: locale)
        setAccessibilityHelp(MenuFormatting.limitReached(limit) ? help + ". " + String(localized: "Limit reached") : help)
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let y = bottomPadding + 10
        let rightX = bounds.width - MenuMetrics.trailing - valueText.size().width
        valueText.draw(at: NSPoint(x: rightX, y: y))
        var nameRight = rightX - 8
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.resetFont, .foregroundColor: NSColor.secondaryLabelColor]
        let reset = MenuFormatting.fittingResetCaption(full: fullReset, short: shortReset,
            availableWidth: nameRight - MenuMetrics.leading - nameText.size().width - 8) {
                ($0 as NSString).size(withAttributes: attributes).width
            }
        let resetWidth = ceil((reset as NSString).size(withAttributes: attributes).width)
        if !reset.isEmpty, resetWidth <= nameRight - MenuMetrics.leading - 32 {
            let resetX = nameRight - resetWidth
            (reset as NSString).draw(at: NSPoint(x: resetX, y: y + 1), withAttributes: attributes)
            nameRight = resetX - 8
        }
        nameText.draw(in: NSRect(x: MenuMetrics.leading, y: y,
                                 width: max(0, nameRight - MenuMetrics.leading), height: 17))
        guard let value = limit.value else { return }
        let track = NSRect(x: MenuMetrics.leading, y: bottomPadding,
                           width: bounds.width - MenuMetrics.leading - MenuMetrics.trailing, height: 4)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard value > 0 else { return }
        let color = value >= 90 ? usageRed : (limit.kind == "session" ? usageOrange : usagePurple)
        color.setFill()
        let fill = NSRect(x: track.minX, y: track.minY, width: max(5, track.width * value / 100), height: 4)
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

@MainActor
final class AccountProviderHeading: NSView {
    private var name = ""
    private var slots: [UsageMetric] = []
    private static let captionFont = NSFont.systemFont(ofSize: 11)

    init(first: Bool) {
        // Extra space above a later group separates it from the rows before it.
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: first ? 21 : 28))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(name: String, slots: [UsageMetric]) {
        guard name != self.name || slots != self.slots else { return }
        self.name = name
        self.slots = slots
        setAccessibilityLabel(([name] + slots.map { $0.menuCaption(locale: MenuMetrics.locale) }).joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let x = MenuMetrics.leading
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        (name as NSString).draw(at: NSPoint(x: x, y: 3), withAttributes: nameAttributes)
        guard !slots.isEmpty else { return }
        let font = Self.captionFont
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let columns = UsageBarLayout.menuColumns(count: slots.count)
        var previousEnd = (name as NSString).size(withAttributes: nameAttributes).width
        for (slot, column) in zip(slots, columns) {
            let width = min(slots.count == 3 ? 52 : 70, column.numberEnd - previousEnd - 8)
            let label = AccountMenuTitle.fittedLabel(slot.menuCaption(locale: MenuMetrics.locale), width: width, font: font)
            let textWidth = (label as NSString).size(withAttributes: attributes).width
            (label as NSString).draw(at: NSPoint(x: x + column.numberEnd - textWidth, y: 3), withAttributes: attributes)
            previousEnd = column.numberEnd
        }
    }
}

/// Attributed titles keep the account list in AppKit's native menu tracking.
@MainActor
enum AccountMenuTitle {
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    static func make(_ account: UsageAccount, slots: [UsageMetric] = UsageMetric.defaultSlots) -> NSAttributedString {
        let failed = MenuFormatting.failedRowText(account.state, provider: account.provider)
        let columns = UsageBarLayout.menuColumns(count: slots.count)
        let end = CGFloat(UsageBarLayout.menuNumberEnd)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = failed == nil ? columns.flatMap { column in
            [NSTextTab(textAlignment: .left, location: column.barStart),
             NSTextTab(textAlignment: .right, location: column.numberEnd)]
        } : [NSTextTab(textAlignment: .right, location: end)]
        paragraph.defaultTabInterval = 0
        paragraph.lineBreakMode = .byClipping
        paragraph.baseWritingDirection = .leftToRight
        let labelWidth = failed.map { end - ($0 as NSString).size(withAttributes: [.font: numberFont]).width - 8 }
            ?? (columns[0].barStart - 8)
        let text = NSMutableAttributedString(string: fittedLabel(account.label, width: labelWidth), attributes: [
            .font: font, .foregroundColor: account.state == .stale ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
        if let failed {
            text.append(NSAttributedString(string: "\t" + failed, attributes: [
                .font: numberFont, .foregroundColor: NSColor.labelColor,
            ]))
        } else {
            for (metric, column) in zip(slots, columns) {
                let value = metric.value(for: account)?.percent
                text.append(NSAttributedString(string: "\t", attributes: [.font: numberFont]))
                if let value {
                    text.append(bar(value, color: metric.barColor, width: column.barWidth))
                }
                let percent = value.map { String(localized: "\(Int($0.rounded()))%") } ?? String(localized: "–")
                text.append(NSAttributedString(string: "\t" + percent, attributes: [
                    .font: numberFont,
                    .foregroundColor: value.map { $0 >= 90 ? NSColor.labelColor : NSColor.secondaryLabelColor }
                        ?? NSColor.secondaryLabelColor,
                ]))
            }
        }
        let range = NSRange(location: 0, length: text.length)
        text.addAttribute(.paragraphStyle, value: paragraph, range: range)
        return text
    }

    static func alternate(_ title: String) -> NSAttributedString {
        NSAttributedString(string: fittedLabel(title, width: UsageBarLayout.menuNumberEnd), attributes: [
            .font: font, .foregroundColor: NSColor.labelColor,
        ])
    }

    static func fittedLabel(_ label: String, width: CGFloat, font: NSFont? = nil) -> String {
        let font = font ?? Self.font
        // Embedded newlines/tabs must not create a second line or a third column.
        let singleLine = label.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        func measured(_ value: String) -> CGFloat {
            (value as NSString).size(withAttributes: [.font: font]).width
        }
        guard measured(singleLine) > width else { return singleLine }
        guard measured("…") <= width else { return "" }
        let characters = Array(singleLine)
        var lower = 0
        var upper = characters.count
        while lower < upper {
            let middle = (lower + upper + 1) / 2
            if measured(String(characters.prefix(middle)) + "…") <= width { lower = middle }
            else { upper = middle - 1 }
        }
        return String(characters.prefix(lower)) + "…"
    }

    static func attachment(_ image: NSImage, y: CGFloat) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: y), size: image.size)
        return NSAttributedString(attachment: attachment)
    }

    static func providerGlyph(_ provider: Provider?) -> NSImage {
        // Drawn at display time so labelColor follows the menu, not the menu bar.
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { _ in
        if provider == .claude {
            drawClawdGlyph(in: NSRect(x: 0, y: 0, width: 12, height: 12), color: .labelColor)
        } else if provider == .codex || provider == .gemini {
            let text = NSAttributedString(string: provider == .gemini ? "✦" : "›_", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: NSColor.labelColor,
            ])
            text.draw(at: NSPoint(x: (12 - text.size().width) / 2, y: (12 - text.size().height) / 2))
        } else {
            NSColor.labelColor.setStroke()
            let card = NSBezierPath(roundedRect: NSRect(x: 1, y: 2, width: 10, height: 8), xRadius: 2, yRadius: 2)
            card.lineWidth = 1
            card.stroke()
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: 1, y: 7))
            stripe.line(to: NSPoint(x: 11, y: 7))
            stripe.stroke()
        }
            return true
        }
    }

    private static func bar(_ value: Double, color: NSColor, width: CGFloat) -> NSAttributedString {
        let meter = NSImage(size: NSSize(width: width, height: 4), flipped: false) { track in
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
            if value > 0 {
                (value >= 90 ? usageRed : color).setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(3, width * value / 100), height: 4),
                             xRadius: 2, yRadius: 2).fill()
            }
            return true
        }
        return attachment(meter, y: 3)
    }
}

/// Both credit meters resolve semantic colors at drawing time.
@MainActor
enum CreditMeter {
    static func draw(in track: NSRect, fraction: Double, warning: Bool) {
        NSColor.labelColor.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard fraction > 0 else { return }
        (warning ? NSColor.systemOrange : NSColor.secondaryLabelColor).setFill()
        let fill = NSRect(x: track.minX, y: track.minY, width: track.width * fraction, height: track.height)
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

/// An informational menu card never participates in native item highlighting.
@MainActor
final class CreditCardView: NSView {
    private var presentation: CreditCardPresentation
    private var warning: Bool
    private static let padding: CGFloat = 14
    private static let secondaryFont = NSFont.systemFont(ofSize: 12)

    override var isFlipped: Bool { true }

    init(presentation: CreditCardPresentation, warning: Bool) {
        self.presentation = presentation
        self.warning = warning
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityChildren([])
        update(presentation: presentation, warning: warning)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(presentation: CreditCardPresentation, warning: Bool) {
        self.presentation = presentation
        self.warning = warning
        let width = frame.width - Self.padding * 2
        var height: CGFloat = 10 + 28 + 10 + 4 + 8
        if !presentation.renewalLine.isEmpty { height += textHeight(presentation.renewalLine, width: width) + 4 }
        if let purchased = presentation.purchasedLine { height += textHeight(purchased, width: width) + 4 }
        for line in [presentation.sourceLine, presentation.checkerLine].compactMap({ $0 }) {
            height += textHeight(line, width: width) + 4
        }
        height += 4 + textHeight(presentation.statusText, width: width - 20) + 10
        setFrameSize(NSSize(width: frame.width, height: ceil(height)))
        setAccessibilityLabel(presentation.accessibilityLabel)
        needsDisplay = true
    }

    private func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: NSSize(width: width, height: 1000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Self.secondaryFont]).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let x = Self.padding
        let width = bounds.width - x * 2
        let amount = NSMutableAttributedString(string: presentation.amountLine, attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let range = (presentation.amountLine as NSString).range(of: presentation.amountText)
        if range.location != NSNotFound {
            amount.addAttributes([.font: NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold),
                                  .foregroundColor: NSColor.labelColor], range: range)
        }
        amount.draw(in: NSRect(x: x, y: 10, width: width, height: 28))
        CreditMeter.draw(in: NSRect(x: x, y: 48, width: width, height: 4),
                         fraction: presentation.fraction, warning: warning)
        var y: CGFloat = 60
        for line in [presentation.renewalLine, presentation.purchasedLine].compactMap({ $0 }).filter({ !$0.isEmpty }) {
            let height = textHeight(line, width: width)
            (line as NSString).draw(in: NSRect(x: x, y: y, width: width, height: height),
                                   withAttributes: [.font: Self.secondaryFont, .foregroundColor: NSColor.secondaryLabelColor])
            y += height + 4
        }
        let freshnessLines: [(String?, Bool)] = [
            (presentation.sourceLine, presentation.sourceWarning), (presentation.checkerLine, true),
        ]
        for (line, warning) in freshnessLines {
            guard let line else { continue }
            let height = textHeight(line, width: width)
            (line as NSString).draw(in: NSRect(x: x, y: y, width: width, height: height),
                                   withAttributes: [.font: Self.secondaryFont,
                                                    .foregroundColor: warning ? NSColor.systemOrange : NSColor.secondaryLabelColor])
            y += height + 4
        }
        y += 4
        let color: NSColor = presentation.statusKind == .ok ? .systemGreen : .systemOrange
        let symbol = presentation.statusKind == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)?
            .draw(in: NSRect(x: x, y: y + 1, width: 13, height: 13), from: .zero,
                  operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        (presentation.statusText as NSString).draw(
            in: NSRect(x: x + 20, y: y, width: width - 20, height: textHeight(presentation.statusText, width: width - 20)),
            withAttributes: [.font: Self.secondaryFont, .foregroundColor: color])
    }
}

/// Native items preserve AppKit's highlight, keyboard and click behavior.
@MainActor
enum CreditMenuTitle {
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

    static func amountColumnWidth(_ presentation: CreditsMenuPresentation) -> CGFloat {
        ceil(CGFloat(presentation.amountColumnWidth {
            Double(($0 as NSString).size(withAttributes: [.font: numberFont]).width)
        }))
    }

    static func summary(_ title: String, value: String, needsAttention: Bool = false) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title + "\t", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
        ])
        if needsAttention {
            text.append(warningSymbol(size: 12))
            text.append(NSAttributedString(string: " ", attributes: [.font: numberFont]))
        }
        text.append(NSAttributedString(string: value, attributes: [
            .font: numberFont,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        text.addAttribute(.paragraphStyle, value: paragraph(), range: NSRange(location: 0, length: text.length))
        return text
    }

    static func make(_ provider: CreditProvider, row: CreditRowPresentation, amountColumnWidth: CGFloat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 13)
        let columnEnd = MenuMetrics.submenuValueTab - amountColumnWidth - 8
        // One line only: AppKit places the submenu arrow by the last line of a taller title.
        let status = NSMutableAttributedString()
        if let warning = row.warningText {
            status.append(warningSymbol(size: 10))
            status.append(NSAttributedString(string: " " + warning, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        } else {
            // Resolve dynamic colors when AppKit draws the menu.
            let meter = NSImage(size: NSSize(width: 56, height: 4), flipped: false) { _ in
                guard row.showsMeter else { return true }
                CreditMeter.draw(in: NSRect(x: 0, y: 0, width: 56, height: 4), fraction: row.fraction, warning: false)
                return true
            }
            status.append(AccountMenuTitle.attachment(meter, y: 3))
        }
        let text = NSMutableAttributedString(attributedString: AccountMenuTitle.attachment(
            AccountMenuTitle.providerGlyph(provider.glyphProvider), y: -2))
        // The glyph already names the provider, so "Claude · name" needs only the name.
        let name = row.shortLabel.components(separatedBy: " · ").last ?? row.shortLabel
        let label = AccountMenuTitle.fittedLabel(name, width: max(0, columnEnd - ceil(status.size().width) - 24))
        text.append(NSAttributedString(string: " " + label + "\t", attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        text.append(status)
        text.append(NSAttributedString(string: "\t" + row.amount, attributes: [
            .font: numberFont, .foregroundColor: row.unavailable ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]))
        text.addAttribute(.paragraphStyle, value: paragraph(statusEnd: columnEnd), range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func warningSymbol(size: CGFloat) -> NSAttributedString {
        guard let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))) else { return NSAttributedString() }
        symbol.size = NSSize(width: size, height: size)
        return AccountMenuTitle.attachment(symbol, y: size == 12 ? -2 : -1)
    }

    private static func paragraph(statusEnd: CGFloat? = nil) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = (statusEnd.map { [NSTextTab(textAlignment: .right, location: $0)] } ?? [])
            + [NSTextTab(textAlignment: .right, location: MenuMetrics.submenuValueTab)]
        paragraph.defaultTabInterval = 0
        paragraph.baseWritingDirection = .leftToRight
        paragraph.lineBreakMode = .byClipping
        return paragraph
    }
}

@MainActor
enum UsageMenuViews {
    static func update(in menu: NSMenu, before anchor: NSMenuItem, account: UsageAccount?, now: Date) {
        var views: [NSView] = [AccountHeaderView(account: account, now: now)]
        let limits = account.flatMap { $0.failed ? nil : MenuFormatting.cardLimits(for: $0) } ?? []
        for (index, limit) in limits.enumerated() {
            views.append(UsageLimitRowView(limit: limit, now: now, first: index == 0, last: index == limits.count - 1))
        }
        let current = Array(menu.items.prefix(menu.index(of: anchor)))
        for (index, view) in views.enumerated() {
            if index < current.count {
                current[index].view = view
            } else {
                let item = NSMenuItem()
                item.isEnabled = false
                item.view = view
                menu.insertItem(item, at: index)
            }
        }
        for item in current.dropFirst(views.count) { menu.removeItem(item) }
    }
}
