import Foundation

public struct CreditsResponse: Decodable, Sendable {
    public let providers: [CreditProvider]
    // A missing config returns only an empty providers array.
    public let updatedAt: Double?
    public let error: String?
    public let archived: [ArchivedCreditProvider]?
    public let checker: CreditChecker?

    enum CodingKeys: String, CodingKey {
        case providers, error, archived, checker
        case updatedAt = "updated_at"
    }
}

public struct CreditChecker: Decodable, Sendable {
    public let lastRun: String?
    public let ageHours: Double?
    public let stale: Bool?
    public let results: [String: String]?

    public init(lastRun: String? = nil, ageHours: Double? = nil, stale: Bool? = nil,
                results: [String: String]? = nil) {
        self.lastRun = lastRun
        self.ageHours = ageHours
        self.stale = stale
        self.results = results
    }

    enum CodingKeys: String, CodingKey {
        case stale, results
        case lastRun = "last_run"
        case ageHours = "age_hours"
    }
}

public struct ArchivedCreditProvider: Decodable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let archivedAt: String?

    public init(id: String, label: String, archivedAt: String? = nil) {
        self.id = id
        self.label = label
        self.archivedAt = archivedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, label
        case archivedAt = "archived_at"
    }
}

public enum CreditSpendSource: String, Decodable, Sendable {
    case costsAPI = "costs_api"
    case ledger
    case ledgerPartial = "ledger_partial"
    case openAICosts = "openai_costs"
    case anthropicCostReport = "anthropic_cost_report"
    case manual
}

public struct CreditExpiry: Decodable, Sendable {
    public let date: String
    public let amount: Double

    public init(date: String, amount: Double) {
        self.date = date
        self.amount = amount
    }
}

public struct CreditProvider: Decodable, Sendable, Identifiable {
    public let id: String
    public let type: String?
    public let label: String
    public let remaining: Double?
    public let granted: Double?
    public let spentSinceAnchor: Double?
    public let spendSource: CreditSpendSource?
    public let spendNote: String?
    public let anchorAt: String?
    public let anchorAgeHours: Double?
    public let anchorStale: Bool?
    public let nextExpiry: CreditExpiry?
    public let console: String?
    public let staleDays: Int?
    public let note: String?
    public let extra: Double?
    public let error: String?
    public let org: String?
    public let account: String?
    public let anchorBalance: Double?
    public let spentByTool: [String: Double]?
    public let estimated: Bool?
    public let estimatedSince: String?
    public let renews: CreditExpiry?
    public let removable: Bool?
    public let ledgerAccount: String?

    public init(id: String, type: String? = nil, label: String, remaining: Double, granted: Double,
                spentSinceAnchor: Double = 0, spendSource: CreditSpendSource = .ledger,
                anchorAt: String, nextExpiry: CreditExpiry? = nil, console: String,
                staleDays: Int = 0, note: String? = nil, extra: Double? = nil, error: String? = nil,
                org: String? = nil, account: String? = nil, anchorBalance: Double? = nil,
                spentByTool: [String: Double]? = nil, estimated: Bool? = nil,
                estimatedSince: String? = nil, renews: CreditExpiry? = nil, removable: Bool? = nil,
                spendNote: String? = nil, anchorAgeHours: Double? = nil, anchorStale: Bool? = nil, ledgerAccount: String? = nil) {
        self.id = id
        self.type = type
        self.label = label
        self.remaining = remaining
        self.granted = granted
        self.spentSinceAnchor = spentSinceAnchor
        self.spendSource = spendSource
        self.spendNote = spendNote
        self.anchorAt = anchorAt
        self.anchorAgeHours = anchorAgeHours
        self.anchorStale = anchorStale
        self.nextExpiry = nextExpiry
        self.console = console
        self.staleDays = staleDays
        self.note = note
        self.extra = extra
        self.error = error
        self.org = org
        self.account = account
        self.anchorBalance = anchorBalance
        self.spentByTool = spentByTool
        self.estimated = estimated
        self.estimatedSince = estimatedSince
        self.renews = renews
        self.ledgerAccount = ledgerAccount
        self.removable = removable
    }

    enum CodingKeys: String, CodingKey {
        case id, type, label, remaining, granted, console, note, extra, error, org, account, estimated, renews, removable
        case ledgerAccount = "ledger_account"
        case estimatedSince = "estimated_since"
        case spentSinceAnchor = "spent_since_anchor"
        case spendSource = "spend_source"
        case spendNote = "spend_note"
        case anchorAt = "anchor_at"
        case anchorAgeHours = "anchor_age_hours"
        case anchorStale = "anchor_stale"
        case nextExpiry = "next_expiry"
        case staleDays = "stale_days"
        case anchorBalance = "anchor_balance"
        case spentByTool = "spent_by_tool"
    }

    public var providerType: String { type ?? id }

    public var hasBalance: Bool {
        error == nil && remaining?.isFinite == true && granted?.isFinite == true
    }

    public var consoleURL: URL? { CreditFormatting.consoleURL(console) }

    public var glyphProvider: Provider? {
        switch type {
        case "anthropic": return .claude
        case "openai": return .codex
        default: return nil
        }
    }
}

/// Pure sample data shared by QA mode, menu previews and regression tests.
public enum CreditSamples {
    public static func checker(now: Date = Date()) -> CreditChecker {
        CreditChecker(lastRun: ISO8601DateFormatter().string(from: now.addingTimeInterval(-72 * 3600)),
                      ageHours: 72, stale: true, results: ["anthropic_sample-c": "Console unavailable"])
    }

    public static func providers(now: Date = Date()) -> [CreditProvider] {
        let iso = ISO8601DateFormatter()
        let anchor = iso.string(from: now)
        let expiry = iso.string(from: now.addingTimeInterval(18 * 86400))
        return [
            CreditProvider(id: "anthropic", type: "anthropic", label: "Claude API · sample-a", remaining: 199.52, granted: 200,
                           spentSinceAnchor: 0.48, anchorAt: anchor,
                           nextExpiry: CreditExpiry(date: expiry, amount: 199.52),
                           console: "https://platform.claude.com/settings/billing", extra: 9.07,
                           org: "user.sample-a · Example Org (fixture-org-a)", account: "sample-a",
                           anchorBalance: 200, spentByTool: ["claude_api_agent": 0.40, "claude_api": 0.08],
                           estimated: true, estimatedSince: iso.string(from: now.addingTimeInterval(-2 * 86400)),
                           renews: CreditExpiry(date: iso.string(from: now.addingTimeInterval(30 * 86400)), amount: 200), removable: false, ledgerAccount: "anthropic"),
            CreditProvider(id: "anthropic_sample-b", type: "anthropic", label: "Claude API · sample-b", remaining: 24, granted: 200,
                           spentSinceAnchor: 176, spendSource: .ledgerPartial, anchorAt: anchor,
                           nextExpiry: CreditExpiry(date: expiry, amount: 24),
                           console: "https://platform.claude.com/settings/billing", extra: 0,
                           org: "user.sample-b · Example Organization B", account: "sample-b",
                           anchorBalance: 200, spentByTool: ["claude_api_agent": 170, "claude_api": 6]),
            CreditProvider(id: "anthropic_sample-c", type: "anthropic", label: "Claude API · sample-c",
                           remaining: 402.77, granted: 500, spentSinceAnchor: 83.56,
                           spendSource: .anthropicCostReport, anchorAt: iso.string(from: now.addingTimeInterval(-16 * 86400)),
                           nextExpiry: CreditExpiry(date: expiry, amount: 402.77),
                           console: "https://platform.claude.com/settings/billing",
                           staleDays: 16, org: "user.sample-c · Example Organization C", account: "sample-c",
                           anchorBalance: 486.33, spentByTool: ["research.mjs": 83.56],
                           anchorAgeHours: 16 * 24, anchorStale: true),
            CreditProvider(id: "openai", type: "openai", label: "OpenAI API", remaining: 90.08, granted: 111,
                           spentSinceAnchor: 20.92, spendSource: .costsAPI, anchorAt: anchor,
                           nextExpiry: CreditExpiry(date: iso.string(from: now.addingTimeInterval(2 * 86400)), amount: 28.66),
                           console: "https://platform.openai.com/settings/organization/billing/credit-grants", removable: true, ledgerAccount: "widget:openai"),
        ]
    }
}

/// A failed response preserves the snapshot and the time of its last success.
public struct CreditSnapshot: Sendable {
    public var providers: [CreditProvider]
    public var updatedAt: Date?
    public var archived: [ArchivedCreditProvider]
    public var checker: CreditChecker?

    public init(providers: [CreditProvider] = [], updatedAt: Date? = nil, archived: [ArchivedCreditProvider] = [],
                checker: CreditChecker? = nil) {
        self.providers = providers
        self.updatedAt = updatedAt
        self.archived = archived
        self.checker = checker
    }

    public mutating func receive(_ response: CreditsResponse?, now: Date) {
        guard let response, response.error == nil else { return }
        providers = response.providers
        archived = response.archived ?? []
        checker = response.checker
        updatedAt = now
    }
}

/// Shared visible and spoken text prevents estimates losing their qualification.
public struct CreditRowPresentation: Sendable {
    public let provider: CreditProvider
    public let shortLabel: String
    public let amount: String
    public let detailItems: [String]
    public let card: CreditCardPresentation
    public let annotation: String
    public let detail: String
    public let accessibilityLabel: String
    public let showsMeter: Bool
    public let fraction: Double
    public let warningReason: CreditWarning?
    public let stale: Bool
    public var warning: Bool { warningReason != nil }
    public var unavailable: Bool { !provider.hasBalance }

    public init(_ provider: CreditProvider, updatedAt: Date?, now: Date,
                checker: CreditChecker? = nil, warnDays: Int = 7,
                locale: Locale = .current, timeZone: TimeZone = .current) {
        self.provider = provider
        card = CreditCardPresentation(provider, now: now, checker: checker, locale: locale, timeZone: timeZone)
        shortLabel = Self.shortLabel(provider.label)
        stale = CreditFormatting.isStale(updatedAt: updatedAt, now: now)
        detailItems = CreditFormatting.detailItems(provider, updatedAt: updatedAt, now: now, locale: locale, timeZone: timeZone)
        if provider.hasBalance, let remaining = provider.remaining, let granted = provider.granted {
            amount = CreditFormatting.amount(remaining, partial: provider.spendSource == .ledgerPartial,
                                             estimated: provider.estimated == true)
            showsMeter = granted > 0
            fraction = CreditFormatting.fraction(remaining: remaining, granted: granted)
            warningReason = CreditFormatting.warningReason(remaining: remaining, granted: granted, expiry: provider.nextExpiry,
                                                           now: now, warnDays: warnDays, timeZone: timeZone)
            var annotations: [String] = []
            if let anchor = provider.anchorAt, let date = CreditFormatting.date(anchor),
               (provider.staleDays ?? 0) >= 7 || now.timeIntervalSince(date) >= 7 * 86400 {
                let shortDate = CreditFormatting.shortDate(date, locale: locale, timeZone: timeZone)
                annotations.append(String(localized: "balance from \(shortDate)", locale: locale))
            }
            if stale { annotations.append(String(localized: "Balance update overdue", locale: locale)) }
            annotation = annotations.joined(separator: " · ")
        } else {
            amount = "—"
            annotation = provider.error ?? String(localized: "Invalid balance", locale: locale)
            showsMeter = false
            fraction = 0
            warningReason = nil
        }
        detail = ([shortLabel, amount] + detailItems + [annotation, provider.note])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        accessibilityLabel = detail + (provider.anchorStale == true || checker?.stale == true ? " ⚠️" : "")
    }

    public static func shortLabel(_ label: String) -> String {
        let fallback = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallback.isEmpty else { return String(localized: "API credits") }
        guard label.range(of: #"\bAPI\b"#, options: .regularExpression) != nil else { return label }
        let shortened = label.replacingOccurrences(of: #"\s*\bAPI\b"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return shortened.isEmpty ? fallback : shortened
    }
}

public enum CreditWarning: Equatable, Sendable {
    case expiry(days: Int, amount: Double)
    case lowBalance(percent: Int)
}

/// Card copy is shared by the menu, QA window and accessibility description.
public struct CreditCardPresentation: Sendable {
    public enum StatusKind: Equatable, Sendable { case ok, estimated, stale, partial }

    public let amountText: String
    public let amountLine: String
    public let balanceSummary: String
    public let fraction: Double
    public let renewalLine: String
    public let purchasedLine: String?
    public let statusKind: StatusKind
    public let statusText: String
    public let sourceLine: String?
    public let sourceWarning: Bool
    public let checkerLine: String?
    public let accessibilityLabel: String

    public init(_ provider: CreditProvider, now: Date, checker: CreditChecker? = nil, locale: Locale = .current,
                timeZone: TimeZone = .current) {
        amountText = provider.hasBalance ? CreditFormatting.amount(provider.remaining ?? 0,
            partial: provider.spendSource == .ledgerPartial, estimated: provider.estimated == true) : "—"
        amountLine = String(localized: "\(amountText) left", locale: locale)
        fraction = provider.hasBalance ? CreditFormatting.fraction(remaining: provider.remaining ?? 0,
                                                                  granted: provider.granted ?? 0) : 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var renewalParts: [String] = []
        var renewalSummary: String?
        if let granted = provider.granted, granted.isFinite, granted > 0 {
            let value = CreditFormatting.dollars(granted, fixedDecimals: false)
            renewalParts.append(String(localized: "of \(value)", locale: locale))
        }
        let renewal = provider.renews.flatMap { CreditFormatting.calendarDate($0.date, timeZone: timeZone) }
        let expiry = provider.nextExpiry.flatMap { CreditFormatting.calendarDate($0.date, timeZone: timeZone) }
        if let date = renewal ?? expiry {
            let day = CreditFormatting.shortDate(date, locale: locale, timeZone: timeZone)
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                               to: calendar.startOfDay(for: date)).day ?? 0
            let relative: String
            switch days {
            case 0: relative = String(localized: "today", locale: locale)
            case 1: relative = String(localized: "in 1 day", locale: locale)
            case 2...: relative = String(localized: "in \(days) days", locale: locale)
            case -1: relative = String(localized: "1 day ago", locale: locale)
            default: relative = String(localized: "\(-days) days ago", locale: locale)
            }
            renewalSummary = renewal != nil
                ? String(localized: "renews \(day) (\(relative))", locale: locale)
                : String(localized: "expires \(day) (\(relative))", locale: locale)
            if let renewalSummary { renewalParts.append(renewalSummary) }
        }
        renewalLine = renewalParts.joined(separator: " · ")
        balanceSummary = provider.hasBalance
            ? [amountLine, renewalSummary].compactMap { $0 }.joined(separator: " · ")
            : provider.error ?? String(localized: "Invalid balance", locale: locale)
        if let extra = provider.extra, extra.isFinite, extra > 0 {
            let value = CreditFormatting.amount(extra)
            purchasedLine = String(localized: "+ \(value) purchased balance", locale: locale)
        } else {
            purchasedLine = nil
        }

        if provider.estimated == true {
            statusKind = .estimated
            if let since = provider.estimatedSince.flatMap({ CreditFormatting.calendarDate($0, timeZone: timeZone) }) {
                let day = CreditFormatting.shortDate(since, locale: locale, timeZone: timeZone)
                statusText = String(localized: "Estimated: renewal on \(day) not confirmed", locale: locale)
            } else {
                statusText = String(localized: "Estimated: renewal not confirmed", locale: locale)
            }
        } else if (provider.staleDays ?? 0) >= 7 {
            statusKind = .stale
            let days = provider.staleDays ?? 0
            statusText = String(localized: "Checked in console \(days) days ago", locale: locale)
        } else if provider.spendSource == .ledgerPartial {
            statusKind = .partial
            statusText = String(localized: "Upper bound: some usage has unknown cost", locale: locale)
        } else if !provider.hasBalance {
            // An unreadable row must never claim that its balance was verified.
            statusKind = .stale
            statusText = provider.error ?? String(localized: "Invalid balance", locale: locale)
        } else {
            statusKind = .ok
            if let anchor = provider.anchorAt.flatMap({ CreditFormatting.calendarDate($0, timeZone: timeZone) }) {
                let day = CreditFormatting.shortDate(anchor, locale: locale, timeZone: timeZone)
                statusText = String(localized: "Checked \(day) · usage tracked live", locale: locale)
            } else {
                statusText = String(localized: "Usage tracked live", locale: locale)
            }
        }
        sourceWarning = false
        sourceLine = CreditFormatting.sourceLine(provider, locale: locale)
        checkerLine = provider.spendSource == .manual || provider.providerType == "manual" ? nil
            : CreditFormatting.checkerLine(checker, now: now, locale: locale)
        let summary = [amountLine, renewalLine, purchasedLine, statusText, sourceLine, checkerLine]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityLabel = String(localized: "\(summary).", locale: locale)
    }
}

/// The server only changes expiry when the user selects a different calendar day.
public struct CreditBalanceUpdate: Encodable, Sendable {
    public let id: String
    public let balance: Double
    public let expires: String?

    public static func balance(from text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite, (0...100_000).contains(value) else { return nil }
        return value
    }

    public static func initialExpiry(for provider: CreditProvider, now: Date,
                                     timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return provider.nextExpiry.flatMap { CreditFormatting.calendarDate($0.date, timeZone: timeZone) }
            ?? provider.renews.flatMap { CreditFormatting.calendarDate($0.date, timeZone: timeZone) }
            ?? calendar.date(byAdding: .day, value: 30, to: now) ?? now
    }

    public init?(id: String, balanceText: String, expiry: Date, initialExpiry: Date,
                 timeZone: TimeZone = .current) {
        guard let balance = Self.balance(from: balanceText) else { return nil }
        self.id = id
        self.balance = balance
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(expiry, inSameDayAs: initialExpiry) {
            expires = nil
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            expires = formatter.string(from: expiry)
        }
    }
}

/// Owns section visibility and row placement so all display modes are testable without AppKit.
public struct CreditsMenuPresentation: Sendable {
    public let display: CreditsDisplay
    public let totalRemaining: Double
    public let totalAmount: String
    public let rows: [CreditRowPresentation]
    public let warning: String?

    public var mainRows: [CreditRowPresentation] { display == .providers ? rows : [] }
    public var submenuRows: [CreditRowPresentation] { display == .total ? rows : [] }
    public var showsSection: Bool { display != .off }
    public var structure: CreditMenuStructure { CreditMenuStructure(display: display, providerIDs: rows.map { $0.provider.id }) }

    /// Measure complete amount strings with the renderer's font, including estimates and errors.
    public func amountColumnWidth(measure: (String) -> Double) -> Double {
        rows.reduce(0) { max($0, measure($1.amount)) }
    }

    public init(providers: [CreditProvider], display: CreditsDisplay, updatedAt: Date?, now: Date,
                checker: CreditChecker? = nil, warnDays: Int = 7,
                locale: Locale = .current, timeZone: TimeZone = .current,
                bundle: LocalizedStringResource.BundleDescription = .main) {
        func localized(_ value: String.LocalizationValue) -> String {
            String(localized: LocalizedStringResource(value, locale: locale, bundle: bundle))
        }
        self.display = providers.isEmpty ? .off : display
        let healthy = providers.filter(\.hasBalance)
        totalRemaining = healthy.reduce(0) { $0 + max(0, $1.remaining ?? 0) }
        let total = healthy.isEmpty ? "—" :
            CreditFormatting.amountLeft(totalRemaining, partial: healthy.contains { $0.spendSource == .ledgerPartial },
                                        locale: locale, bundle: bundle)
        let unavailable = providers.count - healthy.count
        totalAmount = total + (unavailable > 0 ? localized(" · \(unavailable) unavailable") : "")
        rows = self.display == .off ? [] : providers.map {
            CreditRowPresentation($0, updatedAt: updatedAt, now: now, checker: checker,
                                  warnDays: warnDays, locale: locale, timeZone: timeZone)
        }
        let warnings = rows.filter(\.warning)
        // Imminent expiries come first, then the lowest remaining fraction.
        let urgent = warnings.min { lhs, rhs in
            switch (lhs.warningReason, rhs.warningReason) {
            case let (.expiry(left, _), .expiry(right, _)): return left < right
            case (.expiry, _): return true
            case (_, .expiry): return false
            default: return lhs.fraction < rhs.fraction
            }
        }
        if let urgent, let reason = urgent.warningReason {
            let text: String
            switch reason {
            case let .expiry(days, amount):
                let value = CreditFormatting.amount(amount, partial: urgent.provider.spendSource == .ledgerPartial)
                switch days {
                case 0: text = localized("\(urgent.shortLabel): \(value) expires today")
                case 1: text = localized("\(urgent.shortLabel): \(value) expires tomorrow")
                default: text = localized("\(urgent.shortLabel): \(value) expires in \(days) days")
                }
            case let .lowBalance(percent):
                text = localized("\(urgent.shortLabel): \(percent)% left")
            }
            let more = warnings.count - 1
            warning = more > 0 ? text + localized(" · +\(more) more") : text
        } else {
            warning = nil
        }
    }
}

/// USD balances and localized expiry dates, independent of AppKit and wall time.
public enum CreditFormatting {
    private static func ageText(hours: Double?, locale: Locale) -> String? {
        guard let hours, hours.isFinite, hours >= 0, hours < Double(Int.max) else { return nil }
        if hours < 48 {
            let count = Int(hours)
            return String(localized: "\(count) h", locale: locale)
        }
        let count = Int(hours / 24)
        return String(localized: "\(count) d", locale: locale)
    }

    fileprivate static func sourceLine(_ provider: CreditProvider, locale: Locale) -> String? {
        let source: String?
        switch provider.spendSource {
        case .anthropicCostReport: source = String(localized: "Admin cost report", locale: locale)
        case .costsAPI, .openAICosts: source = String(localized: "OpenAI costs", locale: locale)
        case .ledger, .ledgerPartial: source = String(localized: "Envoy ledger", locale: locale)
        case .manual: source = String(localized: "Manual", locale: locale)
        case nil: source = nil
        }
        guard let source else { return nil }
        return String(localized: "Source: \(source)", locale: locale)
    }

    fileprivate static func checkerLine(_ checker: CreditChecker?, now: Date, locale: Locale) -> String? {
        guard let checker, checker.stale == true else { return nil }
        guard let lastRun = checker.lastRun else {
            return String(localized: "⚠️ Daily balance check has never run", locale: locale)
        }
        if let age = ageText(hours: checker.ageHours, locale: locale)
            ?? ageText(hours: parseISO(lastRun).map { max(0, now.timeIntervalSince($0) / 3600) }, locale: locale) {
            return String(localized: "⚠️ Daily balance check has not run for \(age)", locale: locale)
        }
        return String(localized: "⚠️ Daily balance check is overdue", locale: locale)
    }

    public static func amount(_ remaining: Double, partial: Bool = false, estimated: Bool = false) -> String {
        (estimated ? "≈" : (partial ? "≤" : "")) + dollars(remaining, fixedDecimals: true)
    }

    public static func consoleURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    public static func amountLeft(_ remaining: Double, partial: Bool = false, locale: Locale = .current,
                                  bundle: LocalizedStringResource.BundleDescription = .main) -> String {
        let value = amount(remaining, partial: partial)
        return String(localized: LocalizedStringResource("\(value) left", locale: locale, bundle: bundle))
    }

    public static func subtitle(granted: Double, expiry: CreditExpiry?, locale: Locale = .current,
                                timeZone: TimeZone = .current) -> String {
        guard granted > 0 else { return "" }
        let amount = dollars(granted, fixedDecimals: false)
        guard let expiry, let date = date(expiry.date) else {
            return String(localized: "of \(amount)", locale: locale)
        }
        let expiring = dollars(expiry.amount, fixedDecimals: false)
        let shortDate = shortDate(date, locale: locale, timeZone: timeZone)
        return String(localized: "of \(amount) · \(expiring) expires \(shortDate)", locale: locale)
    }

    public static func fraction(remaining: Double, granted: Double) -> Double {
        guard remaining.isFinite, granted.isFinite, granted > 0 else { return 0 }
        return min(1, max(0, remaining / granted))
    }

    public static func warning(remaining: Double, granted: Double, expiry: String?, now: Date,
                               warnDays: Int = 7, timeZone: TimeZone = .current) -> Bool {
        warningReason(remaining: remaining, granted: granted,
                      expiry: expiry.map { CreditExpiry(date: $0, amount: remaining) },
                      now: now, warnDays: warnDays, timeZone: timeZone) != nil
    }

    public static func warningReason(remaining: Double, granted: Double, expiry: CreditExpiry?, now: Date,
                                     warnDays: Int = 7, timeZone: TimeZone = .current) -> CreditWarning? {
        if let expiry, expiry.amount.isFinite, expiry.amount > 0, let date = date(expiry.date), date >= now {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                               to: calendar.startOfDay(for: date)).day ?? 0
            if days <= warnDays { return .expiry(days: days, amount: expiry.amount) }
        }
        if granted > 0, remaining.isFinite, granted.isFinite, remaining / granted < 0.20 {
            return .lowBalance(percent: Int((fraction(remaining: remaining, granted: granted) * 100).rounded()))
        }
        return nil
    }

    public static func detailItems(_ provider: CreditProvider, updatedAt: Date?, now: Date,
                                   locale: Locale = .current, timeZone: TimeZone = .current) -> [String] {
        var items: [String] = []
        var account = provider.account
        if let org = provider.org, !org.isEmpty {
            let organization: String
            if let separator = org.range(of: " · ") {
                account = String(org[..<separator.lowerBound])
                organization = String(org[separator.upperBound...])
            } else {
                organization = org
            }
            if !organization.isEmpty {
                items.append(String(localized: "Organization: \(organization)", locale: locale))
            }
        }
        if let account, !account.isEmpty {
            items.append(String(localized: "Account: \(account)", locale: locale))
        }
        if let balance = provider.anchorBalance, balance.isFinite,
           let anchor = provider.anchorAt.flatMap(date) {
            let day = shortDate(anchor, locale: locale, timeZone: timeZone)
            let value = amount(balance)
            items.append(String(localized: "Console balance \(value) on \(day)", locale: locale))
        }
        if let spent = provider.spentSinceAnchor, spent.isFinite,
           let anchor = provider.anchorAt.flatMap(date) {
            let day = shortDate(anchor, locale: locale, timeZone: timeZone)
            let value = amount(spent)
            items.append(String(localized: "Used since \(day)  \(value)", locale: locale))
        }
        // Same cut-off as envoy's accounts detail line, so both list the same tools.
        let tools = (provider.spentByTool ?? [:]).filter { $0.value.isFinite && $0.value >= 0.005 }
            .sorted { lhs, rhs in
                lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
            }
        for (tool, spent) in tools {
            let value = amount(spent)
            items.append(String(localized: "  · \(tool)  \(value)", locale: locale))
        }
        if let extra = provider.extra, extra.isFinite, extra > 0 {
            let value = amount(extra)
            items.append(String(localized: "Purchased balance \(value)", locale: locale))
        }
        switch provider.spendSource {
        case .anthropicCostReport: items.append(String(localized: "Source: Admin cost report", locale: locale))
        case .ledger, .ledgerPartial: items.append(String(localized: "Source: bridge ledger", locale: locale))
        case .costsAPI, .openAICosts: items.append(String(localized: "Source: OpenAI costs API", locale: locale))
        case .manual: items.append(String(localized: "Source: manual balance", locale: locale))
        case nil: break
        }
        if let updatedAt { items.append(MenuFormatting.updated(since: updatedAt, now: now)) }
        return items
    }

    public static func isStale(updatedAt: Date?, now: Date) -> Bool {
        guard let updatedAt else { return true }
        return now.timeIntervalSince(updatedAt) >= 30 * 60
    }

    fileprivate static func dollars(_ value: Double, fixedDecimals: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = fixedDecimals ? 2 : 0
        formatter.maximumFractionDigits = 2
        let safe = value.isFinite ? max(0, value) : 0
        return "$" + (formatter.string(from: NSNumber(value: safe)) ?? "0")
    }

    static func shortDate(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }

    static func date(_ value: String) -> Date? {
        if value.count == 10 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 7 * 3600)
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.isLenient = false
            return formatter.date(from: value)
        }
        return parseISO(value)
    }

    /// Date-only console values describe the user's calendar day, not a UTC instant.
    fileprivate static func calendarDate(_ value: String, timeZone: TimeZone) -> Date? {
        guard value.count == 10 else { return parseISO(value) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter.date(from: value)
    }
}
