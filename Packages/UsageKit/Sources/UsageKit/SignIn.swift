import Foundation

public struct ChromeProfile: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String

    public static func choices(localState: Data) -> [ChromeProfile] {
        guard let root = try? JSONSerialization.jsonObject(with: localState) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }
        let profiles = cache.compactMap { directory, entry -> ChromeProfile? in
            guard !directory.isEmpty, directory != ".", directory != "..", !directory.contains("/"),
                  directory.rangeOfCharacter(from: .controlCharacters) == nil,
                  let fields = entry as? [String: Any],
                  let name = (fields["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return ChromeProfile(id: directory, name: name)
        }
        guard profiles.count > 1 else { return [] }
        return profiles.sorted { lhs, rhs in
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }
}

public enum SignInBrowser: Hashable, Sendable {
    case system, chrome(ChromeProfile), copy

    public var preference: String {
        switch self {
        case .system: "default"
        case .chrome(let profile): "chrome:" + profile.id
        case .copy: "copy"
        }
    }

    public static func choices(_ profiles: [ChromeProfile]) -> [Self] {
        [.system] + profiles.map(Self.chrome) + [.copy]
    }
}

public struct SignInDraft: Sendable {
    public let provider: Provider
    public var name: String
    public let store: AccountStore

    public init(provider: Provider, name: String, store: AccountStore) {
        self.provider = provider
        self.name = name
        self.store = store
    }

    public var label: String? {
        guard AccountDraft.validLabel(name) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed != ".", trimmed != "..", !trimmed.contains("sk-ant-") else { return nil }
        guard store == .envoy else { return trimmed }
        let result = provider == .gemini
            ? trimmed.lowercased().replacing(/[ ._]+/, with: "-")
            : trimmed.replacing(/[ ]+/, with: "-")
        guard !result.contains("sk-ant-"),
              provider != .gemini || result.contains(where: { $0 != "-" }) else { return nil }
        return result
    }
}

public enum SignInRequest: Sendable {
    case add(SignInDraft), repair(String), thisMac
    case poll(String), code(String, String), confirm(String), cancel(String)

    public var route: String {
        switch self {
        case .code: "accounts/signin/code"
        case .confirm: "accounts/signin/confirm"
        case .cancel: "accounts/signin/cancel"
        default: "accounts/signin"
        }
    }

    public var query: [URLQueryItem] {
        if case let .poll(id) = self { return [URLQueryItem(name: "id", value: id)] }
        return []
    }

    public func body() throws -> Data? {
        let fields: [String: String]
        switch self {
        case let .add(draft):
            guard let label = draft.label else { throw DraftValidationError() }
            fields = ["provider": draft.provider.rawValue, "label": label]
        case let .repair(id): fields = ["account_id": id]
        case .thisMac: fields = ["purpose": "this_mac"]
        case .poll: return nil
        case let .code(id, code): fields = ["id": id, "code": code]
        case let .confirm(id), let .cancel(id): fields = ["id": id]
        }
        return try JSONEncoder().encode(fields)
    }
}

public struct SignInResponse: Decodable, Sendable {
    public let ok: Bool?
    public let signin: SignIn?
    public let error: String?
}

public struct SignIn: Decodable, Sendable {
    public enum State: String, Decodable, Sendable {
        case starting, waiting, verifying, duplicate, ready, failed, cancelled

        public var finished: Bool { self == .ready || self == .failed || self == .cancelled }
        public var polls: Bool { !finished }
    }

    public let id: String
    public let provider: Provider
    public let label: String
    public let state: State
    private let url: String?
    private let manualURL: String?
    public let needsCode: Bool?
    public let accountID: String?
    public let organizationNew: Bool?
    public let sameAs: [String]?
    public let email: String?
    public let plan: String?
    public let expiresAt: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case id, provider, label, state, url, email, plan, error
        case manualURL = "manual_url"
        case needsCode = "needs_code"
        case accountID = "account_id"
        case organizationNew = "organization_new"
        case sameAs = "same_as"
        case expiresAt = "expires_at"
    }

    public func link(manual: Bool) -> URL? {
        guard state == .waiting else { return nil }
        let raw = needsCode == true ? (manualURL ?? url) : (manual ? manualURL : url)
        guard let raw, let link = URL(string: raw), link.scheme?.lowercased() == "https",
              let host = link.host, !host.isEmpty else { return nil }
        return link
    }

    public func initialMode(in accounts: [UsageAccount], store: AccountStore?) -> AccountUse? {
        guard state == .ready, store == .envoy, let accountID else { return nil }
        if let existing = accounts.first(where: { $0.id == accountID }) { return existing.useMode }
        return accounts.contains { $0.provider == provider && $0.useMode != nil } ? .manual : .automatic
    }

    public var expiry: Date? {
        guard let expiresAt else { return nil }
        return parseISO(expiresAt) ?? (try? Date(expiresAt, strategy: .iso8601.year().month().day()))
    }
}

/// A start reply can arrive after dismissal. Only a still-live session needs cancellation.
public struct SignInLifecycle: Sendable {
    public private(set) var current: SignIn?
    public private(set) var closed = false

    public init() {}

    public mutating func receive(_ result: SignIn) -> String? {
        guard !closed else { return result.state.finished ? nil : result.id }
        current = result
        return nil
    }

    public mutating func end(dismissed: Bool) -> String? {
        closed = closed || dismissed
        defer { current = nil }
        guard let current, !current.state.finished else { return nil }
        return current.id
    }
}
