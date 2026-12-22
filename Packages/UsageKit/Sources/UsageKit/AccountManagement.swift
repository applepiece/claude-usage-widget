import Foundation

public enum DraftField: Hashable, Sendable {
    case label, token, home, balance, consoleURL, monthlyAmount, expires, renewsMonthly
}

public struct DraftValidationError: Error, Sendable {}

public struct AccountDraft: Sendable {
    public var provider: Provider
    public var label = ""
    public var token = ""
    public var home = ""

    public init(provider: Provider) { self.provider = provider }

    public static func validLabel(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ._-")
        return !label.trimmingCharacters(in: .whitespaces).isEmpty && (1...24).contains(label.count) && label.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public func validate() -> [DraftField: String] {
        var errors: [DraftField: String] = [:]
        if !Self.validLabel(label) {
            errors[.label] = String(localized: "Use 1–24 letters, numbers, spaces, periods, underscores or hyphens.")
        }
        if provider == .claude {
            if !token.hasPrefix("sk-ant-oat01-") || token.count <= "sk-ant-oat01-".count ||
                token.contains(where: \.isWhitespace) {
                errors[.token] = String(localized: "Enter a token that starts with sk-ant-oat01-.")
            }
        } else if home.isEmpty {
            errors[.home] = String(localized: "Choose an account folder.")
        }
        return errors
    }

    public func jsonBody() throws -> Data {
        guard validate().isEmpty else { throw DraftValidationError() }
        var body = ["provider": provider.rawValue, "label": label]
        if provider == .claude { body["token"] = token }
        else { body["home"] = home }
        return try JSONEncoder().encode(body)
    }

    /// Server errors must never echo a submitted credential back into the UI.
    public func redactingToken(in message: String) -> String {
        guard !token.isEmpty else { return message }
        return message.replacingOccurrences(of: token, with: "••••" + token.suffix(4))
    }
}

public enum CreditProviderType: String, CaseIterable, Sendable {
    case openai, anthropic

    public var consoleURL: String {
        switch self {
        case .openai: "https://platform.openai.com/settings/organization/billing/credit-grants"
        case .anthropic: "https://platform.claude.com/settings/billing"
        }
    }
}

public struct CreditProviderDraft: Sendable {
    public var type: CreditProviderType = .openai
    public var label = ""
    public var org = ""
    public var consoleURL = CreditProviderType.openai.consoleURL
    public var balance = ""
    public var expires: Date?
    public var renewsMonthly = false
    public var monthlyAmount = ""

    public init() {}

    public static func amount(_ text: String) -> Double? {
        guard let amount = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              amount.isFinite, (0...100000).contains(amount) else { return nil }
        return amount
    }

    public func validate(now: Date = Date()) -> [DraftField: String] {
        var errors: [DraftField: String] = [:]
        if !AccountDraft.validLabel(label) {
            errors[.label] = String(localized: "Use 1–24 letters, numbers, spaces, periods, underscores or hyphens.")
        }
        if Self.amount(balance) == nil {
            errors[.balance] = String(localized: "Enter a number from 0 to 100000.")
        }
        if !consoleURL.isEmpty && CreditFormatting.consoleURL(consoleURL) == nil {
            errors[.consoleURL] = String(localized: "Enter an HTTPS billing console URL.")
        }
        if let expires, !expires.timeIntervalSince1970.isFinite || expires < Self.minimumExpiry(now: now) {
            errors[.expires] = String(localized: "Choose a date after today.")
        }
        if renewsMonthly && expires == nil {
            errors[.renewsMonthly] = String(localized: "Needs an expiry date")
        }
        if renewsMonthly && (Self.amount(monthlyAmount) ?? 0) <= 0 {
            errors[.monthlyAmount] = String(localized: "Enter a monthly amount greater than 0 and at most 100000.")
        }
        return errors
    }

    public func jsonBody(now: Date = Date()) throws -> Data {
        guard validate(now: now).isEmpty, let balance = Self.amount(balance) else { throw DraftValidationError() }
        struct Body: Encodable {
            let type: String
            let label: String
            let org: String?
            let console_url: String?
            let balance: Double
            let expires: String?
            let renews_monthly: Double?
        }
        return try JSONEncoder().encode(Body(type: type.rawValue, label: label,
            org: org.isEmpty ? nil : org, console_url: consoleURL.isEmpty ? nil : consoleURL,
            balance: balance, expires: expires.map(Self.expiryString),
            renews_monthly: renewsMonthly ? Self.amount(monthlyAmount) : nil))
    }

    public static var expiryTimeZone: TimeZone { TimeZone(identifier: "Asia/Bangkok") ?? .gmt }

    private static func expiryDate(daysFromToday days: Int, now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = expiryTimeZone
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: days, to: today) ?? today.addingTimeInterval(Double(days) * 86400)
    }

    public static func minimumExpiry(now: Date = Date()) -> Date { expiryDate(daysFromToday: 1, now: now) }
    public static func defaultExpiry(now: Date = Date()) -> Date { expiryDate(daysFromToday: 30, now: now) }

    public static func expiryString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = expiryTimeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

public struct AccountManagementResponse: Decodable, Sendable {
    public let ok: Bool
    public let error: String?
    public let moved: String?
    public let archive: String?
    public let provider: CreditProvider?

    private enum CodingKeys: String, CodingKey { case ok, error, moved, provider, archive }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ok = try values.decode(Bool.self, forKey: .ok)
        error = try? values.decodeIfPresent(String.self, forKey: .error)
        archive = try values.decodeIfPresent(String.self, forKey: .archive)
        provider = try values.decodeIfPresent(CreditProvider.self, forKey: .provider)
        moved = try? values.decodeIfPresent(String.self, forKey: .moved)
    }
}

/// Shared by Settings, menu bar and widget. Hiding a selected primary uses the
/// first visible account; an unset selection keeps the existing login preference.
public struct AccountVisibility: Sendable {
    public let visible: [UsageAccount]
    public let primary: UsageAccount?

    public init(accounts: [UsageAccount], hiddenIDs: Set<String>, primaryID: String? = nil) {
        visible = accounts.filter { !hiddenIDs.contains($0.id) }
        if let primaryID, hiddenIDs.contains(primaryID) {
            primary = visible.first
        } else {
            primary = visible.first { $0.id == primaryID } ?? visible.first { $0.machineLogin } ?? visible.first
        }
    }
}
