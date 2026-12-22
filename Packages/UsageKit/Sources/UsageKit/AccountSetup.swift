import Foundation

public enum AccountStore: String, Decodable, Sendable { case app, envoy }
public enum AccountUse: String, Decodable, Sendable { case automatic, manual }

public struct AccountSetup: Decodable, Sendable {
    public struct Product: Decodable, Sendable {
        public let available: Bool
        public let store: AccountStore
    }
    public struct Sync: Decodable, Sendable {
        public let hosts: [SyncHost]
    }
    public let providers: [String: Product]
    public let sync: Sync
}

public struct SyncHost: Decodable, Sendable {
    public let host: String
    public let pending: Int
    public let error: String?
}

public struct HostDraft: Identifiable, Sendable {
    public let id = UUID()
    public var name: String
    public init(_ name: String = "") { self.name = name }

    public static func validated(_ rows: [HostDraft]) -> [String]? {
        let names = rows.map { $0.name.trimmingCharacters(in: .whitespaces) }
        guard Set(names).count == names.count,
              names.allSatisfy({ !$0.hasPrefix("-") && !$0.contains("sk-ant-") && $0.wholeMatch(of: /[A-Za-z0-9._@-]+/) != nil })
        else { return nil }
        return names
    }
}

public struct RemovedAccounts: Decodable, Sendable {
    public let removed: [RemovedAccount]
}

public struct RemovedAccount: Decodable, Sendable {
    public let archive: String
    public let label: String
    public let provider: Provider
    public let removedAt: String?
    enum CodingKeys: String, CodingKey {
        case archive, label, provider
        case removedAt = "removed_at"
    }
}

/// Hidden rows stay in their original slots, even when moving across several peers.
public struct AccountOrder: Sendable {
    private let accounts: [UsageAccount]
    private let hidden: Set<String>
    public init(_ accounts: [UsageAccount], hidden: Set<String> = []) {
        self.accounts = accounts
        self.hidden = hidden
    }

    private func peers(of id: String) -> [Int] {
        guard let source = accounts.first(where: { $0.id == id }) else { return [] }
        return accounts.indices.filter { accounts[$0].provider == source.provider && !hidden.contains(accounts[$0].id) }
    }

    public func neighbor(of id: String, offset: Int) -> String? {
        let indices = peers(of: id)
        guard let index = indices.firstIndex(where: { accounts[$0].id == id }),
              indices.indices.contains(index + offset) else { return nil }
        return accounts[indices[index + offset]].id
    }

    public func moving(_ id: String, to target: String) -> [String]? {
        let indices = peers(of: id)
        var group = indices.map { accounts[$0].id }
        guard id != target, let from = group.firstIndex(of: id), let to = group.firstIndex(of: target) else { return nil }
        group.insert(group.remove(at: from), at: to)
        var ids = accounts.map(\.id)
        for (index, value) in zip(indices, group) { ids[index] = value }
        return ids
    }
}

public enum ManagementRequest: Sendable {
    case addAccount(AccountDraft), removeAccount(String), restoreAccount(String)
    case use(String, AccountUse), order([String]), hosts([String])
    case addCredit(CreditProviderDraft), archiveCredit(String), restoreCredit(String)

    public var route: String {
        switch self {
        case .addAccount: "accounts/add"
        case .removeAccount: "accounts/remove"
        case .restoreAccount: "accounts/restore"
        case .use: "accounts/use"
        case .order: "accounts/order"
        case .hosts: "accounts/sync/hosts"
        case .addCredit: "credits/providers"
        case .archiveCredit: "credits/providers/archive"
        case .restoreCredit: "credits/providers/restore"
        }
    }

    public func body() throws -> Data {
        switch self {
        case let .addAccount(draft): try draft.jsonBody()
        case let .addCredit(draft): try draft.jsonBody()
        case let .removeAccount(id), let .archiveCredit(id), let .restoreCredit(id):
            try JSONEncoder().encode(["id": id])
        case let .restoreAccount(archive): try JSONEncoder().encode(["archive": archive])
        case let .use(id, mode): try JSONEncoder().encode(["id": id, "mode": mode.rawValue])
        case let .order(ids): try JSONEncoder().encode(["ids": ids])
        case let .hosts(hosts): try JSONEncoder().encode(["hosts": hosts])
        }
    }
}
