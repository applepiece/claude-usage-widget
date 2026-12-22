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
    static let leading: CGFloat = 30
    static let trailing: CGFloat = 24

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
                ? String(localized: "Signed out · renew in Settings")
                : String(localized: "Sign-in expired · renew in Settings")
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
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: signedOut ? 44 : (status == nil ? 46 : 71)))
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
                                width: 300 - MenuMetrics.trailing - textX - (plan == nil ? 0 : tagWidth + 8), height: 17)
        nameLabel.autoresizingMask = [.width]
        addSubview(nameLabel)
        let email = menuLabel(detail, size: 11, color: .secondaryLabelColor)
        email.lineBreakMode = .byTruncatingMiddle
        email.frame = NSRect(x: textX, y: textY + extra, width: 300 - MenuMetrics.trailing - textX, height: 15)
        email.autoresizingMask = [.width]
        addSubview(email)
        if let status {
            let label = menuLabel(status, size: 11, color: statusColor)
            label.frame = NSRect(x: MenuMetrics.leading + 16, y: 4,
                                 width: 300 - MenuMetrics.trailing - MenuMetrics.leading - 16, height: 15)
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
        let shortReset = MenuFormatting.shortResetText(value: limit.value, reset: reset, now: now, weekdayLocale: locale)
        let text = NSMutableAttributedString(string: shortReset, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let suffix = limit.value != nil && limit.status == "rejected" ? String(localized: " · limit") : ""
        if !suffix.isEmpty {
            text.append(NSAttributedString(string: suffix, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: usageRed,
            ]))
        }
        if text.length > 0 {
            if !shortReset.isEmpty,
               let symbol = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor]))) {
                let attachment = NSTextAttachment()
                attachment.image = symbol
                attachment.bounds = NSRect(x: 0, y: 0, width: 9, height: 9)
                let prefix = NSMutableAttributedString(attachment: attachment)
                prefix.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 11)]))
                text.insert(prefix, at: 0)
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
            text.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: 6 - spaceWidth]))
        }
        text.append(NSAttributedString(string: percent, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: (limit.value ?? 0) >= 90 || limit.status == "rejected" ? usageRed : NSColor.labelColor,
        ]))
        valueText = text
        // Text 16, gap 6, bar 4; 6 after the header, 10 between rows, 8 at the end.
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 26 + (first ? 6 : 0) + bottomPadding))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel(name)
        setAccessibilityValue(limit.value.map { String(localized: "\(Int($0.rounded())) percent") }
                              ?? String(localized: "Not reported for this plan"))
        let help = MenuFormatting.resetHelp(value: limit.value, reset: reset, now: now, weekdayLocale: locale)
        setAccessibilityHelp(help + (limit.status == "rejected" ? String(localized: " · Limit reached") : ""))
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rightX = bounds.width - MenuMetrics.trailing - valueText.size().width
        valueText.draw(at: NSPoint(x: rightX, y: bottomPadding + 10))
        nameText.draw(in: NSRect(x: MenuMetrics.leading, y: bottomPadding + 10,
                                 width: max(0, rightX - MenuMetrics.leading - 8), height: 16))
        let track = NSRect(x: MenuMetrics.leading, y: bottomPadding,
                           width: bounds.width - MenuMetrics.leading - MenuMetrics.trailing, height: 4)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard let value = limit.value, value > 0 else { return }
        let color = value >= 90 ? usageRed : (limit.kind == "session" ? usageOrange : usagePurple)
        color.setFill()
        let fill = NSRect(x: track.minX, y: track.minY, width: max(5, track.width * value / 100), height: 4)
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

/// Attributed titles keep the account list in AppKit's native menu tracking.
@MainActor
enum AccountMenuTitle {
    static let titleInset: CGFloat = 22
    // Allow a 22pt native state/title gutter so the last column ends at x=286.
    // These are title-relative stops; verify the system gutter in native QA.
    static let weeklyTab: CGFloat = 264
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    static func caption(slots: [UsageMetric]) -> NSAttributedString {
        let captionFont = NSFont.systemFont(ofSize: 10.5)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = UsageBarLayout.menuColumnStops(count: slots.count).map {
            NSTextTab(textAlignment: .right, location: $0)
        }
        paragraph.defaultTabInterval = 0
        paragraph.baseWritingDirection = .leftToRight
        let locale = MenuMetrics.locale
        let titles = slots.map { fittedLabel($0.shortTitle(locale: locale), width: 48, font: captionFont) }
        return NSAttributedString(string: "\t" + titles.joined(separator: "\t"), attributes: [
            .font: captionFont, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: paragraph,
        ])
    }

    static func make(_ account: UsageAccount, slots: [UsageMetric] = UsageMetric.defaultSlots) -> NSAttributedString {
        let failed = MenuFormatting.failedRowText(account.state, provider: account.provider)
        let stops = UsageBarLayout.menuColumnStops(count: slots.count)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = (failed == nil ? stops : [Double(weeklyTab)]).map {
            NSTextTab(textAlignment: .right, location: $0)
        }
        paragraph.defaultTabInterval = 0
        paragraph.lineBreakMode = .byClipping
        paragraph.baseWritingDirection = .leftToRight
        let text = NSMutableAttributedString(attributedString: attachment(providerGlyph(account.provider), y: -2))
        // Reserve room for a three-digit meter plus separation before the first tab.
        let labelWidth = failed.map { weeklyTab - ($0 as NSString).size(withAttributes: [.font: numberFont]).width - 28 }
            ?? (CGFloat(stops[0]) - 48 - 16 - 8)
        text.append(NSAttributedString(string: " " + fittedLabel(account.label, width: labelWidth), attributes: [
            .font: font, .foregroundColor: account.state == .stale ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]))
        text.append(NSAttributedString(string: "\t"))
        if let failed {
            text.append(NSAttributedString(string: failed, attributes: [
                .font: numberFont, .foregroundColor: NSColor.systemOrange,
            ]))
        } else {
            for (index, metric) in slots.enumerated() {
                if index > 0 { text.append(NSAttributedString(string: "\t")) }
                text.append(column(metric.value(for: account)?.percent, color: metric.barColor))
            }
        }
        let range = NSRange(location: 0, length: text.length)
        text.addAttribute(.paragraphStyle, value: paragraph, range: range)
        return text
    }

    static func alternate(_ title: String) -> NSAttributedString {
        NSAttributedString(string: fittedLabel(title, width: weeklyTab), attributes: [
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
        var prefix = singleLine
        while !prefix.isEmpty, measured(prefix + "…") > width { prefix.removeLast() }
        return prefix + "…"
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

    private static func column(_ value: Double?, color: NSColor) -> NSAttributedString {
        let meter = NSImage(size: NSSize(width: 14, height: 4), flipped: false) { _ in
        let track = NSRect(x: 0, y: 0, width: 14, height: 4)
        // A touch stronger than quaternaryLabelColor so the track reads on the menu material.
        NSColor.labelColor.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        if let value, value > 0 {
            (value >= 90 ? usageRed : color).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(3, 14 * value / 100), height: 4),
                         xRadius: 2, yRadius: 2).fill()
        }
            return true
        }
        let text = NSMutableAttributedString(attributedString: attachment(meter, y: 3))
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: numberFont]).width
        text.append(NSAttributedString(string: " ", attributes: [.font: numberFont, .kern: 4 - spaceWidth]))
        text.append(NSAttributedString(string: value.map { String(Int($0.rounded())) } ?? "–", attributes: [
            .font: numberFont, .foregroundColor: (value ?? 0) >= 90 ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]))
        return text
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
    // Leave room for the native submenu arrow in the 300pt menu.
    static let trailingTab: CGFloat = 248
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

    static func amountColumnWidth(_ presentation: CreditsMenuPresentation) -> CGFloat {
        ceil(CGFloat(presentation.amountColumnWidth {
            Double(($0 as NSString).size(withAttributes: [.font: numberFont]).width)
        }))
    }

    static func header(total: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: String(localized: "API credits"), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        text.append(NSAttributedString(string: "\t" + total, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        text.addAttribute(.paragraphStyle, value: paragraph(), range: NSRange(location: 0, length: text.length))
        return text
    }

    static func make(_ provider: CreditProvider, row: CreditRowPresentation, amountColumnWidth: CGFloat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 13)
        let barTab = trailingTab - amountColumnWidth - 8 - 56
        let text = NSMutableAttributedString(attributedString: AccountMenuTitle.attachment(
            AccountMenuTitle.providerGlyph(provider.glyphProvider), y: -2))
        let label = AccountMenuTitle.fittedLabel(row.shortLabel, width: max(0, barTab - 24))
        text.append(NSAttributedString(string: " " + label, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        text.append(NSAttributedString(string: "\t"))
        // Resolve dynamic colors when AppKit draws the menu.
        let meter = NSImage(size: NSSize(width: 56, height: 4), flipped: false) { _ in
            guard row.showsMeter else { return true }
            CreditMeter.draw(in: NSRect(x: 0, y: 0, width: 56, height: 4), fraction: row.fraction, warning: row.warning)
            return true
        }
        text.append(AccountMenuTitle.attachment(meter, y: 3))
        text.append(NSAttributedString(string: "\t" + row.amount, attributes: [
            .font: numberFont, .foregroundColor: row.unavailable ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]))
        text.addAttribute(.paragraphStyle, value: paragraph(barTab: barTab), range: NSRange(location: 0, length: text.length))
        return text
    }

    static func warning(_ title: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "")
        if let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))) {
            symbol.size = NSSize(width: 12, height: 12)
            text.append(AccountMenuTitle.attachment(symbol, y: -2))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
        ]))
        return text
    }

    private static func paragraph(barTab: CGFloat? = nil) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = (barTab.map { [NSTextTab(textAlignment: .left, location: $0)] } ?? [])
            + [NSTextTab(textAlignment: .right, location: trailingTab)]
        paragraph.defaultTabInterval = 0
        paragraph.baseWritingDirection = .leftToRight
        paragraph.lineBreakMode = .byClipping
        return paragraph
    }
}

@MainActor
enum UsageMenuViews {
    static func items(account: UsageAccount?, now: Date = Date()) -> [NSMenuItem] {
        var items = [item(with: AccountHeaderView(account: account, now: now))]
        guard let account, !account.failed else { return items }
        let limits: [LimitInfo]
        if let reported = account.limits, !reported.isEmpty { limits = reported }
        else {
            limits = [("session", account.fiveHour), ("weekly_all", account.sevenDay)].map { kind, limit in
                LimitInfo(resetsAt: limit?.resetsAt, kind: kind, percent: limit?.value, status: limit?.status)
            }
        }
        for (index, limit) in limits.enumerated() {
            items.append(item(with: UsageLimitRowView(limit: limit, now: now, first: index == 0, last: index == limits.count - 1)))
        }
        return items
    }

    private static func item(with view: NSView) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = view
        item.isEnabled = false
        return item
    }
}
