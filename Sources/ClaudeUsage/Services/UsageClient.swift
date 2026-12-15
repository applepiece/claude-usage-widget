import Foundation
import UsageKit
import os

// Only compile-time URL literals belong here. Dynamic URLs use URLComponents.
enum AppURLs {
    private static func literal(_ value: StaticString) -> URL {
        URL(string: value.description)!
    }
    static let sourceCode = literal("https://github.com/applepiece/claude-usage-widget")
    static let server = literal("http://127.0.0.1:8737")
    static let claudeSettings = literal("https://claude.ai/settings/usage")
    static let geminiSettings = literal("https://aistudio.google.com/usage")
    static let codexSettings = literal("https://chatgpt.com/codex/settings/usage")
}

struct UsageClient: Sendable {
    struct Ping: Decodable, Sendable { let version: String? }
    enum CreditAnchorResult: Sendable { case success, failure(String) }
    enum ManagementResult: Sendable { case success(CreditProvider?), failure(String) }
    enum ManagementRequest: Sendable {
        case addAccount(AccountDraft), removeAccount(String)
        case addCredit(CreditProviderDraft), archiveCredit(String), restoreCredit(String)

        var route: String {
            switch self {
            case .addAccount: "accounts/add"
            case .removeAccount: "accounts/remove"
            case .addCredit: "credits/providers"
            case .archiveCredit: "credits/providers/archive"
            case .restoreCredit: "credits/providers/restore"
            }
        }

        func body() throws -> Data {
            switch self {
            case let .addAccount(draft): try draft.jsonBody()
            case let .addCredit(draft): try draft.jsonBody()
            case let .removeAccount(id), let .archiveCredit(id), let .restoreCredit(id):
                try JSONEncoder().encode(["id": id])
            }
        }
    }

    private struct CreditAnchorResponse: Decodable { let ok: Bool; let error: String? }
    private static let logger = Logger(subsystem: "com.heng.claude-usage-widget", category: "HTTP")
    let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func ping(timeout: TimeInterval = 0.25) async -> Ping? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/ping"))
        request.timeoutInterval = timeout
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        // Any HTTP answer means a process owns the port, even an older/malformed ping.
        return (try? JSONDecoder().decode(Ping.self, from: data)) ?? Ping(version: nil)
    }

    func accounts() async -> [UsageAccount]? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/accounts"))
        request.timeoutInterval = 100
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(AccountsResponse.self, from: data).accounts
        } catch {
            Self.logger.error("Account refresh failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func credits() async -> CreditsResponse? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/credits"))
        request.timeoutInterval = 100
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(CreditsResponse.self, from: data)
    }

    func post(_ route: String, account: String? = nil, timeout: TimeInterval = 100) async -> Bool {
        guard var components = URLComponents(url: AppURLs.server.appendingPathComponent("api/" + route),
                                             resolvingAgainstBaseURL: false) else { return false }
        if let account { components.queryItems = [URLQueryItem(name: "account", value: account)] }
        guard let url = components.url else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        guard let (_, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(response.statusCode)
    }

    func post(_ update: CreditBalanceUpdate) async -> CreditAnchorResult {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/credits/anchor"))
        request.httpMethod = "POST"
        request.timeoutInterval = 100
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(update)
            let (data, response) = try await session.data(for: request)
            let result = try? JSONDecoder().decode(CreditAnchorResponse.self, from: data)
            if (response as? HTTPURLResponse)?.statusCode == 200, result?.ok == true {
                return .success
            }
            return .failure(result?.error ?? String(localized: "Could not update the balance. Please try again."))
        } catch {
            Self.logger.error("Credit balance update failed: \(error.localizedDescription, privacy: .public)")
            return .failure(String(localized: "Could not reach the local usage server. Please try again."))
        }
    }

    func post(_ change: ManagementRequest) async -> ManagementResult {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/" + change.route))
        request.httpMethod = "POST"
        request.timeoutInterval = 100
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try change.body()
            let (data, response) = try await session.data(for: request)
            let result = try? JSONDecoder().decode(AccountManagementResponse.self, from: data)
            if (response as? HTTPURLResponse)?.statusCode == 200, result?.ok == true { return .success(result?.provider) }
            var message = result?.error ?? String(localized: "Could not save this change. Please try again.")
            if case let .addAccount(draft) = change { message = draft.redactingToken(in: message) }
            return .failure(message)
        } catch is DraftValidationError {
            return .failure(String(localized: "Check the highlighted fields and try again."))
        } catch {
            // Neither the request nor server error is logged: either may contain a token.
            return .failure(String(localized: "Could not reach the local usage server. Please try again."))
        }
    }

    func refresh(accounts: [UsageAccount]) async {
        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask { _ = await post("refresh", account: account.id) }
            }
        }
    }
}
